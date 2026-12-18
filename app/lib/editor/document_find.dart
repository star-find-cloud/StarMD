import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flark/flark.dart';
import 'package:flark/render_model.dart' show BlockKind, RenderModel, RunKind;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart' show StringCharacters;

import 'document_find_matcher.dart';
import 'document_source_changes.dart';
import 'fence_input_controller.dart';
import 'source_text_controller.dart';

export 'document_find_matcher.dart' show DocumentFindIssue;

/// One match of the active editor view. Coordinates are logical UTF-16, not
/// raw byte offsets; hidden inline Markdown may lie between the endpoints.
final class DocumentFindMatch {
  DocumentFindMatch._(this._run, this._hit)
    : text = _run.text.substring(_hit.start, _hit.end),
      start = _run.sourceOffset(_hit.start, end: false),
      end = _run.sourceOffset(_hit.end, end: true);

  final _FindRun _run;
  final DocumentFindHit _hit;
  final int start, end;
  final String text;

  /// Small pieces of the same displayed line for the result list.
  String get before {
    var from = math.max(0, _hit.start - 24);
    final unit = _run.text.codeUnitAt(from);
    if (from > 0 && unit >= 0xdc00 && unit <= 0xdfff) from++;
    final prefix = _run.text.substring(from, _hit.start);
    return from > 0 ? '…$prefix' : prefix;
  }

  String get after {
    var to = math.min(_run.text.length, _hit.end + 36);
    final unit = _run.text.codeUnitAt(to - 1);
    if (to < _run.text.length && unit >= 0xd800 && unit <= 0xdbff) to--;
    final suffix = _run.text.substring(_hit.end, to);
    return to < _run.text.length ? '$suffix…' : suffix;
  }
}

final class DocumentFindResult {
  const DocumentFindResult._({
    this.matches = const [],
    this.issue,
    this.skippedEmpty = false,
  });

  final List<DocumentFindMatch> matches;
  final DocumentFindIssue? issue;
  final bool skippedEmpty;
}

/// A refusal leaves the editor, its history and the saved revision untouched.
enum DocumentReplaceIssue { stale, composing, grapheme, structure, tooLarge }

typedef DocumentReplaceResult = ({
  int count,
  DocumentReplaceIssue? issue,
  int? nextOffset,
});

/// Shared find/replace state for one live document. The interface can cancel
/// when changing documents or closing search, and rescan after each edit.
final class DocumentFindController {
  DocumentFindController(
    this._source,
    this._input,
    this._parser, {
    DocumentSourceChanges? sourceChanges,
  }) : _sourceChanges = sourceChanges {
    _input.addListener(_changed);
    _source.addListener(_changed);
  }

  final SourceTextController _source;
  final FenceInputController _input;
  final FlarkParseBackend _parser;
  final DocumentSourceChanges? _sourceChanges;
  final _matcher = DocumentFindMatcher();
  final _replacementGroups = <int>{};
  _FindDocument? _indexed;
  DocumentFindResult? _result;
  ({int revision, String path, String text, Projection? projection})? _stamp;
  int _generation = 0;
  int _current = 0;

  FlarkEditor get _editor => _input.editor;
  Projection? get _projection => switch (_editor.snapshot) {
    FlarkLiveSnapshot(:final projection) => projection,
    FlarkSourceSnapshot() => null,
  };

  ({int revision, String path, String text, Projection? projection})
  get _view => (
    revision: _source.session.revision,
    path: _source.session.path,
    text: _editor.source,
    projection: _projection,
  );

  bool get _currentDocument => _stamp == _view && !_input.composing;

  DocumentFindResult? get result => _currentDocument ? _result : null;
  int? get currentIndex => result?.matches.isNotEmpty == true ? _current : null;
  DocumentFindMatch? get current =>
      currentIndex == null ? null : _result!.matches[_current];

  DocumentFindMatch? move(int delta) {
    final matches = result?.matches;
    if (matches == null || matches.isEmpty) return null;
    _current = (_current + delta) % matches.length;
    return matches[_current];
  }

  void _changed() {
    if (_stamp != null && !_currentDocument) cancel();
    if (_indexed?.source != _editor.source ||
        !identical(_indexed?.projection, _projection)) {
      _indexed = null;
    }
  }

  void cancel() {
    _matcher.cancel();
    _generation++;
    _stamp = null;
    _result = null;
    _current = 0;
  }

