import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/html_reference_edit.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';

import 'support/isolated_workspace.dart';

void main() {
  test('portable marker round-trips URI and Markdown delimiters', () async {
    final ws = await IsolatedWorkspace.create();
    addTearDown(ws.dispose);
    final browser = WorkspaceBrowser(ws.store);
    addTearDown(browser.dispose);
    const target = '原型/座位 [VIP] #3%.HTML';
    final file = File('${ws.store.root.path}/$target');
    await file.parent.create();
    await file.writeAsString('<p>Seat</p>');
    const from = '需求/安排.md';
    final relative = htmlReferencePath(from, target);
    expect(relative, '../原型/座位%20%5BVIP%5D%20%233%25.HTML');
    final references = WorkspaceReferences(browser);
    final links = await references.markdownReferences(from, '![[$relative]]');
    expect(links.single.path, target);
    expect(links.single.status, ReferenceStatus.local);
  });

  test('insert after the whole nested list while preserving mixed line endings', () async {
    const source =
        'Intro\r\n\r\n- Outer\r\n  - Nested\n  - Another\r\n- Sibling\r\n\r\nAfter';
    const reference = '![[../demo/seat.html]]';
    final session = DocumentSession(
      'requirements/flow.md',
      source,
      utf8.encode(source),
      true,
    );
    final text = SourceTextController(session);
    final controller = await LiveDocumentController.create(text);
    addTearDown(() {
      controller.dispose();
      text.dispose();
      session.dispose();
    });
    editHtmlReference(
      controller,
      expectedRevision: controller.engine.revision,
      relativePath: '../demo/seat.html',
      anchor: controller.engine.source.indexOf('Nested'),
    );
    const edited =
        'Intro\r\n\r\n- Outer\r\n  - Nested\n  - Another\r\n- Sibling\r\n\r\n$reference\r\n\r\nAfter';
    expect(session.text, edited);
    expect(controller.input.command(const live.Undo()), isTrue);
    expect(session.text, source);
    expect(controller.input.command(const live.Redo()), isTrue);
    expect(session.text, edited);
  });

  test(
    'insert after a closed fence even when the caret was inside it',
    () async {
      const source = '~~~dart\nconst n = 5;\n~~~\n\nAfter';
      final session = DocumentSession(
        'note.md',
        source,
        utf8.encode(source),
        false,
      );
      final text = SourceTextController(session);
      final controller = await LiveDocumentController.create(text);
      addTearDown(() {
        controller.dispose();
        text.dispose();
        session.dispose();
      });
      editHtmlReference(
        controller,
        expectedRevision: controller.engine.revision,
        relativePath: 'seat.html',
        anchor: source.indexOf('n ='),
      );
      expect(
        session.text,
        '~~~dart\nconst n = 5;\n~~~\n\n![[seat.html]]\n\nAfter',
      );
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(session.text, source);
    },
  );
}
