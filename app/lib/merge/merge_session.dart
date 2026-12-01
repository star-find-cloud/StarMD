import 'dart:math' as math;

import '../core/errors/app_error.dart';

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;

enum Resolution {
  automatic,
  unresolved,
  ours,
  theirs,
  oursFirst,
  theirsFirst,
  manual,
}

typedef _Draft = ({String? text, Resolution status});
typedef _Undo = ({List<MergeBlock> before, List<MergeBlock> after});
typedef _Edit = ({int start, int end, String insertion, bool ours});

/// A missing file is null. An existing, empty blob is the empty string.
class MergeBlock {
  MergeBlock._(
    this.baseStartLine,
    this.baseEndLine,
    this.base,
    this.ours,
    this.theirs,
  ) : _conflict = ours != theirs && ours != base && theirs != base {
    _draft = (
      text: ours == base ? theirs : ours,
      status: conflict ? Resolution.unresolved : Resolution.automatic,
    );
  }

  final int baseStartLine, baseEndLine;
  final String? base, ours, theirs;
  bool _conflict;
  bool get conflict => _conflict;
  late _Draft _draft;
  Resolution get status => _draft.status;
  String? get result => _draft.text;
}

/// Commands only affect the in-memory result. The caller applies finish() to Git.
class MergeSession {
  MergeSession._(List<MergeBlock> blocks) : _blocks = blocks;
  List<MergeBlock> _blocks;
  List<MergeBlock> get blocks => List.unmodifiable(_blocks);
  final _undo = <_Undo>[], _redo = <_Undo>[];

