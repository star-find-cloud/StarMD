import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/file_tools/opencode_file_diff.dart';

void main() {
  test(
    'one line in 65,536 distinct lines is one deletion and one addition',
    () {
      final old = List.generate(65536, (i) => 'number $i\n');
      final next = List.of(old)..[32123] = 'corrected 32123\n';
      final result = openCodeFileDiff('large.txt', old.join(), next.join());
      expect(result['additions'], 1);
      expect(result['deletions'], 1);
      expect(result['patch'], contains('-number 32123\n+corrected 32123\n'));
      expect(result['patch'], isNot(contains('-number 0\n')));
    },
  );

  test(
    'retains an arbitrarily long unchanged middle between distinct edit blocks',
    () {
      final middle = List.generate(70000, (i) => 'same $i\n').join();
      final result = openCodeFileDiff(
        'multi.txt',
        'old\n${middle}end\n',
        'first\n${middle}last\n',
      );
      expect(result['additions'], 2);
      expect(result['deletions'], 2);
      expect(
        RegExp(r'^@@ ', multiLine: true).allMatches(result['patch'] as String),
        hasLength(2),
      );
    },
  );

  test('shortest edits agree with a simple reference for repeated lines', () {
    final random = Random(222);
    List<String> lines() =>
        List.generate(random.nextInt(15), (_) => '${random.nextInt(5)}\n');
    for (var run = 0; run < 1000; run++) {
      final old = lines(), next = lines();
      final lcs = List.generate(
        old.length + 1,
        (_) => List.filled(next.length + 1, 0),
      );
      for (var i = old.length - 1; i >= 0; i--) {
        for (var j = next.length - 1; j >= 0; j--) {
          lcs[i][j] = old[i] == next[j]
              ? 1 + lcs[i + 1][j + 1]
              : max(lcs[i + 1][j], lcs[i][j + 1]);
        }
      }
      final result = openCodeFileDiff('sample.txt', old.join(), next.join());
      expect(
        result['additions'],
        next.length - lcs[0][0],
        reason: 'before=$old after=$next',
      );
      expect(
        result['deletions'],
        old.length - lcs[0][0],
        reason: 'before=$old after=$next',
      );
    }
  });
}
