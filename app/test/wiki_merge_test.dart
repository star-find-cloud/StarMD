import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_merge.dart';

import 'package:starmd/core/errors/app_error.dart';

import 'wiki_history_test.dart' show rule;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late WikiHistory a;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('wiki-merge');
    addTearDown(() => dir.deleteSync(recursive: true));
    a = WikiHistory(await WikiStore.open(File('${dir.path}/a'), create: true));
    addTearDown(a.store.close);
  });
  Future<WikiHistory> clone(WikiHistory source, String name) async {
    final file = File('${dir.path}/$name');
    await source.store.snapshot(file);
    final copy = await WikiStore.open(file, writable: true);
    addTearDown(copy.close);
    return WikiHistory(copy);
  }

  test('unknown schema and unrelated library are preserved', () async {
    final file = File('${dir.path}/separate');
    final other = await WikiStore.open(file, create: true);
    try {
      expect(
        () => prepareWikiMerge(a, WikiHistory(other)),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.wikiLibraryMismatch,
          ),
        ),
      );
      other.database.userVersion = 200;
    } finally {
      other.close();
    }
    final bytes = await file.readAsBytes();
    await expectLater(
      WikiStore.open(file, writable: true),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.wikiSchemaUnsupported,
        ),
      ),
    );
    expect(await file.readAsBytes(), bytes);
  });
  test('cross-record transaction requires a consistent group choice', () async {
    a.write(a.head, {'x': rule('x', 'initial')});
    final b = await clone(a, 'group');
    a.write(a.head, {
      'x': null,
      'new': rule('new', 'moved'),
    }, reviewTogether: true);
    b.write(b.head, {'x': rule('x', 'edited')});
    final plan = prepareWikiMerge(a, b);
    expect(plan.conflicts.keys, unorderedEquals(['x', 'new']));
    expect(
      () => plan.finish(a, b, {
        'x': b.store.relations['x'],
        'new': a.store.relations['new'],
      }),
      throwsA(anything),
    );
    plan.finish(a, b, {'x': b.store.relations['x'], 'new': null});
    expect(a.store.relations.keys, ['x']);
  });
  test(
    'log merge matches snapshot oracle and consumes both histories',
    () async {
      a.write(a.head, {
        for (final id in ['x', 'y', 'd', 'same']) id: rule(id, 'old'),
      });
      final base = a.store.relations;
      final b = await clone(a, 'b');
      for (final e in {
        'x': rule('x', '20'),
        'y': null,
        'ours': rule('ours', 'one'),
        'same': rule('same', 'equal'),
      }.entries) {
        a.write(a.head, {e.key: e.value});
      }
      for (final e in {
        'x': rule('x', '30'),
        'y': rule('y', 'changed'),
        'd': null,
        'theirs': rule('theirs', 'two'),
        'same': rule('same', 'equal'),
      }.entries) {
        b.write(b.head, {e.key: e.value});
      }
      final c = await clone(b, 'c');
      final oracle = compareWikiSnapshots(
        base,
        a.store.relations,
        b.store.relations,
        a.head,
        b.head,
      );
      final plan = prepareWikiMerge(a, b);
      expect(plan.usedSnapshot, isFalse);
      expect(plan.conflicts.keys, ['x', 'y']);
      expect(plan.conflicts.keys, oracle.conflicts.keys);
      expect(plan.automatic.keys, oracle.automatic.keys);
      for (final e in plan.automatic.entries) {
        expect(e.value?.fields, oracle.automatic[e.key]?.fields);
      }
      plan.finish(a, b, {'x': rule('x', '25'), 'y': null});
      expect(
        a.store.relations.keys,
        unorderedEquals(['x', 'ours', 'same', 'theirs']),
      );
      final tip = a.head;
      final late = prepareWikiMerge(a, c);
      expect(late.conflicts, isEmpty);
      expect(late.finish(a, c, {}), tip);
      expect(a.store.relations['x']?.claim, '25');
      expect(a.store.relations['y'], isNull);
      final synced = await clone(a, 'synced');
      synced.write(synced.head, {
        'x': rule('x', '30'),
        'y': rule('y', 'changed'),
      });
      prepareWikiMerge(a, synced).finish(a, synced, {});
      expect(a.store.relations['x']?.claim, '30');
      expect(a.store.relations['y']?.claim, 'changed');
    },
  );
  test(
    'migrates a v1 copy and falls back only with an explicit snapshot',
    () async {
      a.write(a.head, {'a': rule('a', 'base')});
      final base = await clone(a, 'base');
      final b = await clone(a, 'b');
      b.write(b.head, {'a': rule('a', 'remote')});
      final legacy = File('${dir.path}/old');
      await b.store.snapshot(legacy);
      final store = await WikiStore.open(legacy, writable: true);
      store.database.execute(
        'PRAGMA foreign_keys=OFF; DROP TABLE wiki_head; DROP TABLE wiki_revisions; PRAGMA user_version=1;',
      );
      store.close();
      final before = legacy.readAsBytesSync();
      final copy = await legacy.copy('${dir.path}/migrated');
      final migrated = await WikiStore.open(copy, writable: true);
      addTearDown(migrated.close);
      final remote = WikiHistory(migrated);
      expect(() => prepareWikiMerge(a, remote), throwsA(anything));
      final plan = prepareWikiMerge(a, remote, gitBase: base.store);
      expect(plan.usedSnapshot, isTrue);
      plan.finish(a, remote, {});
      expect(a.store.relations['a']!.claim, 'remote');
      expect(legacy.readAsBytesSync(), before);
    },
  );
}
