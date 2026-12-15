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

  /// Wire projection deliberately excludes full text outside an excerpt.
  Map<String, Object> toContext() => {...contextMetadata(), 'content': content};

  /// Wire metadata used by paged reads without projecting a whole document.
  Map<String, Object> contextMetadata() => {
    'path': path,
    'version': revision,
    'source': dirty ? 'unsaved_draft' : 'saved_file',
    'range_utf16': [start, end],
  };
}

class AiReplacement {
  const AiReplacement(this.start, this.end, this.before, this.after);
  final int start, end;
  final String before, after;
}

/// UTF-8 bytes of the old and new text, the unit of the per-file budget.
int _size(AiReplacement edit) =>
    utf8.encode(edit.before).length + utf8.encode(edit.after).length;

/// A replacement is well formed but exceeds the edit count or the byte budget
/// of its file. It keeps the invalid-proposal code, so a caller that does not
/// know it still fails closed. The edit tool reports it with its own status.
class AiProposalLimitExceeded extends AppError {
  const AiProposalLimitExceeded() : super(AppErrorCode.aiProposalInvalid);
}

/// An old_text exists in the authorized text, but not in the sections that
/// were resolved for its file. It also keeps the invalid-proposal code; the
/// edit tool reports it as an unresolved heading scope.
class AiProposalOutOfScope extends AppError {
  const AiProposalOutOfScope() : super(AppErrorCode.aiProposalInvalid);
}

enum AiEditProposalState {
  pending('pending'),
  applied('applied'),
  rejected('rejected');

  const AiEditProposalState(this.wire);
  final String wire;
}

/// Local proposal only. Its entire document baseline never goes on the wire.
class AiEditProposal {
  AiEditProposal(this.snapshot, List<AiReplacement> edits)
    : edits = List.unmodifiable(edits),
      isInitialContent = false;
  AiEditProposal._initial(this.snapshot, String content)
    : edits = List.unmodifiable([AiReplacement(0, 0, '', content)]),
      isInitialContent = true;
  final bool isInitialContent;
  final AiDocumentSnapshot snapshot;
  final List<AiReplacement> edits;

  /// Check the proposed body before creating the empty file.
  static void validateInitialContent(String content) {
    final bytes = utf8.encode(content);
    if (bytes.length > maxProposalBytes) {
      throw const AiProposalLimitExceeded();
    }
    if (content.isEmpty ||
        content.contains('\u0000') ||
        utf8.decode(bytes) != content) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
  }

  factory AiEditProposal.initialContent(
    AiDocumentSnapshot empty,
    String content,
  ) {
    if (empty.raw.isNotEmpty || empty.dirty || empty.baseline.isNotEmpty) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    return AiEditProposal._initial(empty, content);
  }

  /// Anti-abuse ceilings for one file in one request. The byte budget counts
  /// the old and new text of every replacement together; what reaches the
  /// model is bounded separately by the context budget.
  static const maxEditsPerFile = 64;
  static const maxProposalBytes = 256 * 1024;
  static const limitHint =
      'The replacements for this file exceed $maxEditsPerFile edits or 256 KiB of old and new text. Send fewer or shorter replacements per call and continue the rest of this file in a later message.';

  /// Files that one reply may change.
  static const maxFilesPerBatch = 32;
  AiEditProposalState _state = AiEditProposalState.pending;
  AiEditProposalState get state => _state;
  bool get applied => state == AiEditProposalState.applied;
  bool get rejected => state == AiEditProposalState.rejected;
  bool get pending => state == AiEditProposalState.pending;
  bool _writing = false;

  bool reject() {
    if (!pending || _writing) return false;
    _state = AiEditProposalState.rejected;
    return true;
  }

  /// Caller owns the workspace queue and just validated disk and authorization.
  void applyValidatedDraft(LiveDocumentController current) {
    if (!pending || _writing) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    snapshot.validateMemory(current);
    _writing = true;
    try {
      current.applyReviewedText(result, expectedRevision: snapshot.revision);
      _state = AiEditProposalState.applied;
    } finally {
      _writing = false;
    }
  }

  String get result {
    var value = snapshot.raw;
    for (final edit in edits.reversed) {
      value = value.replaceRange(edit.start, edit.end, edit.after);
    }
    return value;
  }

  /// Parse a bounded, versioned proposal format. Unknown/ambiguous/out-of-scope
  /// edits fail together; partial or malformed model output is never applied.
  static List<AiEditProposal> parse(
    String text,
    List<AiDocumentSnapshot> snapshots,
  ) {
    final blocks = RegExp(r'```starmd-edit\s*\r?\n([\s\S]*?)\r?\n```')
        .allMatches(text)
        .toList();
    if (RegExp(r'```starmd-edit').allMatches(text).length != blocks.length) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
    try {
      final items = <Object?>[];
      for (final block in blocks) {
        final body = jsonDecode(block[1]!) as Map;
        if (body['version'] != 1 ||
            body.keys.any((k) => !['version', 'edits'].contains(k))) {
          throw const FormatException();
        }
        for (final edit in body['edits'] as List) {
          // Version 1 reply blocks require an existing text anchor.
          if (edit['old_text'] == '') throw const FormatException();
          items.add(edit);
        }
      }
      return validateEdits(items, snapshots);
    } catch (_) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
  }

