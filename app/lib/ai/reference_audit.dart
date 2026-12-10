import 'dart:collection';
import 'dart:math';

enum ReferenceStatus { pending, resolved, missing, ambiguous, unverified }

/// [line] is the display line (one-based) within the authorized document.
typedef ReferenceFinding = ({int line, String target, ReferenceStatus status});

/// Half-open UTF-16 offsets within one immutable, authorized snapshot.
typedef AuditRange = ({int start, int end});

/// In-memory, read-only check of one document. The caller owns invalidation and
/// must revalidate the snapshot before each read and before publishing results.
/// One read consumes one segment, including retries that add no coverage.
class ReferenceAudit {
  ReferenceAudit(
    this._text, {
    this.segmentUnits = 65536,
    this.maxSegments = 32,
  }) {
    if (segmentUnits < 2) {
      throw ArgumentError.value(segmentUnits, 'segmentUnits');
    }
    if (maxSegments < 1) throw ArgumentError.value(maxSegments, 'maxSegments');
  }

  final String _text;
  final int segmentUnits, maxSegments;
  final _ranges = <AuditRange>[];
  final _parser = _References();
  List<ReferenceFinding>? _report;
  int _segments = 0, _readUnits = 0, _coveredUnits = 0;

  int get totalUnits => _text.length;
  int get coveredUnits => _coveredUnits;
  int get repeatedUnits => _readUnits - coveredUnits;
  int get segments => _segments;
  bool get allRead => coveredUnits == totalUnits;
  bool get complete => _report != null;
  bool get exhausted => !allRead && segments >= maxSegments;
  int get nextOffset =>
      _ranges.isEmpty || _ranges.first.start != 0 ? 0 : _ranges.first.end;
  int get pendingCount => complete ? 0 : _parser.uses.length;
  List<AuditRange> get covered => UnmodifiableListView(_ranges);
  List<AuditRange> get gaps {
    final result = <AuditRange>[];
    var start = 0;
    for (final range in _ranges) {
      if (start < range.start) result.add((start: start, end: range.start));
      start = range.end;
    }
    if (start < totalUnits) result.add((start: start, end: totalUnits));
    return List.unmodifiable(result);
  }

  List<ReferenceFinding> get findings =>
      _report ??
      List.unmodifiable([
        for (final use in _parser.uses)
          (line: use.line, target: use.target, status: ReferenceStatus.pending),
      ]);

  /// Consume at most one segment from the first hole. Keep CRLF and surrogate
  /// pairs intact, including when the segment would end in the middle of one.
  bool readNext() {
    if (allRead || exhausted) return false;
    final hole = gaps.first;
    var end = min(hole.end, hole.start + segmentUnits);
    if (!_boundary(end)) end--;
    return readRange(hole.start, end);
  }

  bool _boundary(int offset) {
    if (offset == 0 || offset == totalUnits) return true;
    final a = _text.codeUnitAt(offset - 1), b = _text.codeUnitAt(offset);
    return !(a == 13 && b == 10 ||
        a >= 0xd800 && a <= 0xdbff && b >= 0xdc00 && b <= 0xdfff);
  }

  /// Record one actual page. Out-of-order pages are retained until preceding
  /// gaps close, because a missing line can change the fence state of the tail.
  /// A duplicate consumes budget but returns false so the caller can stop.
  bool readRange(int start, int end) {
    if (allRead || exhausted) return false;
    RangeError.checkValidRange(start, end, totalUnits);
    if (end <= start ||
        end - start > segmentUnits ||
        !_boundary(start) ||
        !_boundary(end)) {
      throw ArgumentError('Invalid audit segment');
    }
    _segments++;
    _readUnits += end - start;
    final before = coveredUnits;
    final prefix = nextOffset;
    var i = 0;
    while (i < _ranges.length && _ranges[i].end < start) {
      i++;
    }
    while (i < _ranges.length && _ranges[i].start <= end) {
      final old = _ranges.removeAt(i);
      start = min(start, old.start);
      end = max(end, old.end);
      _coveredUnits -= old.end - old.start;
    }
    _ranges.insert(i, (start: start, end: end));
    _coveredUnits += end - start;
    if (nextOffset > prefix) {
      _parser.scan(_text, prefix, nextOffset);
    }
    return coveredUnits > before;
  }

  /// Publish cross-segment conclusions atomically. An interrupted or premature
  /// summary never marks a partially checked document complete.
  void summarize() {
    if (!allRead) throw StateError('Unread document ranges');
    _report ??= List.unmodifiable(_parser.uses.map(_parser.resolve));
  }
}

enum _Kind { link, definition, marker }

typedef _Use = ({int line, String target, _Kind kind});

class _References {
  final uses = <_Use>[];
  final _anchors = <String, int>{}, _ids = <String, int>{};
  final _definitions = <String, String?>{};
  static final _break = RegExp(r'\r\n?|\n');
  static final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  static final _heading = RegExp(r'^ {0,3}#{1,6}[ \t]+(.+)$');
  static final _setext = RegExp(r'^ {0,3}(?:=+|-+)[ \t]*$');
  static final _slugPunctuation = RegExp(
    r'[^\p{L}\p{M}\p{N}_\s-]',
    unicode: true,
  );
  static final _definition = RegExp(
    r'^ {0,3}\[([^\[\]]{1,999})\]:[ \t]*(?:<([^>]+)>|(\S+))',
  );
  static final _space = RegExp(r'\s+');
  static final _inlineStart = RegExp(r'\[|<|`|REF=|ID=');
  static final _tokens = RegExp(
    r'''\\.|(`+)|(<[aA]\s+[^>]{0,1024}>)|\[([^\[\]]{0,999})\](?:\(\s*(?:<([^>]{1,1024})>|([^\s)]{1,1024}))(?:\s+["'][^"']{0,512}["'])?\s*\)|\[([^\[\]]{0,999})\])|(REF|ID)=([\p{L}\p{N}_-]{1,256})''',
    unicode: true,
  );
  static final _anchor = RegExp(
    r'''\s(?:id|name)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))''',
    caseSensitive: false,
  );