  void dispose() {
    cancel();
    _indexed = null;
    _source.removeListener(_changed);
    _input.removeListener(_changed);
  }

  /// Returns null for a superseded scan, a changed document, or active IME.
  /// [from] is a logical UTF-16 offset at which to start (wrapping at the end).
  Future<DocumentFindResult?> scan(
    String query, {
    bool caseSensitive = false,
    bool regex = false,
    bool composing = false,
    int? from,
  }) async {
    cancel();
    if (composing || _input.composing) return null;
    final view = _view;
    _stamp = view;
    if (query.isEmpty) return _result = const DocumentFindResult._();
    final generation = _generation;
    // Use the projection the editor actually paints. In particular, parsing
    // an unfinished opening fence as final Markdown can expose hidden links.
    final projection = view.projection;
    final indexed = _indexed ??= projection == null
        ? _FindDocument.raw(view.text)
        : _FindDocument.projected(projection);
    final ({
      List<DocumentFindHit> hits,
      DocumentFindIssue? issue,
      bool skippedEmpty,
    })?
    found;
    try {
      found = await _matcher.scan(
        indexed.texts,
        query,
        caseSensitive: caseSensitive,
        regex: regex,
      );
    } on Object catch (error) {
      if (error is! RemoteError &&
          error is! IsolateSpawnException &&
          error is! UnsupportedError) {
        rethrow;
      }
      if (generation != _generation || !_currentDocument) return null;
      return _result = const DocumentFindResult._(
        issue: DocumentFindIssue.unavailable,
      );
    }
    if (found == null || generation != _generation || !_currentDocument) {
      return null;
    }
    final matches = [
      for (final hit in found.hits)
        DocumentFindMatch._(indexed.runs[hit.run], hit),
    ];
    if (from != null) {
      final next = matches.indexWhere((match) => match.start >= from);
      _current = next < 0 ? 0 : next;
    }
    return _result = DocumentFindResult._(
      matches: List.unmodifiable(matches),
      issue: found.issue,
      skippedEmpty: found.skippedEmpty,
    );
  }

  String? preview(String replacement) {
    final match = current;
    if (match == null) return null;
    return expandDocumentReplacement(
      replacement,
      match._hit.groups,
      limit: _editor.sourceLimit,
    );
  }

  /// Applies current matches to unsaved editor text, not to disk. A caller
  /// must honor its workspace's existing read-only/write-in-progress gate.
  /// Use `nextOffset` to rescan after Replace One.
  DocumentReplaceResult replaceOne(
    String replacement, {
    bool composing = false,
  }) => _replace(replacement, all: false, composing: composing);

  DocumentReplaceResult replaceAll(
    String replacement, {
    bool composing = false,
  }) => _replace(replacement, all: true, composing: composing);

