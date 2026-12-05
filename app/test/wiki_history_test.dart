import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_store.dart';

WikiRelation rule(String id, String claim) => WikiRelation(
  id,
  '药剂',
  'rules.md',
  '0' * 64,
  claim,
  facet: 'duration',
  headingPath: '["道具"]',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('atomic changes, stale heads, both parents, late deletion and intentional recreation', () async {
    final dir = Directory.systemTemp.createTempSync('wiki-history');
    addTearDown(() => dir.deleteSync(recursive: true));
    final a = await WikiStore.open(File('${dir.path}/a'), create: true);
    addTearDown(a.close);
    final ah = WikiHistory(a);
    final root = ah.head;
    expect(
      () =>
          ah.write(root, {'x': rule('x', '1'), 'bad': rule('different', '2')}),
      throwsA(anything),
    );
    expect(a.relations, isEmpty);
    expect(ah.head, root);
    expect(ah.ancestors(root), hasLength(1));
    final initial = ah.write(root, {
      'x': rule('x', '10'),
      'ref': rule('ref', 'original'),
    });
    expect(ah.revision(initial).changes.keys, unorderedEquals(['x', 'ref']));
    await a.snapshot(File('${dir.path}/b'));
    final b = await WikiStore.open(File('${dir.path}/b'), writable: true);
    addTearDown(b.close);
    final bh = WikiHistory(b);
    final left = ah.write(initial, {'x': rule('x', '20')});
    final right = bh.write(initial, {'x': rule('x', '30')});
    final resolution = ah.write(
      left,
      {'x': null},
      merged: bh,
      otherHead: right,
    );
    expect(ah.revision(resolution).second, right);
    expect(ah.ancestors(resolution).keys, containsAll([initial, left, right]));
    expect(a.relations.containsKey('x'), isFalse);
    expect(() => ah.write(right, {'x': rule('x', '30')}), throwsA(anything));
    final recreated = ah.write(resolution, {'x': rule('x', '30')});
    expect(recreated, isNot(right));
    expect(ah.revision(recreated).changes['x']!.before, isNull);
    expect(ah.write(recreated, {'x': rule('x', '30')}), recreated);
  });
}
