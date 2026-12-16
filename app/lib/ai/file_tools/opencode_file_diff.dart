// Adapted from OpenCode v2.5.0 packages/core/src/tool/plugin/file-diff.ts.
// See app/assets/opencode_session/LICENSE.opencode.
import 'dart:math' as math;

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;

typedef _Line = ({int op, String text});

List<String> _lines(String value) =>
    RegExp(r'[^\n]*\n|[^\n]+$').allMatches(value).map((m) => m[0]!).toList();

Iterable<_Line> _diff(
  List<String> old,
  List<String> next,
  int a,
  int b,
  int c,
  int d,
) sync* {
  while (a < b && c < d && old[a] == next[c]) {
    yield (op: dmp.DIFF_EQUAL, text: old[a]);
    a++;
    c++;
  }
  var suffix = 0;
  while (a < b && c < d && old[b - 1] == next[d - 1]) {
    b--;
    d--;
    suffix++;
  }

  final split = a < b && c < d ? _bisect(old, next, a, b, c, d) : null;
  if (split != null) {
    final (x, y) = split;
    yield* _diff(old, next, a, x, c, y);
    yield* _diff(old, next, x, b, y, d);
  } else {
    for (var i = a; i < b; i++) {
      yield (op: dmp.DIFF_DELETE, text: old[i]);
    }
    for (var j = c; j < d; j++) {
      yield (op: dmp.DIFF_INSERT, text: next[j]);
    }
  }
  for (var i = b; i < b + suffix; i++) {
    yield (op: dmp.DIFF_EQUAL, text: old[i]);
  }
}

/// Myers middle split over actual lines, not a UTF-16 encoding of line IDs.
/// Both frontiers store one x coordinate per reachable diagonal. Space is
/// linear in the two range lengths, regardless of how many unique lines exist.
(int, int)? _bisect(
  List<String> old,
  List<String> next,
  int a,
  int b,
  int c,
  int d,
) {
  final n = b - a, m = d - c;
  // If the two remainders share no line, there cannot be a matching snake.
  final possible = <String>{for (var i = a; i < b; i++) old[i]};
  if (!next.getRange(c, d).any(possible.contains)) return null;

  final max = (n + m + 1) ~/ 2;
  final delta = n - m;
  final odd = delta.isOdd;
  final center = max + 1, width = center * 2 + 1;
  final forward = List<int>.filled(width, -1);
  final back = List<int>.filled(width, -1);
  forward[center + 1] = 0;
  back[center + 1] = 0;

  (int, int)? split(int x, int y) =>
      x == 0 && y == 0 || x == n && y == m ? null : (a + x, c + y);

  for (var distance = 0; distance <= max; distance++) {
    for (var k = -distance; k <= distance; k += 2) {
      if (k < -m || k > n) continue;
      final index = center + k;
      var x =
          k == -distance ||
              (k != distance && forward[index - 1] < forward[index + 1])
          ? forward[index + 1]
          : forward[index - 1] + 1;
      var y = x - k;
      if (x < 0 || y < 0 || x > n || y > m) {
        forward[index] = -1;
        continue;
      }
      while (x < n && y < m && old[a + x] == next[c + y]) {
        x++;
        y++;
      }
      forward[index] = x;
      final other = center + delta - k;
      if (odd &&
          other >= 0 &&
          other < width &&
          back[other] >= 0 &&
          x >= n - back[other]) {
        return split(x, y);
      }
    }
    for (var k = -distance; k <= distance; k += 2) {
      if (k < -m || k > n) continue;
      final index = center + k;
      var x =
          k == -distance || (k != distance && back[index - 1] < back[index + 1])
          ? back[index + 1]
          : back[index - 1] + 1;
      var y = x - k;
      if (x < 0 || y < 0 || x > n || y > m) {
        back[index] = -1;
        continue;
      }
      while (x < n && y < m && old[b - x - 1] == next[d - y - 1]) {
        x++;
        y++;
      }
      back[index] = x;
      final other = center + delta - k;
      if (!odd &&
          other >= 0 &&
          other < width &&
          forward[other] >= 0 &&
          forward[other] >= n - x) {
        final xAhead = forward[other];
        return split(xAhead, xAhead - (delta - k));
      }
    }
  }
  return null;
}

/// Unified metadata for the applied text. This is never a write instruction
/// and is generated after the physical effect has been verified.
Map<String, Object?> openCodeFileDiff(
  String path,
  String before,
  String after, {
  String status = 'modified',
}) {
  final old = _lines(before), next = _lines(after);
  final changes = before == after
      ? const <_Line>[]
      : _diff(old, next, 0, old.length, 0, next.length).toList();
  final output = StringBuffer(
    'Index: $path\n${'=' * 67}\n--- $path\n+++ $path\n',
  );
  var additions = 0, deletions = 0;
  final regions = <(int, int)>[];
  for (var i = 0; i < changes.length; i++) {
    if (changes[i].op == dmp.DIFF_EQUAL) continue;
    if (changes[i].op == dmp.DIFF_INSERT) {
      additions++;
    } else {
      deletions++;
    }
    final start = math.max(0, i - 4);
    final end = math.min(changes.length, i + 5);
    if (regions.isNotEmpty && regions.last.$2 >= start) {
      regions[regions.length - 1] = (regions.last.$1, end);
    } else {
      regions.add((start, end));
    }
  }
  var oldLine = 1, newLine = 1, previous = 0;
  for (final (start, end) in regions) {
    for (; previous < start; previous++) {
      if (changes[previous].op != dmp.DIFF_INSERT) oldLine++;
      if (changes[previous].op != dmp.DIFF_DELETE) newLine++;
    }
    final segment = changes.getRange(start, end);
    final oldCount = segment.where((c) => c.op != dmp.DIFF_INSERT).length;
    final newCount = segment.where((c) => c.op != dmp.DIFF_DELETE).length;
    output.writeln(
      '@@ -${oldCount == 0 ? oldLine - 1 : oldLine},$oldCount +${newCount == 0 ? newLine - 1 : newLine},$newCount @@',
    );
    for (final line in segment) {
      output.write(switch (line.op) {
        dmp.DIFF_INSERT => '+',
        dmp.DIFF_DELETE => '-',
        _ => ' ',
      });
      output.write(line.text);
      if (!line.text.endsWith('\n')) {
        output.write('\n\\ No newline at end of file\n');
      }
    }
  }
  return {
    'file': path,
    'patch': output.toString(),
    'status': status,
    'additions': additions,
    'deletions': deletions,
  };
}
