import 'dart:math' as math;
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
typedef _Undo = ({int index, _Draft before, _Draft after});
typedef _Edit = ({int start, int end, String insertion, bool ours});

/// A missing file is null. An existing, empty blob is the empty string.
class MergeBlock {
  MergeBlock._(
    this.baseStartLine,
    this.baseEndLine,
    this.base,
    this.ours,
    this.theirs,
  ) : conflict = ours != theirs && ours != base && theirs != base {
    _draft = (
      text: ours == base ? theirs : ours,
      status: conflict ? Resolution.unresolved : Resolution.automatic,
    );
  }

  final int baseStartLine, baseEndLine;
  final String? base, ours, theirs;
  final bool conflict;
  late _Draft _draft;
  Resolution get status => _draft.status;
  String? get result => _draft.text;
}

/// Commands only affect the in-memory result. The caller applies finish() to Git.
class MergeSession {
  MergeSession._(List<MergeBlock> blocks) : blocks = List.unmodifiable(blocks);
  final List<MergeBlock> blocks;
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
    if (consumed < ancestor.length || blocks.isEmpty)
      unchanged(consumed, ancestor.length);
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
    _undo.add((index: index, before: block._draft, after: next));
    _redo.clear();
    block._draft = next;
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
    blocks[change.index]._draft = change.before;
    _redo.add(change);
  }

  void redo() {
    if (!canRedo) return;
    final change = _redo.removeLast();
    blocks[change.index]._draft = change.after;
    _undo.add(change);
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