  DocumentReplaceResult _replace(
    String replacement, {
    required bool all,
    required bool composing,
  }) {
    if (composing || _input.composing) {
      return _refused(DocumentReplaceIssue.composing);
    }
    final found = result;
    final indexed = _indexed;
    if (found == null || found.issue != null) {
      return _refused(DocumentReplaceIssue.stale);
    }
    if (indexed == null || found.matches.isEmpty) return _refused(null);
    final selected = all ? found.matches : [found.matches[_current]];
    final limit = _editor.sourceLimit;
    if (replacement.length > limit) {
      return _refused(DocumentReplaceIssue.tooLarge);
    }
    final template = selected.first._hit.groups == null
        ? null
        : DocumentReplacementTemplate(replacement);
    final targets = <(DocumentFindMatch, String)>[];
    var inserted = 0;
    for (final match in selected) {
      final output = template == null
          ? replacement
          : template.expand(
              match._hit.groups,
              limit: math.max(limit - inserted, match.text.length),
            );

      if (output == null) return _refused(DocumentReplaceIssue.tooLarge);
      if (output == match.text) continue;
      if (!match._run.wholeCharacters(match._hit.start, match._hit.end)) {
        return _refused(DocumentReplaceIssue.grapheme);
      }
      if (_lineBreak.hasMatch(output) || output.contains('\u0000')) {
        return _refused(DocumentReplaceIssue.structure);
      }
      inserted += output.length;
      if (inserted > limit) return _refused(DocumentReplaceIssue.tooLarge);
      targets.add((match, output));
    }
    if (targets.isEmpty) return _refused(null);
    // Finishing a draft fence can reinterpret the rest of the document.
    // Do not make a replacement commit that transient parsing state.
    if (_input.parser.draft == indexed.source) {
      return _refused(DocumentReplaceIssue.structure);
    }

    final original = indexed.projection;
    final raw = _source.session.text;
    final expectedRows = original == null ? null : _expectedRows(targets);
    final RenderModel baseline;
    try {
      baseline = original?.model ?? _parser.parse(indexed.source);
    } on FlarkParseException {
      return _refused(DocumentReplaceIssue.structure);
    }
    final links = _linkTargets(baseline);
    final sourceTables = original == null ? _tableBlocks(baseline) : null;
    _FindEdit? edit;
    var exceedsLimit = false;
    // The rendered view tries literal text first, then escapes Markdown
    // punctuation if needed. Source view always uses the literal bytes.
    for (final escape
        in original == null ? const [false] : const [false, true]) {
      final edits = original == null
          ? [
              for (final (match, text) in targets)
                (start: match.start, end: match.end, value: text),
            ]
          : _makeEdits(baseline, targets, escape: escape);
      if (edits == null) return _refused(DocumentReplaceIssue.structure);
      final candidate = _applyEdits(raw, edits);
      final normalized = logicalLines(candidate.text);
      // A deletion between a bare CR and a bare LF can fuse them into one
      // CRLF despite editing neither separator. Splice length exposes that.
      final expectedLength =
          indexed.source.length + candidate.lastEnd - edits.last.end;
      if (normalized.length != expectedLength) {
        return _refused(DocumentReplaceIssue.structure);
      }
      if (normalized.length > limit || utf8.encode(normalized).length > limit) {
        exceedsLimit = true;
        continue;
      }
      if (!_source.canPreserveRawHistory(candidate.text) ||
          !_preservesMarkdown(
            original,
            normalized,
            expectedRows,
            links,
            sourceTables,
            edits,
          )) {
        continue;
      }
      edit = (
        raw: candidate.text,
        logical: normalized,
        first: edits.first.start,
        lastEnd: candidate.lastEnd,
        edits: edits,
      );
      break;
    }
    final accepted = edit;
    if (accepted == null) {
      return _refused(
        exceedsLimit
            ? DocumentReplaceIssue.tooLarge
            : DocumentReplaceIssue.structure,
      );
    }
    // One exact kernel splice records one normal undo step, publishing the raw
    // text once through SourceTextController. Unchanged separators stay intact.
    final end = targets.last.$1.end;
    final delta = accepted.logical.length - indexed.source.length;
    bool apply() => _source.withRawText(
      accepted.raw,
      () => _editor.replaceSourceRange(
        accepted.first,
        end,
        accepted.logical.substring(accepted.first, end + delta),
        expectedRevision: _editor.revision,
      ),
    );
    final applied =
        _sourceChanges?.withReplacements(accepted.edits, apply) ?? apply();
    if (!applied) return _refused(DocumentReplaceIssue.structure);
    final undo = _editor.history.undoTarget;
    if (undo != null) {
      // Flark preserves group IDs when undo/redo recreates their snapshots.
      _replacementGroups.add(undo.group);
      final history = _editor.history.checkpoint();
      // Age alone doesn't evict an undo group: a series of abandoned redo
      // branches can leave the original replacement as the active undo target.
      _replacementGroups.retainAll({
        for (final entry in history.undo) entry.group,
        for (final entry in history.redo) entry.group,
      });
    }
    return (count: targets.length, issue: null, nextOffset: accepted.lastEnd);
  }

  bool get canUndoReplacement {
    final entry = _editor.history.undoTarget;
    return !_input.composing &&
        entry != null &&
        _replacementGroups.contains(entry.group);
  }

  bool undoReplacement() => canUndoReplacement && _input.command(const Undo());

  static DocumentReplaceResult _refused(DocumentReplaceIssue? issue) =>
      (count: 0, issue: issue, nextOffset: null);

