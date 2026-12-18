import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'live_document_controller.dart';

/// Both arguments are paths relative to the same workspace. Preserve the
/// readable path, escaping characters interpreted by the marker or URI.
String htmlReferencePath(String document, String target) => p.posix
    .relative(target, from: p.posix.dirname(document))
    .replaceAllMapped(RegExp(r'[ %#\[\]]'), (m) => Uri.encodeComponent(m[0]!));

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
    var block = doc.rowAt(anchor).block;
    while (block >= 0 && model.blockParent(block) > 0) {
      block = model.blockParent(block);
    }
    start = block < 0 ? anchor : model.blockEnd(block);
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
  controller.input.resetOpening();
  // Like the existing block/table commands, write literal Markdown in source
  // coordinates. Live ReplaceRange can refuse edits at hidden delimiters.
  controller.input.sourceMode(true);
  try {
    if (!raw.withRawText(
      proposed,
      () => controller.input.command(
        live.ReplaceRange(start, end, text),
        expectedRevision: engine.revision,
      ),
    )) {
      throw const AppError(AppErrorCode.editorInsertFailed);
    }
  } finally {
    controller.input.sourceMode(false);
  }
}
