import 'package:flark/render_model.dart' show BlockFlag, BlockKind;
import 'package:flark_flutter/flark_flutter_legacy.dart' show RowKind;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'live_document_controller.dart';

/// Both arguments are paths relative to the same workspace. Preserve the
/// readable path, escaping characters interpreted by the marker or URI.
String htmlReferencePath(String document, String target) => p.posix
    .relative(target, from: p.posix.dirname(document))
    .replaceAllMapped(RegExp(r'[ %#\[\]`]'), (m) => Uri.encodeComponent(m[0]!));

/// Make one undoable source splice. [range] identifies a specific marker's
/// UTF-16 content, without its newline. [anchor] is the insertion caret.
void editHtmlReference(
  LiveDocumentController controller, {
  required int expectedRevision,
  required String? relativePath,
  required int anchor,
  ({int start, int end})? range,
}) {
  final engine = controller.engine;
  if (engine.revision != expectedRevision || engine.sourceMode) {
    throw const AppError(AppErrorCode.editorChanged);
  }
  final source = engine.source;
  late final int start, end;
  late final String text;
  final marker = relativePath == null ? '' : '![[$relativePath]]';
  if (range != null) {
    start = range.start;
    // Removal takes only this line's delimiter. Other source stays intact.
    end = marker.isEmpty && source.startsWith('\n', range.end)
        ? range.end + 1
        : range.end;
    if (source.substring(start, end) == marker) return;
    text = marker;
  } else {
    final doc = engine.document;
    final model = doc.model;
    final row = doc.rowAt(anchor);
    bool openFence(int index) {
      if (model.blockKind(index) != BlockKind.codeBlock) return false;
      final flags = model.blockFlags(index);
      return flags & BlockFlag.fenced != 0 && flags & BlockFlag.closed == 0;
    }

    // Definitions and blank rows have no leaf block. A projected blank
    // between loose list items may even have no shells, but remains inside
    // the source span of the top-level list.
    var block = row.shells.firstOrNull?.block ?? row.block;
    if (block < 0) block = row.tableBlock;
    if (block < 0) {
      for (final candidate in model.blocks) {
        if (candidate.startUtf16 > anchor) break;
        if (candidate.parent == 0 &&
            (anchor < candidate.endUtf16 || openFence(candidate.index))) {
          block = candidate.index;
          break;
        }
      }
    }
    while (block >= 0 && model.blockParent(block) > 0) {
      block = model.blockParent(block);
    }
    // The parser may expose a virtual blank row after an unclosed fence,
    // but a newly inserted marker there still belongs to that fence.
    if (block >= 0 && openFence(block)) {
      throw const AppError(AppErrorCode.editorCloseFenceBeforeHtml);
    }
    final lastLine = block >= 0
        ? model.lineOfUtf16(model.blockEnd(block) - 1)
        : row.kind == RowKind.definition
        ? row.firstLine + row.lineCount - 1
        : model.lineOfUtf16(anchor);
    start = doc.projection.lineContentEnd(lastLine);
    if (controller.input.draftFenceContainsInsertion(start)) {
      throw const AppError(AppErrorCode.editorCloseFenceBeforeHtml);
    }
    end = start;
    // A top-level blank line prevents reinterpreting the adjacent block or
    // absorbing the marker into a list, quote or an existing paragraph.
    final before = source.substring(0, start);
    final after = source.substring(start);
    final lead = before.isEmpty || before.endsWith('\n\n')
        ? ''
        : before.endsWith('\n')
        ? '\n'
        : '\n\n';
    final trail = after.isEmpty
        ? '\n'
        : after.startsWith('\n\n')
        ? ''
        : after.startsWith('\n')
        ? '\n'
        : '\n\n';
    text = '$lead$marker$trail';
  }
  final raw = controller.source;
  final proposed = raw.session.text.replaceRange(
    raw.rawOffsetForLogical(start),
    raw.rawOffsetForLogical(end),
    text.replaceAll('\n', raw.lineEnding),
  );
  if (!raw.withRawText(
    proposed,
    () => engine.replaceSourceRange(
      start,
      end,
      text,
      expectedRevision: expectedRevision,
    ),
  )) {
    throw const AppError(AppErrorCode.editorInsertFailed);
  }
}