  /// An empty old_text anchors the first edit of an empty whole document.
  ///
  /// [scopedRanges] maps a path to the sections that were resolved for it:
  /// half-open UTF-16 ranges relative to the authorized text. For such a path
  /// `old_text` has to occur exactly once inside them. For any other path it
  /// has to be unique in the whole authorized text.
  static List<AiEditProposal> validateEdits(
    List<Object?> items,
    List<AiDocumentSnapshot> snapshots, {
    Map<String, List<({int start, int end})>>? scopedRanges,
  }) {
    final groups = <String, List<AiReplacement>>{};
    final sizes = <String, int>{};
    try {
      for (final item in items) {
        final data = item as Map;
        if (data.keys.any(
          (k) => !['path', 'old_text', 'new_text'].contains(k),
        )) {
          throw const FormatException();
        }
        final path = data['path'] as String,
            before = data['old_text'] as String,
            after = data['new_text'] as String;
        if (groups[path]?.any(
              (edit) => edit.before == before && edit.after == after,
            ) ==
            true) {
          continue;
        }
        final snapshot = snapshots.where((s) => s.path == path).single;
        if (before == after ||
            after.contains('\u0000') ||
            utf8.decode(utf8.encode(before)) != before ||
            utf8.decode(utf8.encode(after)) != after) {
          throw const FormatException();
        }
        final ranges = scopedRanges?[path];
        if (before.isEmpty && (snapshot.raw.isNotEmpty || ranges != null)) {
          throw const FormatException();
        }
        final match = before.isEmpty
            ? (offset: 0, inside: true)
            : _uniqueMatch(snapshot.content, before, ranges);
        if (match.offset < 0) {
          // Absent from every range is a scope problem. Repeated inside them,
          // or absent from the whole text, is an invalid proposal.
          if (ranges != null &&
              !match.inside &&
              snapshot.content.contains(before)) {
            throw const AiProposalOutOfScope();
          }
          throw const FormatException();
        }
        final start = snapshot.start + match.offset;
        final edits = groups.putIfAbsent(path, () => []);
        sizes[path] =
            (sizes[path] ?? 0) +
            _append(
              edits,
              AiReplacement(start, start + before.length, before, after),
              sizes[path] ?? 0,
            );
      }
      if (groups.length > maxFilesPerBatch) {
        throw const AiProposalLimitExceeded();
      }
      return [
        for (final entry in groups.entries)
          AiEditProposal(
            snapshots.singleWhere((s) => s.path == entry.key),
            entry.value..sort((a, b) => a.start.compareTo(b.start)),
          ),
      ];
    } on AiProposalLimitExceeded {
      rethrow;
    } on AiProposalOutOfScope {
      rethrow;
    } catch (_) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
  }

  /// The only occurrence of [text] and whether any occurrence was found. The
  /// offset is -1 when [text] is absent or ambiguous. Without [ranges] the
  /// whole [content] is searched. With them a match must lie entirely inside
  /// one range, and the same offset reached through overlapping ranges counts
  /// once.
  static ({int offset, bool inside}) _uniqueMatch(
    String content,
    String text,
    List<({int start, int end})>? ranges,
  ) {
    if (ranges == null) {
      final local = content.indexOf(text);
      return (
        offset: local >= 0 && content.indexOf(text, local + 1) < 0 ? local : -1,
        inside: local >= 0,
      );
    }
    final found = <int>{};
    for (final range in ranges) {
      var local = content.indexOf(text, range.start);
      while (local >= 0 && local + text.length <= range.end) {
        found.add(local);
        local = content.indexOf(text, local + 1);
      }
    }
    return (
      offset: found.length == 1 ? found.single : -1,
      inside: found.isNotEmpty,
    );
  }

  // Combine exact repeats across native calls and legacy Markdown blocks.
  // A conflicting overlap invalidates the incoming batch, leaving earlier
  // validated proposals intact.
  bool queueInto(List<AiEditProposal> proposals) {
    final index = proposals.indexWhere((p) => p.snapshot.path == snapshot.path);
    if (index < 0) {
      proposals.add(this);
      return true;
    }
    final prior = proposals[index];
    if (!identical(prior.snapshot, snapshot) || !prior.pending) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
    final merged = [...prior.edits];
    var bytes = merged.fold(0, (sum, edit) => sum + _size(edit));
    for (final edit in edits) {
      bytes += _append(merged, edit, bytes);
    }
    if (merged.length == prior.edits.length) return false;
    merged.sort((a, b) => a.start.compareTo(b.start));
    proposals[index] = AiEditProposal(snapshot, merged);
    return true;
  }

  /// Adds [next] to [edits] and returns its UTF-8 size. Returns 0 when an
  /// identical replacement is already there, so a resent edit stays idempotent
  /// even at the limit. [bytes] is the size of every edit already in [edits].
  static int _append(List<AiReplacement> edits, AiReplacement next, int bytes) {
    for (final old in edits) {
      if (old.start == next.start &&
          old.end == next.end &&
          old.before == next.before &&
          old.after == next.after) {
        return 0;
      }
      // Two different bodies at [0, 0) conflict despite their zero width.
      if (old.before.isEmpty || old.start < next.end && next.start < old.end) {
        throw const AppError(AppErrorCode.aiProposalInvalid);
      }
    }
    final size = _size(next);
    if (edits.length >= maxEditsPerFile || bytes + size > maxProposalBytes) {
      throw const AiProposalLimitExceeded();
    }
    edits.add(next);
    return size;
  }
}
