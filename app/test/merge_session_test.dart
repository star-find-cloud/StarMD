import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/merge/merge_session.dart';

void main() {
  test('cross-block edits invalidate touched resolutions and restore anchors/history', () {
    final s = MergeSession.fromTexts(
      base: 'title\r\nA\nend',
      ours: 'title\r\nX\nend',
      theirs: 'title\r\nY\nend',
    );
    s.resolve(1, Resolution.oursFirst);
    final accepted = s.finish();
    s.replaceRange(3, s.preview!.length - 2, ' edited 📝 ');
    expect(s.blocks.length, 1);
    expect(s.unresolved, 1);
    expect(s.blocks.single.base, 'title\r\nA\nend');
    expect(s.preview, 'tit edited 📝 nd');
    s.resolve(0, Resolution.manual);
    final restored = MergeSession.fromJson(s.toJson());
    expect(restored.finish(), s.finish());
    restored.undo();
    expect(restored.unresolved, 1);
    restored.undo();
    expect(restored.finish(), accepted);
    expect(restored.blocks.length, 3);
    restored.redo();
    expect(restored.blocks.length, 1);
    final unknown = s.toJson();
    (unknown['blocks'] as List).first[7] = 'future_resolution';
    expect(() => MergeSession.fromJson(unknown), throwsA(isA<Exception>()));
  });
  MergeSession merge(String? base, String? ours, String? theirs) =>
      MergeSession.fromTexts(base: base, ours: ours, theirs: theirs);
  int conflict(MergeSession session) =>
      session.blocks.indexWhere((b) => b.conflict);

  test(
    'adjacent independent edits and identical replacements merge cleanly',
    () {
      expect(merge('A\nB', 'X\nB', 'A\nY').finish(), 'X\nY');
      expect(merge('A', 'X', 'X').finish(), 'X');
    },
  );
  test('same-line choice, manual confirmation, reset, undo and redo', () {
    final s = merge('A', 'X', 'Y');
    expect(s.unresolved, 1);
    expect(s.finish, throwsStateError);
    s.resolve(0, Resolution.theirs);
    expect(s.finish(), 'Y');
    s.edit(0, 'my draft');
    expect(s.finish, throwsStateError);
    s.resolve(0, Resolution.manual);
    expect(s.finish(), 'my draft');
    s.resolve(0, Resolution.unresolved);
    expect(s.preview, 'X');
    s.undo();
    expect(s.finish(), 'my draft');
    s.redo();
    expect(s.finish, throwsStateError);
    s.undo();
    s.resolve(0, Resolution.ours);
    expect(s.canRedo, false);
    expect(s.finish(), 'X');
  });
  test(
    'concurrent insertions share a zero-width ancestor and preserve order',
    () {
      final s = merge('A', 'X\nA', 'Y\nA');
      final i = conflict(s);
      expect(s.blocks[i].baseStartLine, s.blocks[i].baseEndLine);
      s.resolve(i, Resolution.oursFirst);
      expect(s.finish(), 'X\nY\nA');
      s.resolve(i, Resolution.theirsFirst);
      expect(s.finish(), 'Y\nX\nA');
    },
  );
  test('delete line versus modification requires a choice', () {
    final s = merge('A\nB', 'B', 'X\nB');
    expect(s.unresolved, 1);
    s.resolve(conflict(s), Resolution.ours);
    expect(s.finish(), 'B');
  });
  test('add/add, modify/delete, delete/modify and empty blob', () {
    final added = merge(null, 'X', 'Y');
    expect(added.unresolved, 1);
    expect(added.blocks.single.base, isNull);
    final deleted = merge('A', 'X', null);
    expect(deleted.unresolved, 1);
    deleted.resolve(0, Resolution.theirs);
    expect(deleted.finish(), isNull);
    final empty = merge('A', null, '');
    expect(empty.unresolved, 1);
    empty.resolve(0, Resolution.theirs);
    expect(empty.finish(), '');
    expect(merge(null, '', '').finish(), '');
    expect(merge('A', null, null).finish(), isNull);
  });
  test(
    'preserves BOM, mixed terminators, literal conflict marker and Unicode',
    () {
      const base = '\ufeff# 设计\r\n重复\r\n旧甲\r\n重复\r\n旧乙\n<<<<<<< 示例';
      final left = base.replaceFirst('旧甲', '炔 👩‍💻');
      final right = base.replaceFirst('旧乙', 'é  ');
      expect(merge(base, left, right).finish(), left.replaceFirst('旧乙', 'é  '));
      expect(() => merge('A', 'A\x00B', 'T'), throwsFormatException);
    },
  );
  test(
    'random line edit scripts reconstruct all three original byte sequences',
    () {
      final rng = Random(20261127);
      String source() => List.generate(
        rng.nextInt(10),
        (_) => ['a\n', 'a\n', 'b\n', '🐈\r\n', 'c'][rng.nextInt(5)],
      ).join();
      for (int i = 0; i < 250; i++) {
        final base = source(), ours = source(), theirs = source();
        final s = merge(base, ours, theirs);
        expect(s.blocks.map((b) => b.base).join(), base);
        expect(s.blocks.map((b) => b.ours).join(), ours);
        expect(s.blocks.map((b) => b.theirs).join(), theirs);
        expect(merge(base, ours, base).finish(), ours);
        expect(merge(base, base, theirs).finish(), theirs);
      }
    },
  );
}