  bool _preservesMarkdown(
    Projection? before,
    String next,
    Map<int, _FindRowText>? expectedRows,
    List<_LinkTarget> links,
    List<_TableBlock>? sourceTables,
    List<_SourceEdit> edits,
  ) {
    try {
      final model = _parser.parse(next);
      // A destination must still belong to the same source owner. Comparing
      // only destination order misses references sliding onto adjacent labels.
      final offsets = _EditOffsets(edits);
      if (!listEquals([
        for (final link in links) _moveLink(link, offsets),
      ], _linkTargets(model))) {
        return false;
      }
      if (before == null) {
        // Source search can see syntax. A substitution must not silently
        // introduce a column or make an untouched neighbouring cell disappear.
        return listEquals([
          for (final block in sourceTables!) _moveTableBlock(block, offsets),
        ], _tableBlocks(model));
      }
      final after = Projection.of(model, next, options: _editor.options);
      final rows = after.rows
          .where((row) => row.kind != RowKind.blank)
          .iterator;
      for (final row in before.rows) {
        if (row.kind == RowKind.blank) continue;
        final expected = expectedRows![row.index];
        final text = expected?.text ?? row.text;
        if (row.kind == RowKind.paragraph && text.isEmpty) continue;
        if (!rows.moveNext()) return false;
        final actual = rows.current;
        if (_shape(row) != _shape(actual) ||
            text != actual.text ||
            !listEquals(expected?.styles ?? _styles(row), _styles(actual)) ||
            !listEquals(
              row.shells.map(_shell).toList(),
              actual.shells.map(_shell).toList(),
            )) {
          return false;
        }
      }
      return !rows.moveNext();
    } on FlarkParseException {
      return false;
    }
  }
}

final _lineBreak = RegExp(r'[\r\n\u0085\u2028\u2029]');

typedef _LinkTarget = ({
  int kind,
  int start,
  int end,
  String destination,
  String title,
});

List<_LinkTarget> _linkTargets(RenderModel model) => [
  for (var i = 0; i < model.runCount; i++)
    if (model.runKind(i) case final kind
        when kind == RunKind.link ||
            kind == RunKind.image ||
            kind == RunKind.autolink)
      (
        kind: kind,
        start: model.runStart(i),
        end: model.runEnd(i),
        destination: model.linkDestination(i),
        title: model.linkTitle(i),
      ),
];

_LinkTarget? _moveLink(_LinkTarget link, _EditOffsets offsets) {
  final start = offsets.at(link.start), end = offsets.at(link.end);
  if (start == null || end == null) return null;
  return (
    kind: link.kind,
    start: start,
    end: end,
    destination: link.destination,
    title: link.title,
  );
}

typedef _TableBlock = ({int kind, int start, int end, int detail, int? parent});

List<_TableBlock> _tableBlocks(RenderModel model) {
  final blocks = <_TableBlock>[];
  final indices = <int, int>{};
  for (var i = 0; i < model.blockCount; i++) {
    final kind = model.blockKind(i);
    if (kind != BlockKind.table &&
        kind != BlockKind.tableRow &&
        kind != BlockKind.tableCell) {
      continue;
    }
    // Give table descendants identities local to this filtered list. Editing
    // prose can add or remove unrelated blocks without affecting their table.
    indices[i] = blocks.length;
    blocks.add((
      kind: kind,
      start: model.blockStart(i),
      end: model.blockEnd(i),
      detail: kind == BlockKind.table
          ? model.tableAlignments(i)
          : model.blockFlags(i),
      parent: indices[model.blockParent(i)],
    ));
  }
  return blocks;
}

_TableBlock? _moveTableBlock(_TableBlock block, _EditOffsets offsets) {
  final start = offsets.at(block.start), end = offsets.at(block.end);
  if (start == null || end == null) return null;
  return (
    kind: block.kind,
    start: start,
    end: end,
    detail: block.detail,
    parent: block.parent,
  );
}

/// Maps retained Markdown boundaries through sorted, disjoint UTF-16 splices.
final class _EditOffsets {
  _EditOffsets(this.edits) {
    for (final edit in edits) {
      _delta.add(_delta.last + edit.value.length - (edit.end - edit.start));
    }
  }

  final List<_SourceEdit> edits;
  final _delta = [0];

  int? at(int offset) {
    var low = 0, high = edits.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (edits[mid].end <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low < edits.length && edits[low].start < offset) return null;
    return offset + _delta[low];
  }
}

final class _FindDocument {
  _FindDocument.projected(Projection projection)
    : source = projection.source,
      projection = projection {
    for (final row in projection.rows) {
      switch (row.kind) {
        case RowKind.paragraph:
        case RowKind.heading:
        case RowKind.tableCell:
        case RowKind.codeBlock:
          if (row.kind == RowKind.tableCell && row.tableRowBlock < 0) continue;
          var first = 0;
          final parts = row.segments;
          for (var i = 0; i <= parts.length; i++) {
            if (i < parts.length && !_boundary(parts[i])) continue;
            if (first < i) runs.add(_ProjectedFindRun(row, first, i));
            first = i + 1;
          }
        default:
          break;
      }
    }
  }