  int _lineIndex = 0, _lineStart = 0;
  bool _continuation = false, _skipLine = false;
  String? _fenceRun, _previousTitle, _inline;
  // Bound temporary text even for a single paragraph hundreds of pages long.
  // The lookahead covers a complete supported inline token at the cut.
  static const _window = 8192, _lookahead = 4096;

  void scan(String text, int start, int end) {
    final page = text.substring(start, end);
    for (final newline in _break.allMatches(page)) {
      _consume(text, start + newline.start, true);
      _lineStart = start + newline.end;
      _lineIndex++;
    }
    _consume(text, end, end == text.length);
  }

  void _consume(String text, int end, bool finish) {
    while (end - _lineStart >= _window) {
      var cut = _lineStart + _window - _lookahead;
      if (text.codeUnitAt(cut) & 0xfc00 == 0xdc00) cut--;
      final part = text.substring(_lineStart, _lineStart + _window);
      _lineStart += _parse(part, cut - _lineStart, false);
      _continuation = true;
    }
    if (!finish) return;
    final line = text.substring(_lineStart, end);
    _parse(line, line.length, true);
    _continuation = _skipLine = false;
    _inline = null;
  }

  void _add(Map<String, int> counts, String key) {
    if (key.isNotEmpty) counts[key] = (counts[key] ?? 0) + 1;
  }

  String _label(String value) =>
      value.trim().toLowerCase().replaceAll(_space, ' ');
  void _title(String value) {
    final slug = value
        .trim()
        .toLowerCase()
        .replaceAll(_slugPunctuation, '')
        .trim()
        .replaceAll(_space, '-');
    _add(_anchors, slug);
  }

  int _parse(String line, int cut, bool finish) {
    if (!_continuation) {
      final previous = _previousTitle;
      _previousTitle = null;
      final fence = _fence.firstMatch(line);
      final run = fence?[1];
      final open = _fenceRun;
      if (open != null) {
        if (run != null &&
            run.startsWith(open) &&
            finish &&
            fence![2]!.trim().isEmpty) {
          _fenceRun = null;
        }
        _skipLine = true;
      } else if (run != null &&
          (run.startsWith('~') || !fence![2]!.contains('`'))) {
        _fenceRun = run;
        _skipLine = true;
      } else if (line.startsWith('    ') || line.startsWith('\t')) {
        _skipLine = true;
      } else if (_definition.firstMatch(line) case final match?) {
        final key = _label(match[1]!);
        _definitions[key] = _definitions.containsKey(key)
            ? null
            : match[2] ?? match[3];
        _skipLine = true;
      } else if (finish) {
        final heading = _heading.firstMatch(line);
        if (heading != null) {
          _title(heading[1]!.replaceFirst(RegExp(r'[ \t]+#+[ \t]*$'), ''));
        } else if (previous != null && _setext.hasMatch(line)) {
          _title(previous);
        } else if (line.trim().isNotEmpty) {
          _previousTitle = line;
        }
      }
    }
    if (_skipLine || !_inlineStart.hasMatch(line)) return cut;
    var consumed = cut;
    for (final m in _tokens.allMatches(line)) {
      if (m.start >= cut) break;
      consumed = max(consumed, m.end);
      if (m[1] case final ticks?) {
        if (_inline == null) {
          _inline = ticks;
        } else if (_inline == ticks) {
          _inline = null;
        }
        continue;
      }
      if (_inline != null) continue;
      final number = _lineIndex + 1;
      if (m[2] case final tag?) {
        for (final a in _anchor.allMatches(tag)) {
          _add(_anchors, a[1] ?? a[2] ?? a[3]!);
        }
      } else if (m[6] case final label?) {
        uses.add((
          line: number,
          target: label.isEmpty ? m[3]! : label,
          kind: _Kind.definition,
        ));
      } else if (m[3] != null) {
        uses.add((line: number, target: m[4] ?? m[5]!, kind: _Kind.link));
      } else if (m[7] == 'REF') {
        uses.add((line: number, target: 'REF=${m[8]}', kind: _Kind.marker));
      } else if (m[7] == 'ID') {
        _add(_ids, m[8]!);
      }
    }
    return consumed;
  }

  ReferenceStatus _count(int? count) => switch (count) {
    null => ReferenceStatus.missing,
    1 => ReferenceStatus.resolved,
    _ => ReferenceStatus.ambiguous,
  };

  ReferenceStatus _destination(String value) {
    if (!value.startsWith('#') || value.length == 1) {
      return ReferenceStatus.unverified;
    }
    try {
      return _count(_anchors[Uri.decodeComponent(value.substring(1))]);
    } on FormatException {
      return ReferenceStatus.unverified;
    } on ArgumentError {
      return ReferenceStatus.unverified;
    }
  }

  ReferenceFinding resolve(_Use use) {
    var target = use.target;
    final ReferenceStatus status;
    switch (use.kind) {
      case _Kind.marker:
        status = _count(_ids[target.substring(4)]);
      case _Kind.link:
        status = _destination(target);
      case _Kind.definition:
        final key = _label(target);
        final destination = _definitions[key];
        target = '[$target]';
        if (destination != null) {
          target = '$target → $destination';
          status = _destination(destination);
        } else {
          status = _definitions.containsKey(key)
              ? ReferenceStatus.ambiguous
              : ReferenceStatus.missing;
        }
    }
    return (line: use.line, target: target, status: status);
  }
}
