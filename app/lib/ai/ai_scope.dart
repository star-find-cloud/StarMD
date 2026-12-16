import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/errors/app_error.dart';
import '../editor/live_document_controller.dart';
import '../files/document_store.dart';

/// Half-open raw UTF-16 selection, tied to the document version at selection.
/// Survives edits ONLY when every minimal single edit transforming the
/// document is mathematically disjoint from the selected span; fails closed on
/// any in-selection edit, adjacent word edit, or ambiguity.
class AiSelection {
  const AiSelection(this.start, this.end, this.revision, this.sourceText);
  final int start, end, revision;
  final String sourceText;

  static bool _isBoundary(int codeUnit) =>
      codeUnit == 0x0A ||
      codeUnit == 0x0D ||
      codeUnit == 0x20 ||
      codeUnit == 0x09;

  bool same(AiSelection? other) =>
      other != null &&
      start == other.start &&
      end == other.end &&
      revision == other.revision &&
      sourceText == other.sourceText;

  /// Transforms this selection across a single edit from [sourceText] to
  /// [newText] only when every minimal single edit producing [newText] is
  /// provably disjoint from [start, end). Returns null on any overlap,
  /// adjacent word edit, ambiguous duplicate deletion, or revision regression.
  AiSelection? transformForEdit(String newText, int newRevision) {
    if (start < 0 || end > sourceText.length || start >= end) return null;
    if (newRevision < revision) return null;
    if (newText == sourceText) {
      return newRevision == revision
          ? this
          : AiSelection(start, end, newRevision, newText);
    }
    final oldLen = sourceText.length;
    final newLen = newText.length;
    // A whole-file selection has no outside region to edit independently.
    if (start == 0 && end == oldLen) return null;

    final minLen = oldLen < newLen ? oldLen : newLen;
    var maxPrefix = 0;
    while (maxPrefix < minLen &&
        sourceText.codeUnitAt(maxPrefix) == newText.codeUnitAt(maxPrefix)) {
      maxPrefix++;
    }
    var maxSuffix = 0;
    while (maxSuffix < minLen &&
        sourceText.codeUnitAt(oldLen - 1 - maxSuffix) ==
            newText.codeUnitAt(newLen - 1 - maxSuffix)) {
      maxSuffix++;
    }

    // Every minimal single edit preserves `unchanged` prefix+suffix units and
    // deletes `removed` units at some offset p in [pMin, pMax].
    final unchanged = (maxPrefix + maxSuffix) < minLen
        ? (maxPrefix + maxSuffix)
        : minLen;
    final removed = oldLen - unchanged;
    final pMin = unchanged - maxSuffix;
    final pMax = maxPrefix;
    final delta = newLen - oldLen;

    // Case 1: Every minimal edit lies strictly before [start, end).
    final beforeEnd = pMax + removed;
    if (beforeEnd <= start) {
      final newStart = start + delta;
      final newEnd = end + delta;
      final boundarySafe =
          beforeEnd < start ||
          ((start == 0 || _isBoundary(sourceText.codeUnitAt(start - 1))) &&
              (newStart == 0 ||
                  (newStart > 0 &&
                      newStart <= newLen &&
                      _isBoundary(newText.codeUnitAt(newStart - 1)))));
      if (boundarySafe &&
          newStart >= 0 &&
          newEnd <= newLen &&
          newText.substring(newStart, newEnd) ==
              sourceText.substring(start, end)) {
        return AiSelection(newStart, newEnd, newRevision, newText);
      }
      return null;
    }

    // Case 2: Every minimal edit lies strictly after [start, end).
    if (pMin >= end) {
      final boundarySafe =
          pMin > end ||
          ((end == oldLen || _isBoundary(sourceText.codeUnitAt(end))) &&
              (end == newLen ||
                  (end < newLen && _isBoundary(newText.codeUnitAt(end)))));
      if (boundarySafe &&
          end <= newLen &&
          newText.substring(start, end) == sourceText.substring(start, end)) {
        return AiSelection(start, end, newRevision, newText);
      }
      return null;
    }

    // Any overlap or ambiguous duplicate edit fails closed immediately.
    return null;
  }

  /// Resolves the authorized half-open UTF-16 range in [currentText].
  /// Returns null when the selected passage was modified, removed, or cannot
  /// be provably mapped without heuristic substring search.
  ({int start, int end})? resolveIn(String currentText, int currentRevision) {
    final transformed = transformForEdit(currentText, currentRevision);
    if (transformed == null) return null;
    return (start: transformed.start, end: transformed.end);
  }
}

class AiDocumentSnapshot {
  AiDocumentSnapshot._(
    this.controller,
    this.path,
    this.revision,
    this.raw,
    this.start,
    this.end,
    this.dirty,
    List<int> baseline,
  ) : baseline = List.unmodifiable(baseline);
  final LiveDocumentController controller;
  final String path, raw;
  final int revision, start, end;
  final List<int> baseline;
  final bool dirty;
  late final String content = raw.substring(start, end);
  bool get selectedRange => start != 0 || end != raw.length;
  static Future<AiDocumentSnapshot> capture(
    DocumentStore store,
    LiveDocumentController controller,
    AiSelection? selection,
  ) async {
    final session = controller.source.session;
    final raw = session.text, revision = session.revision;
    if (raw.length > 1024 * 1024) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
    final resolved = selection?.resolveIn(raw, revision);
    if (selection != null && resolved == null) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final snapshot = AiDocumentSnapshot._(
      controller,
      session.path,
      revision,
      raw,
      resolved?.start ?? 0,
      resolved?.end ?? raw.length,
      session.dirty,
      session.baselineBytes,
    );
    if (utf8.decode(utf8.encode(snapshot.content)) != snapshot.content) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    await snapshot.validate(store, controller);
    return snapshot;
  }

  Future<void> validate(
    DocumentStore store,
    LiveDocumentController current,
  ) async {
    validateMemory(current);
    try {
      final file = await store.resolve(path);
      if (await file.length() > 4 * 1024 * 1024 ||
          !listEquals(await file.readAsBytes(), baseline)) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    } on AppError {
      rethrow;
    } catch (_) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    validateMemory(current);
  }

  /// Synchronous last check after other documents/Git have finished reading.
  void validateMemory(LiveDocumentController current) {
    if (!identical(controller, current) ||
        current.source.session.path != path ||
        current.source.session.revision != revision ||
        current.source.session.text != raw ||
        current.input.composing) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
  }

  /// Wire metadata used by paged reads without projecting a whole document.
  Map<String, Object> contextMetadata() => {
    'path': path,
    'version': revision,
    'source': dirty ? 'unsaved_edits' : 'saved_file',
    'range_utf16': [start, end],
  };
}

/// Read-only state of a historical conversation receipt.
enum AiEditProposalState {
  pending('pending'),
  applied('applied'),
  rejected('rejected');

  const AiEditProposalState(this.wire);
  final String wire;
}
