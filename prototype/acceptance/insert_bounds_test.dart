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

import '../../test/support/isolated_workspace.dart';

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

  for (final (label, block, where) in [
    ('closed fence', '~~~dart\ncode\n~~~', 'ode'),
    ('link definition', '[id]: guide.md', 'ide'),
    ('empty row of a quote', '> Head\n>\n> Last', '\n> Last'),
    ('empty row of a loose list', '- Head\n\n- Last', '\n- Last'),
  ]) {
    testWidgets('insert after entire $label', (t) async {
      const first = '[Guide][id]\n\n';
      final raw = '$first$block\n\nAfter';
      await open(t, raw);
      insertAt(first.length + block.indexOf(where));
      await t.pumpAndSettle();
      expect(session.text, '$first$block\n\n$marker\n\nAfter');
      expect(all, findsOneWidget);
    });
  }
  testWidgets('never insert an inert marker inside an unclosed code block', (
    t,
  ) async {
    const raw = '~~~dart\ncode';
    await open(t, raw);
    try {
      insertAt(raw.indexOf('code'));
    } on AppError {
      expect(session.text, raw);
      return;
    }
    await t.pumpAndSettle();
    if (session.text == raw) return;
    expect(all, findsOneWidget, reason: session.text);
  });
  for (final target in ['a`VIP`.html', '条件 #1.html']) {
    testWidgets('selecting $target produces a working card', (t) async {
      await open(t, '');
      final rel = htmlReferencePath('flow.md', target);
      final resolved = await t.runAsync(
        () => refs.resolve('flow.md', rel, kind: WorkspaceResourceKind.html),
      );
      expect(resolved?.path, target);
      insertAt(0, rel);
      await t.pumpAndSettle();
      expect(all, findsOneWidget, reason: session.text);
    });
  }
  testWidgets(
    'remove different identical references after undo preserves untouched delimiter',
    (t) async {
      const raw = '$marker\r\n$marker\n';
      await open(t, raw);
      void remove(int start) => editHtmlReference(
        controller,
        expectedRevision: controller.engine.revision,
        relativePath: null,
        anchor: start,
        range: (start: start, end: start + marker.length),
      );
      remove(0);
      expect(session.text, '$marker\n');
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(session.text, raw);
      remove(marker.length + 1);
      expect(session.text, '$marker\r\n');
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(session.text, raw);
      expect(controller.input.command(const live.Redo()), isTrue);
      expect(session.text, '$marker\r\n');
    },
  );
}