  factory MergeSession.fromTexts({
    required String? base,
    required String? ours,
    required String? theirs,
  }) {
    if ([base, ours, theirs].nonNulls.any((s) => s.contains('\x00'))) {
      throw const FormatException('Binary merge is unsupported');
    }
    final ancestor = _lines(base ?? '');
    if (base == null || ours == null || theirs == null) {
      return MergeSession._([
        MergeBlock._(0, ancestor.length, base, ours, theirs),
      ]);
    }
    final left = _edits(ancestor, _lines(ours), true);
    final right = _edits(ancestor, _lines(theirs), false);
    if (left == null || right == null) {
      // Beyond the line-token alphabet, preserve all input in a single block.
      return MergeSession._([
        MergeBlock._(0, ancestor.length, base, ours, theirs),
      ]);
    }
    final edits = [...left, ...right]
      ..sort(
        (a, b) => a.start != b.start
            ? a.start.compareTo(b.start)
            : a.end.compareTo(b.end),
      );
    final blocks = <MergeBlock>[];
    void unchanged(int start, int end) {
      final content = ancestor.sublist(start, end).join();
      blocks.add(MergeBlock._(start, end, content, content, content));
    }

    int consumed = 0;
    int i = 0;
    while (i < edits.length) {
      final first = i;
      final start = edits[i].start;
      int end = edits[i++].end;
      // Group intersecting edits, including colliding zero-width insertions.
      while (i < edits.length &&
          (edits[i].start == start || edits[i].start < end)) {
        end = math.max(end, edits[i++].end);
      }
      String materialize(bool ours) {
        int at = start;
        final text = StringBuffer();
        for (final e in edits.getRange(first, i).where((e) => e.ours == ours)) {
          text.writeAll(ancestor.getRange(at, e.start));
          text.write(e.insertion);
          at = e.end;
        }
        text.writeAll(ancestor.getRange(at, end));
        return text.toString();
      }

      if (consumed < start) unchanged(consumed, start);
      blocks.add(
        MergeBlock._(
          start,
          end,
          ancestor.sublist(start, end).join(),
          materialize(true),
          materialize(false),
        ),
      );
      consumed = end;
    }
    if (consumed < ancestor.length || blocks.isEmpty) {
      unchanged(consumed, ancestor.length);
    }
    return MergeSession._(blocks);
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get unresolved =>
      blocks.where((block) => block.status == Resolution.unresolved).length;
  String? get preview => blocks.length == 1
      ? blocks.single.result
      : blocks.map((b) => b.result!).join();
  String? finish() {
    if (unresolved > 0) throw StateError('Unresolved merge blocks');
    return preview;
  }

  void _change(int index, _Draft next) {
    final block = blocks[index];
    if (block._draft == next) return;
    final before = _copy(_blocks);
    block._draft = next;
    _record(before);
  }

  static List<MergeBlock> _copy(List<MergeBlock> value) => [
    for (final b in value)
      MergeBlock._(b.baseStartLine, b.baseEndLine, b.base, b.ours, b.theirs)
        .._conflict = b.conflict
        .._draft = b._draft,
  ];
  void _record(List<MergeBlock> before) {
    _undo.add((before: before, after: _copy(_blocks)));
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  /// UTF-16 range within Result. Intersected blocks are fused, preserving all
  /// three source ranges; only their resolution is invalidated. Unaffected
  /// blocks and accepted changes retain identity. Layout recomputes from ranges.
  void replaceRange(int start, int end, String insertion) {
    final text = preview ?? '';
    RangeError.checkValidRange(start, end, text.length);
    if (text.replaceRange(start, end, insertion) == text) return;
    var offset = 0;
    var first = -1, last = -1, firstOffset = 0, lastEnd = 0;
    for (var i = 0; i < _blocks.length; i++) {
      final next = offset + (_blocks[i].result?.length ?? 0);
      if (first < 0 && (start < next || (start == next && start == end))) {
        first = i;
        firstOffset = offset;
      }
      if (first >= 0) {
        last = i;
        lastEnd = next;
        if (end <= next) break;
      }
      offset = next;
    }
    if (first < 0) {
      first = last = _blocks.length - 1;
      firstOffset = text.length - (_blocks.last.result?.length ?? 0);
      lastEnd = text.length;
    }
    final before = _copy(_blocks);
    final group = _blocks.sublist(first, last + 1);
    String? joined(String? Function(MergeBlock) read) =>
        group.every((b) => read(b) == null)
        ? null
        : group.map(read).nonNulls.join();
    final fused = MergeBlock._(
      group.first.baseStartLine,
      group.last.baseEndLine,
      joined((b) => b.base),
      joined((b) => b.ours),
      joined((b) => b.theirs),
    );
    fused._conflict = group.any((b) => b.conflict);
    fused._draft = (
      text:
          text.substring(firstOffset, start) +
          insertion +
          text.substring(end, lastEnd),
      status: fused.conflict ? Resolution.unresolved : Resolution.manual,
    );
    _blocks.replaceRange(first, last + 1, [fused]);
    _record(before);
  }

  void editFullText(String text) {
    final old = preview ?? '';
    var first = 0, suffix = 0;
    while (first < old.length &&
        first < text.length &&
        old.codeUnitAt(first) == text.codeUnitAt(first)) {
      first++;
    }
    while (suffix < old.length - first &&
        suffix < text.length - first &&
        old.codeUnitAt(old.length - suffix - 1) ==
            text.codeUnitAt(text.length - suffix - 1)) {
      suffix++;
    }
    replaceRange(
      first,
      old.length - suffix,
      text.substring(first, text.length - suffix),
    );
  }

  void edit(int index, String text) {
    final status = blocks[index].conflict
        ? Resolution.unresolved
        : Resolution.manual;
    _change(index, (text: text, status: status));
  }

  void resolve(int index, Resolution choice) {
    final block = blocks[index];
    if (!block.conflict || choice == Resolution.automatic) {
      throw StateError(
        'Resolution requires a conflicting block and an explicit choice',
      );
    }
    String both(String? first, String? second) {
      if (first == null || second == null) throw StateError('A side is absent');
      return first + second;
    }

    final text = switch (choice) {
      Resolution.unresolved || Resolution.ours => block.ours,
      Resolution.theirs => block.theirs,
      Resolution.oursFirst => both(block.ours, block.theirs),
      Resolution.theirsFirst => both(block.theirs, block.ours),
      Resolution.manual => block.result,
      Resolution.automatic => throw StateError(
        'Automatic resolution cannot be selected',
      ),
    };
    _change(index, (text: text, status: choice));
  }

  void undo() {
    if (!canUndo) return;
    final change = _undo.removeLast();
    _blocks = _copy(change.before);
    _redo.add(change);
  }

  void redo() {
    if (!canRedo) return;
    final change = _redo.removeLast();
    _blocks = _copy(change.after);
    _undo.add(change);
  }

  // Stable serialized identifiers; never enum.index or translated labels.
  static const _status = {
    Resolution.automatic: 'automatic',
    Resolution.unresolved: 'unresolved',
    Resolution.ours: 'ours',
    Resolution.theirs: 'theirs',
    Resolution.oursFirst: 'ours_first',
    Resolution.theirsFirst: 'theirs_first',
    Resolution.manual: 'manual',
  };
  List<Object?> _encode(List<MergeBlock> blocks) => [
    for (final b in blocks)
      [
        b.baseStartLine,
        b.baseEndLine,
        b.base,
        b.ours,
        b.theirs,
        b.conflict,
        b.result,
        _status[b.status],
      ],
  ];
  Map<String, Object?> toJson() => {
    'version': 1,
    'blocks': _encode(_blocks),
    'undo': [
      for (final u in _undo) [_encode(u.before), _encode(u.after)],
    ],
    'redo': [
      for (final u in _redo) [_encode(u.before), _encode(u.after)],
    ],
  };
  factory MergeSession.fromJson(Map<String, dynamic> data) {
    try {
      if (data['version'] != 1) throw const FormatException();
      List<MergeBlock> decode(dynamic raw) {
        final blocks = <MergeBlock>[];
        for (final value in raw as List) {
          final v = value as List;
          final status = _status.entries
              .singleWhere((e) => e.value == v[7])
              .key;
          final b =
              MergeBlock._(
                  v[0] as int,
                  v[1] as int,
                  v[2] as String?,
                  v[3] as String?,
                  v[4] as String?,
                )
                .._conflict = v[5] as bool
                .._draft = (text: v[6] as String?, status: status);
          if (b.baseStartLine < 0 ||
              b.baseEndLine < b.baseStartLine ||
              (b.conflict && status == Resolution.automatic)) {
            throw const FormatException();
          }
          blocks.add(b);
        }
        if (blocks.isEmpty ||
            (blocks.length > 1 && blocks.any((b) => b.result == null))) {
          throw const FormatException();
        }
        return blocks;
      }

      final session = MergeSession._(decode(data['blocks']));
      for (final entry in [('undo', session._undo), ('redo', session._redo)]) {
        for (final h in data[entry.$1] as List) {
          entry.$2.add((before: decode(h[0]), after: decode(h[1])));
        }
        if (entry.$2.length > 100) throw const FormatException();
      }
      return session;
    } catch (_) {
      throw const AppError(AppErrorCode.mergeDraftIncompatible);
    }
  }
}

final _line = RegExp(r'[^\r\n]*(?:\r\n|\n|\r|$)');
List<String> _lines(String text) => [
  for (final m in _line.allMatches(text))
    if (m.start != m.end) m.group(0)!,
];

List<_Edit>? _edits(List<String> base, List<String> side, bool ours) {
  final ids = <String, int>{};
  final symbols = <String>[];
  int encode(String line) => ids.putIfAbsent(line, () {
    symbols.add(line);
    return symbols.length - 1;
  });
  final from = base.map(encode).toList();
  final to = side.map(encode).toList();
  if (symbols.length > 0xd800) return null;
  final diffs = dmp.diff(
    String.fromCharCodes(from),
    String.fromCharCodes(to),
    checklines: false,
  );
  final edits = <_Edit>[];
  int at = 0;
  int? start;
  final insertion = StringBuffer();
  void flush() {
    if (start == null) return;
    edits.add((
      start: start!,
      end: at,
      insertion: insertion.toString(),
      ours: ours,
    ));
    start = null;
    insertion.clear();
  }

  for (final diff in diffs) {
    if (diff.operation == dmp.DIFF_EQUAL) {
      flush();
      at += diff.text.length;
    } else {
      start ??= at;
      if (diff.operation == dmp.DIFF_DELETE) {
        at += diff.text.length;
      } else {
        insertion.writeAll(diff.text.codeUnits.map((id) => symbols[id]));
      }
    }
  }
  flush();
  return edits;
}
