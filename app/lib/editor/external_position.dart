import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/widgets.dart';

import 'live_document_controller.dart';
import 'source_text_controller.dart';

/// A live language field owns uncommitted input outside the Markdown buffer.
/// Replacing either editor while it owns composition would drop that input.
bool isDocumentComposing(
  SourceTextController source,
  LiveDocumentController? controller,
) {
  final range = source.value.composing;
  return (range.isValid && !range.isCollapsed) ||
      controller?.input.composing == true ||
      controller?.editingFenceLanguage == true;
}

/// Transfers only presentation state between two sessions of the same file.
/// Both controllers use logical LF text and UTF-16 offsets, not raw disk bytes.
void transferExternalPosition(
  SourceTextController oldSource,
  LiveDocumentController? oldLive,
  SourceTextController nextSource,
  LiveDocumentController? nextLive,
) {
  final positions = _ExternalPositions(oldSource.text, nextSource.text);
  final selected = oldLive?.input.value.selection ?? oldSource.selection;
  if (oldLive?.engine.sourceModeForced == true) {
    nextLive?.input.sourceMode(true);
  }
  if (selected.isValid) {
    final start = positions.map(selected.start);
    final end = selected.isCollapsed
        ? start
        : positions
              .map(selected.end, trailing: true)
              .clamp(start, nextSource.text.length);
    final forward = selected.baseOffset <= selected.extentOffset;
    final base = forward ? start : end;
    final extent = forward ? end : start;
    if (nextLive != null) {
      nextLive.input.command(live.SetSelection(base, extent));
    } else {
      nextSource.selection = selected.copyWith(
        baseOffset: base,
        extentOffset: extent,
      );
    }
  }
  final anchor = oldLive?.readViewport?.call();
  if (anchor != null && nextLive != null) {
    nextLive.pendingViewport = (
      offset: positions.map(anchor.offset),
      y: anchor.y,
      focused: anchor.focused,
    );
  }
}

/// A single edit needs only the common prefix and suffix. For disjoint edits
/// locate a surviving line or nearby context, without a full-document diff.
class _ExternalPositions {
  _ExternalPositions(this.before, this.after) {
    while (prefix < before.length &&
        prefix < after.length &&
        before.codeUnitAt(prefix) == after.codeUnitAt(prefix)) {
      prefix++;
    }
    while (suffix < before.length - prefix &&
        suffix < after.length - prefix &&
        before.codeUnitAt(before.length - suffix - 1) ==
            after.codeUnitAt(after.length - suffix - 1)) {
      suffix++;
    }
  }

  final String before, after;
  int prefix = 0, suffix = 0;

  int map(int offset, {bool trailing = false}) {
    final oldEnd = before.length - suffix;
    final newEnd = after.length - suffix;
    int next;
    if (offset < prefix || (offset == prefix && (trailing || suffix == 0))) {
      next = offset;
    } else if (offset >= oldEnd) {
      next = newEnd + offset - oldEnd;
    } else {
      next = _locate(offset) ?? offset.clamp(prefix, newEnd);
    }
    final boundary = CharacterRange.at(after, next);
    return trailing
        ? after.length - boundary.stringAfterLength
        : boundary.stringBeforeLength;
  }

  int? _locate(int offset) {
    final line = offset == 0 ? 0 : before.lastIndexOf('\n', offset - 1) + 1;
    final newline = before.indexOf('\n', offset);
    final end = newline == -1 ? before.length : newline;
    int? unique(int start, int stop) {
      if (start == stop) return null;
      final sample = before.substring(start, stop);
      final found = after.indexOf(sample);
      return found < 0 || after.lastIndexOf(sample) != found
          ? null
          : found + offset - start;
    }

    final left = (offset - 48).clamp(0, offset);
    final right = (offset + 48).clamp(offset, before.length);
    return unique(left, right) ??
        unique(left.clamp(line, offset), right.clamp(offset, end));
  }
}
