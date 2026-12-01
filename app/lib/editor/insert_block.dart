import 'package:flark_flutter/flark_flutter_legacy.dart' as live;

import '../core/errors/app_error.dart';
import 'live_document_controller.dart';

enum EditorInsertKind { table, code, quote }

/// Inserts after the block at the pointer/caret. Never replaces a word selected
/// by the platform long press, or splits a table cell or existing code fence.
void insertEditorBlock(
  LiveDocumentController controller,
  EditorInsertKind kind, {
  required int expectedRevision,
  required String firstColumn,
  required String secondColumn,
}) {
  final engine = controller.engine;
  if (engine.revision != expectedRevision) {
    throw const AppError(AppErrorCode.editorChanged);
  }
  final row = engine.document.rowAt(engine.selection.extent);
  final model = engine.document.model;
  var block = row.block;
  while (block >= 0 && model.blockParent(block) > 0) {
    block = model.blockParent(block);
  }
  final at = block >= 0 ? model.blockEnd(block) : engine.selection.extent;
  final before = engine.source.substring(0, at);
  final after = engine.source.substring(at);
  final lead = before.isEmpty || before.endsWith('\n\n')
      ? ''
      : before.endsWith('\n')
      ? '\n'
      : '\n\n';
  final content = switch (kind) {
    EditorInsertKind.table =>
      '| $firstColumn | $secondColumn |\n| --- | --- |\n|  |  |',
    EditorInsertKind.code => '```\n\n```',
    EditorInsertKind.quote => '> ',
  };
  final trail = after.isEmpty || after.startsWith('\n') ? '\n' : '\n\n';
  final inserted = '$lead$content$trail';
  controller.input.resetOpening();
  controller.input.sourceMode(true);
  try {
    if (!controller.input.command(
      live.ReplaceRange(at, at, inserted),
      expectedRevision: engine.revision,
    )) {
      throw const AppError(AppErrorCode.editorInsertFailed);
    }
    final offset =
        at +
        lead.length +
        switch (kind) {
          EditorInsertKind.table => content.indexOf('\n|  |') + 3,
          EditorInsertKind.code => 4,
          EditorInsertKind.quote => 2,
        };
    controller.input.command(live.SetSelection.caret(offset));
  } finally {
    controller.input.sourceMode(false);
  }
}
