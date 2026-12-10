import 'dart:collection';

import 'package:flark/flark.dart';

import 'ai_scope.dart';

/// Title metadata owned by one request and built from its immutable snapshot.
/// Offsets and line numbers are relative to the authorized text.
class HeadingIndex {
  HeadingIndex(AiDocumentSnapshot snapshot) {
    final controller = snapshot.controller;
    final engine = controller.engine;
    // The live outline can contain fallback paragraphs. In source mode its
    // projection is unavailable, so parse the same logical source on demand.
    final document = engine.sourceMode
        ? FlarkDocument.load(engine.source, controller.lease.backend)
        : engine.document;
    final raw = snapshot.raw;
    final mapping = _RawOffsets(raw);
    final firstLine = mapping.lineAt(snapshot.start);
    final headings = <({ProjectedRow row, int start, int end, int line})>[];
    for (final row in document.projection.rows) {
      if (row.kind != RowKind.heading) continue;
      final start = mapping.rawOffset(document.model.blockStart(row.block));
      final end = mapping.rawOffset(document.model.blockEnd(row.block));
      // Heading block ends can include a line ending. A range ending just
      // before that separator still includes the complete heading.
      var titleEnd = end;
      while (titleEnd > start &&
          (raw.codeUnitAt(titleEnd - 1) == 10 ||
              raw.codeUnitAt(titleEnd - 1) == 13)) {
        titleEnd--;
      }
      headings.add((
        row: row,
        start: start,
        end: titleEnd,
        line: row.firstLine - firstLine + 1,
      ));
    }
    if (!snapshot.selectedRange && headings.length == 1) {
      final h = headings.single;
      _onlyHeading =
          raw.substring(0, h.start).trim().isEmpty &&
          raw.substring(h.end).trim().isEmpty;
    }
    final nextStart = List.filled(7, snapshot.end);
    final sectionEnds = List.filled(headings.length, snapshot.end);
    for (var i = headings.length - 1; i >= 0; i--) {
      final h = headings[i];
      final level = h.row.headingLevel;
      sectionEnds[i] = nextStart[level];
      for (var l = level; l <= 6; l++) {
        nextStart[l] = h.start.clamp(0, snapshot.end);
      }
    }
    final parents = <({int level, String? title})>[];
    for (final (i, h) in headings.indexed) {
      final level = h.row.headingLevel;
      while (parents.isNotEmpty && parents.last.level >= level) {
        parents.removeLast();
      }
      final visible = snapshot.start <= h.start && h.end <= snapshot.end;
      final title = visible ? h.row.text.trim() : null;
      if (title != null && title.isNotEmpty && title.length <= maxTitleLength) {
        final candidate = HeadingCandidate(
          title,
          [
            for (final parent in parents)
              if (parent.title case final name?) name,
          ],
          level,
          h.line,
          h.start - snapshot.start,
          sectionEnds[i] - snapshot.start,
        );
        _byTitle.putIfAbsent(normalize(title), () => []).add(candidate);
      }
      parents.add((
        level: level,
        title: title != null && title.length <= maxTitleLength ? title : null,
      ));
    }
  }

  bool _onlyHeading = false;
  bool get onlyHeading => _onlyHeading;
  static const maxTitleLength = 512;
  final _byTitle = <String, List<HeadingCandidate>>{};

  static String normalize(String title) => title.trim().toLowerCase();

  List<HeadingCandidate> find(String title) =>
      UnmodifiableListView(_byTitle[normalize(title)] ?? const []);
}

class HeadingCandidate {
  HeadingCandidate(
    this.title,
    List<String> parents,
    this.level,
    this.line,
    this.start,
    this.end,
  ) : parents = List.unmodifiable(parents);

  final String title;
  final List<String> parents;
  final int level, line, start, end;

  Map<String, Object> toJson() => {
    'title': title,
    'parent_path': parents,
    'level': level,
    'line': line,
    'start_offset_utf16': start,
    'end_offset_utf16': end,
  };
}

/// Flark uses logical LF lines. Only the CR removed from CRLF shifts a
/// position. Store those positions once so each heading maps in log time.
class _RawOffsets {
  _RawOffsets(this.raw) {
    for (final match in _crlf.allMatches(raw)) {
      _removedCr.add(match.start - _removedCr.length);
    }
  }

  static final _crlf = RegExp(r'\r\n');
  static final _lineBreak = RegExp(r'\r\n|\r|\n');
  final String raw;
  final _removedCr = <int>[];

  int rawOffset(int logical) {
    var low = 0, high = _removedCr.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_removedCr[middle] < logical) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return logical + low;
  }

  int lineAt(int offset) {
    if (offset == 0) return 0;
    var lines = 0;
    for (final match in _lineBreak.allMatches(raw)) {
      if (match.end > offset) break;
      lines++;
    }
    return lines;
  }
}
