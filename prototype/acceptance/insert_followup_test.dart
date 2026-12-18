// Copy into app/build/offline-review/ and run flutter test --no-pub.
import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/inline_html_block.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/html_reference_edit.dart';

import 'package:starmd/ui/html_reference_picker.dart';

import '../../test/support/isolated_workspace.dart';

class MovingStore extends DocumentStore {
  MovingStore() : super(Directory.systemTemp, WorkspaceQueue());
  String name = 'orders';
  @override
  Future<DirectoryPage> listDirectory(
    String relative, {
    bool Function(String absolutePath)? excludeDirectory,
  }) async {
    if (relative.isEmpty) return DirectoryPage(['prototype'], [], false);
    if (relative == 'prototype') {
      return DirectoryPage(['prototype/$name'], [], false);
    }
    if (relative != 'prototype/$name') {
      throw const AppError(AppErrorCode.storageFailed);
    }
    return DirectoryPage(
      [],
      [],
      false,
      resourceFiles: ['prototype/$name/seat.html'],
    );
  }
}

void main() {
  const marker = '![[seat.html]]';

  late LiveDocumentController controller;
  late WorkspaceReferences refs;
  late DocumentSession session;
  final all = find.byType(InlineHtmlReference, skipOffstage: false);

  Future<void> open(WidgetTester t, String raw) async {
    await t.binding.setSurfaceSize(const Size(1200, 1500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final fixture = (await t.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    refs = WorkspaceReferences(browser);
    await t.runAsync(() async {
      for (final target in ['seat.html', 'a`VIP`.html', '条件 #1.html']) {
        await File('${fixture.store.root.path}/$target')
            .writeAsString('<p>Seats</p>');
      }
    });
    session = DocumentSession('flow.md', raw, utf8.encode(raw), false);
    final source = SourceTextController(session);
    controller = (await t.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: LiveDocumentEditor(
            controller: controller,
            workspaceReferences: refs,
            documentPath: session.path,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  void insertAt(int at, [String relative = 'seat.html']) => editHtmlReference(
    controller,
    expectedRevision: controller.engine.revision,
    relativePath: relative,
    anchor: at,
  );

  for (final opener in ['~~~dart', '```js', 'Plain']) {
    testWidgets('insert before first Enter after typing $opener', (t) async {
      await open(t, '');
      final i = controller.input;
      for (final ch in opener.split('')) {
        final v = i.value;
        i.receive(v.replaced(v.selection, ch));
        await t.pump();
      }
      expect(session.text, opener);
      final oldSelection = controller.engine.selection;
      final rev = controller.engine.revision;
      final last = controller.engine.history.undoTarget;
      if (opener != 'Plain') {
        expect(
          () => insertAt(opener.length),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'reason',
              AppErrorCode.editorCloseFenceBeforeHtml,
            ),
          ),
        );
        expect(controller.engine.revision, rev);
        expect(controller.engine.selection, oldSelection);
        expect(session.text, opener);
        expect(controller.engine.history.undoTarget, same(last));
      } else {
        insertAt(opener.length);
        await t.pumpAndSettle();
        expect(all, findsOneWidget);
      }
    });
  }
  for (final action in ['cancel', 'erase', 'undo']) {
    testWidgets('preserve CRLF after changed removal branch and $action', (
      t,
    ) async {
      const prefix = '前文\r\n\r\n';
      const raw = '$prefix$marker\r\n$marker\n';
      await open(t, raw);
      final i = controller.input;
      void remove(int start) => editHtmlReference(
        controller,
        expectedRevision: controller.engine.revision,
        relativePath: null,
        anchor: start,
        range: (start: start, end: start + marker.length),
      );
      remove(4);
      expect(session.text, '$prefix$marker\n');
      expect(i.command(const live.Undo()), isTrue);
      expect(session.text, raw);
      remove(4 + marker.length + 1);
      const kept = '$prefix$marker\r\n';
      expect(session.text, kept);
      expect(i.command(const live.Undo()), isTrue);
      expect(i.command(const live.Redo()), isTrue);
      expect(session.text, kept);
      i.command(const live.SetSelection.caret(0));
      final v = i.value;
      if (action == 'cancel') {
        i.receive(
          v
              .replaced(v.selection, 'ni')
              .copyWith(composing: const TextRange(start: 0, end: 2)),
        );
        await t.pump();
        expect(i.composing, isTrue);
        final pre = i.value;
        i.receive(
          pre.replaced(pre.composing, '').copyWith(composing: TextRange.empty),
        );
      } else {
        i.receive(v.replaced(v.selection, 'x'));
        await t.pump();
        expect(session.text, 'x$kept');
        if (action == 'erase') {
          i.receive(i.value.replaced(const TextRange(start: 0, end: 1), ''));
        } else {
          expect(i.command(const live.Undo()), isTrue);
        }
      }
      await t.pumpAndSettle();
      expect(session.text, kept);
    });
  }
  for (final renamed in [false, true]) {
    testWidgets(
      'clear project search after directory refresh, renamed=$renamed',
      (t) async {
        final store = MovingStore();
        final browser = WorkspaceBrowser(store);
        addTearDown(browser.dispose);
        await t.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => t.binding.setSurfaceSize(null));
        Finder key(String id) => find.byKey(ValueKey('html-reference-$id'));
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    htmlReferencePickerRoute(
                      context,
                      browser: browser,
                      document: 'requirements/flow.md',
                    ),
                  ),
                  child: const Text('show'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('show'));
        await t.pumpAndSettle();
        for (final path in ['prototype', 'prototype/orders']) {
          await t.tap(key('directory:$path'));
          await t.pumpAndSettle();
        }
        expect(
          key('file:prototype/orders/seat.html').hitTestable(),
          findsOneWidget,
        );
        if (renamed) store.name = 'tickets';
        await t.enterText(key('search'), 'seat');
        await t.pumpAndSettle();
        final file = key('file:prototype/${store.name}/seat.html');
        expect(file.hitTestable(), findsOneWidget);
        await t.enterText(key('search'), '');
        await t.pump();
        await t.pump(const Duration(seconds: 2));
        expect(browser.discovering, isFalse);
        expect(
          find.byType(LinearProgressIndicator),
          findsNothing,
          reason: 'No more requests are pending after search has finished.',
        );
        if (!renamed) expect(file.hitTestable(), findsOneWidget);
      },
    );
  }
}
