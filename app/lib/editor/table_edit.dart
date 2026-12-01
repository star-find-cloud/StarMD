import 'package:flark_flutter/flark_flutter_legacy.dart' as live;

import '../core/errors/app_error.dart';
import 'live_document_controller.dart';
import 'source_text_controller.dart';

enum TableAction {
  rowAbove,
  rowBelow,
  columnLeft,
  columnRight,
  deleteRow,
  deleteColumn,
}

// Keep the original slices, including escapes, spacing and surplus GFM cells.
String _editColumn(String row, int at, String? cell) {
  final cells = row.split(RegExp(r'(?<!\\)\|'));
  final leading = cells.first.isEmpty;
  if (leading) cells.removeAt(0);
  final trailing =
      cells.isNotEmpty &&
      cells.last.trim().isEmpty &&
      row.trimRight().endsWith('|') &&
      !row.trimRight().endsWith(r'\|');
  final suffix = trailing ? cells.removeLast() : '';
  if (cell == null) {
    if (at >= cells.length) return row;
    cells.removeAt(at);
  } else {
    while (cells.length < at) {
      cells.add('  ');
    }
    cells.insert(at, cell);
  }
  // Explicit edge pipes keep a new empty outer cell visible to GFM.
  final left = leading || cells.length <= 1 || cells.first.trim().isEmpty
      ? '|'
      : '';
  final right = trailing || cells.length <= 1 || cells.last.trim().isEmpty
      ? '|'
      : '';
  return '$left${cells.join('|')}$right$suffix';
}

void editTableCell(
  LiveDocumentController controller,
  live.ProjectedRow cell,
  TableAction action, {
  required int expectedRevision,
}) {
  final engine = controller.engine;
  if (engine.revision != expectedRevision) {
    throw const AppError(AppErrorCode.editorChanged);
  }
  final doc = engine.document;
  final model = doc.model;
  final first = model.blockFirstLine(cell.tableBlock);
  final count = model.blockLineCount(cell.tableBlock);
  final start = model.lineStartUtf16(first);
  final end = doc.projection.lineContentEnd(first + count - 1);
  final source = controller.source;
  final raw = source.session.text;
  final rawStart = source.rawOffsetForLogical(start);
  final rawEnd = source.rawOffsetForLogical(end);
  final original = raw.substring(rawStart, rawEnd);
  final eol = RegExp(r'\r\n|\r|\n');
  final lines = original.split(eol);
  final endings = [for (final match in eol.allMatches(original)) match[0]!];
  final headerPrefix = lines.first.substring(
    0,
    model.blockStart(cell.tableBlock) - start,
  );
  // The separator line has no cell text before its first pipe, colon or dash.
  // Its prefix continues a surrounding list or block quote on new lines.
  final continuation = RegExp(r'^[ \t>]*').firstMatch(lines[1])![0]!;
  var targetLine = cell.firstLine - first;
  var targetColumn = cell.column;
  final width = doc.projection.rows
      .where((r) => r.tableBlock == cell.tableBlock && r.firstLine == first)
      .length;
  final removeTable =
      action == TableAction.deleteColumn && width == 1 ||
      action == TableAction.deleteRow && count == 2;
  String prefixAt(int i) =>
      i == 0 ? headerPrefix : RegExp(r'^[ \t>]*').firstMatch(lines[i])![0]!;
  switch (action) {
    case TableAction.columnLeft:
    case TableAction.columnRight:
    case TableAction.deleteColumn:
      if (removeTable) break;
      if (action == TableAction.columnRight) targetColumn++;
      for (var i = 0; i < lines.length; i++) {
        final prefix = prefixAt(i);
        lines[i] =
            prefix +
            _editColumn(
              lines[i].substring(prefix.length),
              targetColumn,
              action == TableAction.deleteColumn
                  ? null
                  : i == 1
                  ? ' --- '
                  : '  ',
            );
      }
      if (action == TableAction.deleteColumn && targetColumn == width - 1) {
        targetColumn--;
      }
    case TableAction.deleteRow:
      if (removeTable) break;
      final remove = targetLine == 0 ? 2 : targetLine;
      if (targetLine == 0) {
        final body = lines[2].substring(prefixAt(2).length);
        // A short body row has virtual empty cells. A promoted header needs
        // their delimiters in source for its width to match the separator.
        final parts = body.trim().split(RegExp(r'(?<!\\)\|'));
        if (parts.first.isEmpty) parts.removeAt(0);
        if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
        var header = body;
        for (var i = parts.length; i < width; i++) {
          header = _editColumn(header, i, '  ');
        }
        for (var i = width; i < parts.length; i++) {
          lines[1] =
              continuation +
              _editColumn(lines[1].substring(continuation.length), i, ' --- ');
        }
        lines[0] = headerPrefix + header;
      }
      lines.removeAt(remove);
      endings.removeAt(remove == endings.length ? remove - 1 : remove);
      if (targetLine >= lines.length) {
        targetLine = lines.length == 2 ? 0 : lines.length - 1;
      }
    case TableAction.rowAbove:
    case TableAction.rowBelow:
      final empty = '|${'  |' * width}';
      final aboveHeader = targetLine == 0 && action == TableAction.rowAbove;
      final newLine = aboveHeader
          ? continuation + lines.first.substring(headerPrefix.length)
          : continuation + empty;
      if (aboveHeader) lines[0] = headerPrefix + empty;
      final index = targetLine == 0
          ? 2
          : targetLine + (action == TableAction.rowBelow ? 1 : 0);
      lines.insert(index, newLine);
      endings.insert(index.clamp(0, endings.length), source.lineEnding);
      targetLine = aboveHeader ? 0 : index;
  }
  final replacement = StringBuffer();
  for (var i = 0; !removeTable && i < lines.length; i++) {
    replacement.write(lines[i]);
    if (i < endings.length) replacement.write(endings[i]);
  }
  controller.input.sourceMode(true);
  try {
    final changed = source.withRawText(
      raw.replaceRange(rawStart, rawEnd, replacement.toString()),
      () => controller.input.command(
        live.ReplaceRange(start, end, logicalLines(replacement.toString())),
      ),
    );
    if (!changed) throw const AppError(AppErrorCode.editorInsertFailed);
  } finally {
    controller.input.sourceMode(false);
  }
  if (!removeTable && !engine.sourceMode) {
    final target = engine.document.projection.rows
        .where(
          (r) =>
              r.kind == live.RowKind.tableCell &&
              r.firstLine == first + targetLine &&
              r.column == targetColumn,
        )
        .firstOrNull;
    if (target != null) {
      controller.input.command(live.PlaceCaret(target.index, 0));
    }
  }
}
