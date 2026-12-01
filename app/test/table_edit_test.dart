import 'dart:typed_data';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/editor/table_edit.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  Future<LiveDocumentController> open(String raw) async {
    final session = DocumentSession('a.md', raw, Uint8List(0), true);
    final source = SourceTextController(session);
    final c = await LiveDocumentController.create(source);
    addTearDown(() {
      c.dispose();
      source.dispose();
      session.dispose();
    });
    return c;
  }

  void edit(LiveDocumentController c, int line, int col, TableAction action) {
    final cell = c.engine.document.projection.rows.firstWhere(
      (r) =>
          r.kind == live.RowKind.tableCell &&
          r.firstLine == line &&
          r.column == col,
    );
    editTableCell(c, cell, action, expectedRevision: c.engine.revision);
  }

  const original =
      'intro\r\n\r\n| A | B |\r| :--- | ---: |\n| x\\|y | z |\r\n| p | q |';
  for (final action in TableAction.values) {
    test(
      '$action targets the chosen body cell, retains mixed endings and undoes once',
      () async {
        final c = await open(original);
        edit(c, 4, 1, action);
        final expected = switch (action) {
          TableAction.rowAbove => original.replaceFirst(
            '| x',
            '|  |  |\r\n| x',
          ),
          TableAction.rowBelow => original.replaceFirst(
            '| p',
            '|  |  |\r\n| p',
          ),
          TableAction.columnLeft => 'intro\r\n\r\n| A |  | B |\r| :--- | --- | ---: |\n| x\\|y |  | z |\r\n| p |  | q |',
          TableAction.columnRight => 'intro\r\n\r\n| A | B |  |\r| :--- | ---: | --- |\n| x\\|y | z |  |\r\n| p | q |  |',
          TableAction.deleteRow => original.replaceFirst(
            '| x\\|y | z |\r\n',
            '',
          ),
          TableAction.deleteColumn =>
            'intro\r\n\r\n| A |\r| :--- |\n| x\\|y |\r\n| p |',
        };
        expect(c.source.session.text, expected);
        c.input.command(const live.Undo());
        expect(c.source.session.text, original);
        c.input.command(const live.Redo());
        expect(c.source.session.text, expected);
      },
    );
  }
  test('inserts after an unwritten column in a short body row', () async {
    final c = await open('A | B | C\n--- | --- | ---\nx |');
    edit(c, 2, 2, TableAction.columnRight);
    final body = c.engine.document.projection.rows.where(
      (r) => r.firstLine == 2,
    );
    expect(body.map((r) => r.text), ['x', '', '', '']);
    expect(c.engine.document.caretRow.column, 3);
  });
  test(
    'deleting a column preserves an empty cell at the new outer edge',
    () async {
      final c = await open('A | B | C\n--- | --- | ---\nx || last');
      edit(c, 2, 0, TableAction.deleteColumn);
      final body = c.engine.document.projection.rows.where(
        (r) => r.firstLine == 2,
      );
      expect(body.map((r) => r.text), ['', 'last']);
    },
  );
  test('insert above and delete header keep a valid quoted table', () async {
    const raw = '> | A | B |\n> | :--- | ---: |\n> | x | y |';
    final c = await open(raw);
    edit(c, 0, 1, TableAction.rowAbove);
    expect(
      c.source.session.text,
      '> |  |  |\n> | :--- | ---: |\n> | A | B |\n> | x | y |',
    );
    edit(c, 0, 0, TableAction.deleteRow);
    expect(c.source.session.text, raw);
  });
  test(
    'promote short row and delete sole remaining column or header',
    () async {
      final c = await open('A | B\n:--- | ---:\nx |');
      edit(c, 0, 1, TableAction.deleteRow);
      expect(
        c.engine.document.projection.rows.where((r) => r.header),
        hasLength(2),
      );
      edit(c, 0, 1, TableAction.deleteColumn);
      expect(
        c.engine.document.projection.rows.where((r) => r.header),
        hasLength(1),
      );
      edit(c, 0, 0, TableAction.deleteColumn);
      expect(c.source.text, '');
      c.input.command(const live.Undo());
      edit(c, 0, 0, TableAction.deleteRow);
      expect(c.source.text, '');
    },
  );
}