  _FindDocument.raw(this.source) : projection = null {
    var start = 0;
    while (start < source.length) {
      final newline = source.indexOf('\n', start);
      final end = newline < 0 ? source.length : newline;
      if (start < end) {
        runs.add(_RawFindRun(source.substring(start, end), start));
      }
      start = end + 1;
    }
  }

  final String source;
  final Projection? projection;
  final runs = <_FindRun>[];
  late final List<String> texts = [for (final run in runs) run.text];

  // Like the prototype's paragraphs and table cells, projected text is not
  // joined across line breaks or visible non-text objects.
  static bool _boundary(Segment part) =>
      part.lineBreak ||
      part.displayStart == part.displayEnd ||
      part.sourceStart == part.sourceEnd ||
      part.styles & (Style.image | Style.htmlInline | Style.footnoteRef) != 0;
}

sealed class _FindRun {
  _FindRun(this.text);
  final String text;

  int sourceOffset(int offset, {required bool end});

  // Regex works in code points; editing must not cut off an accent, modifier
  // or joiner. Compute boundaries once per touched non-ASCII run.
  late final Uint8List? _graphemes = _nonAscii.hasMatch(text)
      ? _characterBoundaries(text)
      : null;

  bool wholeCharacters(int start, int end) {
    final boundaries = _graphemes;
    return boundaries == null ||
        (boundaries[start] != 0 && boundaries[end] != 0);
  }
}

final _nonAscii = RegExp(r'[^\x00-\x7f]');

Uint8List _characterBoundaries(String text) {
  final offsets = Uint8List(text.length + 1)..[0] = 1;
  var end = 0;
  for (final cluster in text.characters) {
    end += cluster.length;
    offsets[end] = 1;
  }
  return offsets;
}

final class _RawFindRun extends _FindRun {
  _RawFindRun(super.text, this.start);
  final int start;

  @override
  int sourceOffset(int offset, {required bool end}) => start + offset;
}

final class _ProjectedFindRun extends _FindRun {
  _ProjectedFindRun(this.row, this.first, this.end)
    : displayStart = row.segments[first].displayStart,
      super(
        row.text.substring(
          row.segments[first].displayStart,
          row.segments[end - 1].displayEnd,
        ),
      );

  final ProjectedRow row;
  final int first, end, displayStart;

