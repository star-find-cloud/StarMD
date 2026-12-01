import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  test('typed table header and delimiter automatically form a grid', () async {
    final session = DocumentSession('a.md', '', Uint8List(0), false);
    final source = SourceTextController(session);
    final controller = await LiveDocumentController.create(source);
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    for (final character in '| A | B |\n| --- | --- |'.split('')) {
      controller.input.command(
        character == '\n' ? const live.Newline() : live.InsertText(character),
      );
    }
    expect(
      controller.engine.document.projection.rows.any(
        (row) => row.kind == live.RowKind.tableCell,
      ),
      true,
    );
  });
  for (final source in [
    '| A | B |\n| --- | --- |\n| x | y |',
    '```go\npackage main\n```',
  ]) {
    test(
      'pasted Markdown is recognized and rendered without switching mode: $source',
      () async {
        final session = DocumentSession('a.md', '', Uint8List(0), false);
        final text = SourceTextController(session);
        final controller = await LiveDocumentController.create(text);
        addTearDown(() {
          controller.dispose();
          text.dispose();
          session.dispose();
        });
        controller.input.command(live.Paste(source));
        expect(controller.engine.source, source);
        expect(controller.engine.sourceMode, false);
        final rows = controller.engine.document.projection.rows;
        if (source.startsWith('|')) {
          expect(rows.any((row) => row.kind == live.RowKind.tableCell), true);
          expect(rows.map((r) => r.text).join('\n'), contains('y'));
        } else {
          expect(rows.any((row) => row.kind == live.RowKind.codeBlock), true);
          expect(rows.map((r) => r.text).join('\n'), isNot(contains('```')));
          expect(
            controller.engine.codeEditing!
                .highlight('package main', 'go')
                .tokens,
            isNotEmpty,
          );
        }
      },
    );
  }
}
