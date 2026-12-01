import 'dart:convert';
import 'dart:typed_data';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  test('mixed separators survive more than 32 reachable undo steps', () async {
    const raw = 'A\r\nB\rC\nD';
    final session = DocumentSession(
      'a.md',
      raw,
      Uint8List.fromList(utf8.encode(raw)),
      false,
    );
    final source = SourceTextController(session);
    final doc = await LiveDocumentController.create(source);
    addTearDown(() {
      doc.dispose();
      source.dispose();
      session.dispose();
    });
    doc.input.command(const live.SetSelection(0, 6));
    doc.input.command(const live.InsertText('替换'));
    for (var n = 0; n < 45; n++) {
      doc.engine.history.breakCoalescing();
      doc.input.command(live.InsertText('$n'));
    }
    for (var n = 0; n < 46; n++) {
      doc.input.command(const live.Undo());
    }
    expect(session.text, raw);
  });
  test('Go Return indents automatically; table presentation leaves original spacing intact', () async {
    const raw =
        '```go\r\nfunc main() {\r\n}\r\n```\r\n\r\n| A| Longer header |\r\n|---|---:|\r\n| x |一段内容|';
    final session = DocumentSession(
      'a.md',
      raw,
      Uint8List.fromList(utf8.encode(raw)),
      false,
    );
    final source = SourceTextController(session);
    final controller = await LiveDocumentController.create(source);
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    expect(session.text, raw);
    expect(session.dirty, false);
    controller.input.command(
      live.SetSelection.caret(source.text.indexOf('{') + 1),
    );
    controller.input.command(const live.Newline());
    expect(source.text, contains(RegExp(r'func main\(\) \{\n[ \t]+')));
    expect(
      session.text.substring(session.text.indexOf('| A')),
      raw.substring(raw.indexOf('| A')),
    );
  });
  test('platform updates complete only on Return and never duplicate an existing closer', () async {
    final session = DocumentSession('a.md', '', Uint8List(0), false);
    final source = SourceTextController(session);
    final controller = await LiveDocumentController.create(source);
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    for (final character in '```go'.split('')) {
      final value = controller.input.value;
      controller.input.receive(value.replaced(value.selection, character));
    }
    expect(controller.engine.source, '```go');
    controller.input.receive(
      controller.input.value.replaced(controller.input.value.selection, '\n'),
    );
    expect(controller.engine.source, '```go\n\n```');
    expect(controller.engine.selection.extent, 6);
    controller.input.command(const live.Undo());
    expect(controller.engine.source, '```go');
    source.text = '\n```';
    controller.input.command(const live.SetSelection.caret(0));
    for (final character in '```go'.split('')) {
      final value = controller.input.value;
      controller.input.receive(value.replaced(value.selection, character));
    }
    controller.input.command(const live.Newline());
    expect(controller.engine.source, '```go\n\n```');
  });
  for (final ending in ['\n', '\r\n', '\r']) {
    test(
      'live fence completion, caret, Go highlighting, undo and newline preservation ${ending.codeUnits}',
      () async {
        final raw = 'before$ending';
        final session = DocumentSession(
          'a.md',
          raw,
          Uint8List.fromList(utf8.encode(raw)),
          false,
        );
        final source = SourceTextController(session);
        final controller = await LiveDocumentController.create(source);
        addTearDown(() {
          controller.dispose();
          source.dispose();
          session.dispose();
        });
        controller.input.command(live.SetSelection.caret(source.text.length));
        controller.input.command(const live.InsertText('```go'));
        controller.input.command(const live.Newline());
        expect(source.text, 'before\n```go\n\n```');
        expect(controller.engine.selection.extent, 'before\n```go\n'.length);
        expect(session.text, 'before$ending```go$ending$ending```');
        controller.input.command(const live.InsertText('package main'));
        expect(source.text, contains('```go\npackage main\n```'));
        final highlighted = controller.engine.codeEditing!.highlight(
          'package main\nfunc main() { println("hello") }',
          'go',
        );
        expect(highlighted.tokens, isNotEmpty);
        controller.input.command(const live.Undo());
        expect(source.text, 'before\n```go\n\n```');
        controller.input.command(const live.Redo());
        expect(source.text, contains('package main'));
      },
    );
  }
}
