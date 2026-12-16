// Adapted from OpenCode v2.5.0 packages/core/src/tool/plugin/file-diff.ts.
// See app/assets/opencode_session/LICENSE.opencode.
import 'dart:math' as math;

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;

typedef _Line = ({int op, String text});

List<String> _lines(String value) =>
    RegExp(r'[^\n]*\n|[^\n]+$').allMatches(value).map((m) => m[0]!).toList();

List<_Line> _diff(String before, String after) {
  final old = _lines(before), next = _lines(after);
  final dictionary = <String, int>{};
  final tokens = <String>[];
  Iterable<int> encode(List<String> lines) sync* {
    for (final line in lines) {
      yield dictionary.putIfAbsent(line, () {
        tokens.add(line);
        return tokens.length - 1;
      });
    }
  }

  final x = encode(old).toList(), y = encode(next).toList();
  if (tokens.length > 65536) {
    // The existing string diff consumes UTF-16 code units. A whole-file
    // preview is still exact when line cardinality exceeds that encoding.
    return [
      for (final line in old) (op: dmp.DIFF_DELETE, text: line),
      for (final line in next) (op: dmp.DIFF_INSERT, text: line),
    ];
  }
  return [
    for (final change in dmp.diff(
      String.fromCharCodes(x),
      String.fromCharCodes(y),
      checklines: false,
    ))
      for (final id in change.text.codeUnits)
        (op: change.operation, text: tokens[id]),
  ];
}

/// Unified metadata for the applied text. This is never a write instruction
/// and is generated after the physical effect has been verified.
Map<String, Object?> openCodeFileDiff(
  String path,
  String before,
  String after, {
  String status = 'modified',
}) {
  final changes = before == after ? const <_Line>[] : _diff(before, after);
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