  int segmentAt(int offset) {
    var low = first, high = end;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (row.segments[mid].displayEnd <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  @override
  int sourceOffset(int offset, {required bool end}) {
    final display = displayStart + offset;
    final segment = row.segments[segmentAt(end ? display - 1 : display)];
    return _sourceOffset(segment, display, end: end);
  }
}

int _sourceOffset(Segment part, int offset, {required bool end}) => part.exact
    ? part.sourceStart + offset - part.displayStart
    : end
    ? part.sourceEnd
    : part.sourceStart;

typedef _SourceEdit = ({int start, int end, String value});
typedef _Target = (DocumentFindMatch, String);

typedef _StyleSpan = ({int length, int style});
typedef _FindRowText = ({String text, List<_StyleSpan> styles});

void _addStyle(List<_StyleSpan> styles, int length, int style) {
  if (length == 0) return;
  if (styles.isNotEmpty && styles.last.style == style) {
    styles[styles.length - 1] = (
      length: styles.last.length + length,
      style: style,
    );
  } else {
    styles.add((length: length, style: style));
  }
}

List<_StyleSpan> _styles(ProjectedRow row) {
  final styles = <_StyleSpan>[];
  for (final segment in row.segments) {
    _addStyle(styles, segment.displayLength, segment.styles);
  }
  return styles;
}

Map<int, _FindRowText> _expectedRows(List<_Target> targets) {
  final changed = <int, _FindRowText>{};
  var position = 0;
  while (position < targets.length) {
    final row = (targets[position].$1._run as _ProjectedFindRun).row;
    final text = StringBuffer();
    final styles = <_StyleSpan>[];
    var cursor = 0, segment = 0;
    void copyStyles(int end, {required bool keep}) {
      while (segment < row.segments.length && cursor < end) {
        final part = row.segments[segment];
        final stop = math.min(end, part.displayEnd);
        if (keep) _addStyle(styles, stop - cursor, part.styles);
        if (stop == part.displayEnd) segment++;
        cursor = stop;
      }
    }

    do {
      final (match, output) = targets[position++];
      final run = match._run as _ProjectedFindRun;
      final from = run.displayStart + match._hit.start;
      final to = run.displayStart + match._hit.end;
      text.write(row.text.substring(cursor, from));
      text.write(output);
      copyStyles(from, keep: true);
      _addStyle(
        styles,
        output.length,
        row.segments[run.segmentAt(from)].styles,
      );
      copyStyles(to, keep: false);
    } while (position < targets.length &&
        (targets[position].$1._run as _ProjectedFindRun).row.index ==
            row.index);
    text.write(row.text.substring(cursor));
    copyStyles(row.text.length, keep: true);
    changed[row.index] = (text: text.toString(), styles: styles);
  }
  return changed;
}

List<_SourceEdit>? _makeEdits(
  RenderModel model,
  List<_Target> targets, {
  required bool escape,
}) {
  final edits = <_SourceEdit>[];
  for (final (match, output) in targets) {
    final run = match._run as _ProjectedFindRun;
    final start = run.displayStart + match._hit.start;
    final end = run.displayStart + match._hit.end;
    for (var i = run.segmentAt(start); i < run.end; i++) {
      final part = run.row.segments[i];
      if (part.displayStart >= end) break;
      final from = math.max(part.displayStart, start);
      final to = math.min(part.displayEnd, end);
      if (!part.exact && (from != part.displayStart || to != part.displayEnd)) {
        // A decoded entity/escape is one source owner. Do not replace half.
        return null;
      }
      var sourceStart = _sourceOffset(part, from, end: false);
      if (part.run >= 0 && from == part.displayStart) {
        final owner = model.runParent(part.run);
        if (owner >= 0 &&
            owner < model.runCount &&
            model.runKind(owner) == RunKind.escape &&
            sourceStart == model.runContentStart(owner)) {
          // An ordinary backslash escape has a hidden prefix and an exact
          // child segment. The two belong to the same visible character.
          sourceStart = model.runStart(owner);
        }
      }
      final sourceEnd = _sourceOffset(part, to, end: true);
      if (edits.isNotEmpty && edits.last.end > sourceStart) return null;
      edits.add((
        start: sourceStart,
        end: sourceEnd,
        value: from == start ? _encode(output, run.row, part, escape) : '',
      ));
    }
  }
  return edits;
}

String _encode(String text, ProjectedRow row, Segment part, bool escape) {
  final table = row.kind == RowKind.tableCell;
  if (!escape || part.styles & Style.code != 0) {
    return table ? text.replaceAll('|', r'\|') : text;
  }
  return text.replaceAllMapped(_punctuation, (match) => '\\${match[0]}');
}

final _punctuation = RegExp(r'[!-/:-@\[-`{-~]');

/// Sorted UTF-16 source edits walk the raw text once. Repeatedly converting
/// each hit with rawOffsetForLogical would rescan the entire prefix per hit.
({String text, int lastEnd}) _applyEdits(String raw, List<_SourceEdit> edits) {
  var logical = 0, physical = 0, written = 0, delta = 0;
  final buffer = StringBuffer();
  int rawAt(int target) {
    while (logical < target) {
      if (raw.codeUnitAt(physical++) == 13 &&
          physical < raw.length &&
          raw.codeUnitAt(physical) == 10) {
        physical++;
      }
      logical++;
    }
    return physical;
  }

  for (final edit in edits) {
    final from = rawAt(edit.start);
    buffer.write(raw.substring(written, from));
    buffer.write(edit.value);
    written = rawAt(edit.end);
    delta += edit.value.length - (edit.end - edit.start);
  }
  buffer.write(raw.substring(written));
  return (text: buffer.toString(), lastEnd: edits.last.end + delta);
}

typedef _FindEdit = ({
  String raw,
  String logical,
  int first,
  int lastEnd,
  List<_SourceEdit> edits,
});

Object _shape(ProjectedRow row) => (
  row.kind,
  row.firstLine,
  row.lineCount,
  row.headingLevel,
  row.fenced,
  row.column,
  row.header,
  row.alignment,
);

Object _shell(Shell shell) => (
  shell.kind,
  shell.ordered,
  shell.start,
  shell.task,
  shell.checked,
  shell.itemIndex,
);
