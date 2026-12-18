// Copy into app/build/offline-review/ and run flutter test --no-pub.
import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/ui/offline_html_page.dart';

import '../../test/support/isolated_workspace.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 35));
  }
  expect(finder, findsWidgets);
}

void main() {
  const marker = '![[seat.html]]';

  late LiveDocumentController controller;
  late WorkspaceReferences refs;
  late DocumentSession session;
  final surfaces = find.byType(OfflineHtmlSurface, skipOffstage: false);
  Future<void> open(WidgetTester t, String raw) async {
    await t.binding.setSurfaceSize(const Size(1200, 1500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final fixture = (await t.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    refs = WorkspaceReferences(browser);
    await t.runAsync(() async {
      await File('${fixture.store.root.path}/seat.html')
          .writeAsString('<p>Seats</p>');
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

  Future<Element> start(WidgetTester t) async {
    await t.tap(find.text('Review local dependencies').first);
    await waitFor(t, find.text('Run offline'));
    await t.tap(find.text('Run offline'));
    await waitFor(t, find.text('Run just once').hitTestable());
    await t.tap(find.text('Run just once'));
    await waitFor(t, surfaces);
    await t.pumpAndSettle();
    expect(session.dirty, isFalse);
    return t.element(surfaces);
  }

  for (final (where, label) in [
    ('body', 'ordinary text'),
    ('before', 'above the first fence'),
    ('after', 'below the last fence'),
  ]) {
    testWidgets('redo a prior edit after cancelling composition ($label)', (
      t,
    ) async {
      const fence = '~~~dart\ncode\n~~~';
      final raw = where == 'before'
          ? '$fence\n\n前文\n\n$marker'
          : '前文\n\n$marker\n\n$fence';
      await open(t, raw);
      final page = await start(t);
      final i = controller.input;
      final pos = raw.indexOf('前文');
      final edited = raw.replaceRange(pos, pos, 'x');
      i.command(live.SetSelection(pos, pos));
      i.command(const live.InsertText('x'));
      await t.pumpAndSettle();
      expect(session.text, edited);
      i.command(const live.Undo());
      await t.pumpAndSettle();
      expect(session.text, raw);
      expect(t.element(surfaces), same(page));
      expect(controller.engine.history.canRedo, isTrue);

      if (where == 'body') {
        i.command(live.SetSelection(pos + 1, pos + 1));
      } else {
        expect(i.placeAtFenceBoundary(before: where == 'before'), isTrue);
      }
      await t.pumpAndSettle();
      final v = i.value;
      final at = v.selection.start;
      i.receive(
        v
            .replaced(v.selection, 'ni')
            .copyWith(
              composing: TextRange(start: at, end: at + 2),
            ),
      );
      await t.pumpAndSettle();
      final composing = i.value;
      expect(composing.composing.isCollapsed, isFalse);
      i.receive(
        composing
            .replaced(composing.composing, '')
            .copyWith(composing: TextRange.empty),
      );
      await t.pumpAndSettle();
      expect(session.text, raw);
      expect(controller.engine.history.canRedo, isTrue);
      expect(t.element(surfaces), same(page));

      i.command(const live.Redo());
      await t.pumpAndSettle();
      expect(session.text, edited);
      expect(
        page.mounted,
        isTrue,
        reason: 'Redo restored the unrelated edit but closed the running page',
      );
      expect(t.element(surfaces), same(page));
      i.command(const live.Undo());
      await t.pumpAndSettle();
      expect(session.text, raw);
      expect(t.element(surfaces), same(page));
    });
  }
}
