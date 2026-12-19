import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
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
    const target = '原型/座位 [`VIP`] #3%.HTML';
    final file = File('${ws.store.root.path}/$target');
    await file.parent.create();
    await file.writeAsString('<p>Seat</p>');
    const from = '需求/安排.md';
    final relative = htmlReferencePath(from, target);
    expect(relative, '../原型/座位%20%5B%60VIP%60%5D%20%233%25.HTML');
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
  test(
    'redo a new removal branch, save and reopen the exact CRLF and BOM bytes',
    () async {
      final ws = await IsolatedWorkspace.create();
      addTearDown(ws.dispose);
      const marker = '![[seat.html]]';
      const fileName = 'draft.md';
      final path = File('${ws.store.root.path}/$fileName');
      await path.writeAsBytes(utf8.encode('\ufeff$marker\r\n$marker\n'));
      final session = await ws.store.open(fileName);
      final text = SourceTextController(session);
      final controller = await LiveDocumentController.create(text);
      addTearDown(() {
        controller.dispose();
        text.dispose();
        session.dispose();
      });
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
      remove(marker.length + 1);
      expect(session.text, '$marker\r\n');
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(controller.input.command(const live.Redo()), isTrue);
      expect(session.text, '$marker\r\n');
      final input = controller.input;
      input.command(const live.SetSelection.caret(0));
      final initial = input.value;
      input.receive(
        initial
            .replaced(initial.selection, 'ni')
            .copyWith(composing: const TextRange(start: 0, end: 2)),
      );
      expect(input.composing, isTrue);
      final draft = input.value;
      input.receive(
        draft
            .replaced(draft.composing, '')
            .copyWith(composing: TextRange.empty),
      );
      expect(session.text, '$marker\r\n');
      final position = input.value;
      input.receive(position.replaced(position.selection, 'x'));
      input.receive(
        input.value.replaced(const TextRange(start: 0, end: 1), ''),
      );
      await ws.store.save(session);
      expect(await path.readAsBytes(), utf8.encode('\ufeff$marker\r\n'));
      final reopened = await ws.store.open(fileName);
      addTearDown(reopened.dispose);
      expect(reopened.text, '$marker\r\n');
    },
  );

  for (final (name, keepPreedit, moveCaret, withReturn) in [
    ('converted text', false, false, false),
    ('unchanged preedit', true, false, false),
    ('caret movement', true, true, false),
    ('candidate and Return in the same input value', false, false, true),
  ]) {
    test('undo $name restores the current branch bytes', () async {
      final ws = await IsolatedWorkspace.create();
      addTearDown(ws.dispose);
      const marker = '![[seat.html]]';
      const prefix = '前文\r\n\r\n';
      const kept = '$prefix$marker\r\n';
      const original = '$kept$marker\n';
      const name = 'branch.md';
      final path = File('${ws.store.root.path}/$name');
      await path.writeAsBytes(utf8.encode('\ufeff$original'));
      final session = await ws.store.open(name);
      final text = SourceTextController(session);
      final controller = await LiveDocumentController.create(text);
      addTearDown(() {
        controller.dispose();
        text.dispose();
        session.dispose();
      });
      final input = controller.input;
      void remove(int start) => editHtmlReference(
        controller,
        expectedRevision: controller.engine.revision,
        relativePath: null,
        anchor: start,
        range: (start: start, end: start + marker.length),
      );

      remove(4);
      expect(session.text, '$prefix$marker\n');
      expect(input.command(const live.Undo()), isTrue);
      remove(4 + marker.length + 1);
      expect(session.text, kept);

      input.command(const live.SetSelection.caret(0));
      final before = input.value;
      final draft = keepPreedit ? '你' : 'ni';
      input.receive(
        before
            .replaced(before.selection, draft)
            .copyWith(composing: TextRange(start: 0, end: draft.length)),
      );
      expect(input.composing, isTrue);
      if (moveCaret) {
        input.command(const live.SetSelection.caret(2));
      } else {
        final value = input.value;
        input.receive(
          value
              .replaced(value.composing, withReturn ? '你\n' : '你')
              .copyWith(composing: TextRange.empty),
        );
      }
      expect(input.composing, isFalse);
      final committed = withReturn ? '你\r\n$kept' : '你$kept';
      expect(session.text, committed);
      for (var i = 0; i < 2; i++) {
        if (i > 0) {
          expect(input.command(const live.Redo()), isTrue);
          expect(session.text, '你$kept');
          if (withReturn) {
            expect(input.command(const live.Redo()), isTrue);
            expect(session.text, committed);
          }
        }
        if (withReturn) {
          expect(input.command(const live.Undo()), isTrue);
          expect(session.text, '你$kept', reason: 'Undo Return separately.');
        }
        expect(input.command(const live.Undo()), isTrue);
        await ws.store.save(session);
        expect(await path.readAsBytes(), utf8.encode('\ufeff$kept'));
      }
      expect(input.command(const live.Undo()), isTrue);
      expect(session.text, original);
    });
  }

  test(
    'refuse to append a reference inside an unclosed top-level fence',
    () async {
      const raw = '~~~dart\nconst n = 5;';
      final session = DocumentSession('draft.md', raw, utf8.encode(raw), false);
      final text = SourceTextController(session);
      final controller = await LiveDocumentController.create(text);
      addTearDown(() {
        controller.dispose();
        text.dispose();
        session.dispose();
      });
      final selection = controller.engine.selection;
      expect(
        () => editHtmlReference(
          controller,
          expectedRevision: controller.engine.revision,
          relativePath: 'seat.html',
          anchor: raw.length,
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.editorCloseFenceBeforeHtml,
          ),
        ),
      );
      expect(session.text, raw);
      expect(session.dirty, isFalse);
      expect(controller.engine.selection, selection);
      expect(controller.engine.history.canUndo, isFalse);
    },
  );
  for (final (name, block, anchor) in [
    ('multiline link definition', '[ref]: guide.md\n  "Title"', 'uide.md'),
    ('quote on an empty quoted line', '> Start\n>\n> Last', '\n> Last'),
    ('loose list on an unprefixed blank line', '- Start\n\n- Last', '\n- Last'),
  ]) {
    test('keep the $name intact during a top-level insertion', () async {
      final before = 'Leading paragraph\n\n$block\n\nAfter';
      final session = DocumentSession(
        'draft.md',
        before,
        utf8.encode(before),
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
        anchor: before.indexOf(anchor),
      );
      expect(
        session.text,
        'Leading paragraph\n\n$block\n\n![[seat.html]]\n\nAfter',
      );
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(session.text, before);
    });
  }
  test(
    'an active fence draft blocks only insertions that would enter it',
    () async {
      const raw = 'Earlier paragraph\n\n';
      final session = DocumentSession('draft.md', raw, utf8.encode(raw), false);
      final text = SourceTextController(session);
      final controller = await LiveDocumentController.create(text);
      addTearDown(() {
        controller.dispose();
        text.dispose();
        session.dispose();
      });
      final input = controller.input;
      input.command(live.SetSelection.caret(raw.length));
      for (final character in '~~~dart'.split('')) {
        final current = input.value;
        input.receive(current.replaced(current.selection, character));
      }
      expect(session.text, '${raw}~~~dart');
      final revision = controller.engine.revision;
      final selection = controller.engine.selection;
      final undo = controller.engine.history.undoTarget;
      void insertAt(int anchor) => editHtmlReference(
        controller,
        expectedRevision: controller.engine.revision,
        relativePath: 'seat.html',
        anchor: anchor,
      );
      expect(
        () => insertAt(session.text.length),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.editorCloseFenceBeforeHtml,
          ),
        ),
      );
      expect(session.text, '${raw}~~~dart');
      expect(controller.engine.revision, revision);
      expect(controller.engine.selection, selection);
      expect(controller.engine.history.undoTarget, same(undo));
      insertAt(2);
      expect(session.text, '${raw}![[seat.html]]\n\n~~~dart');
    },
  );
}
