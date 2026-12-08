import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_check.dart';

void wikiStorageTest() {
  test('v2 snapshots retain the exact history head when migrated', () async {
    final dir = await Directory.systemTemp.createTemp('wiki-v2');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/wiki.sqlite');
    final store = await WikiStore.open(file, create: true);
    final row = WikiRelation('r', 'Rule', 'r.md', '0' * 64, 'legacy');
    final history = WikiHistory(store);
    final head = history.write(history.head, {'r': row}),
        library = store.libraryId;
    store.database.execute('DROP TABLE wiki_checks');
    store.database.userVersion = 2;
    store.close();
    final old = await WikiStore.open(file);
    expect(
      WikiClaimGroup.from(old.relations.values).single.status,
      WikiFinding.unchecked,
    );
    old.close();
    final migrated = await WikiStore.open(file, writable: true);
    addTearDown(migrated.close);
    expect(migrated.libraryId, library);
    expect(WikiHistory(migrated).revision(head).identity(library), head);
    expect(WikiHistory(migrated).head, head);
    expect(migrated.relations['r']!.fields, row.fields);
  });
  test(
    'standalone snapshot includes a committed row still in live WAL',
    () async {
      final root = await Directory.systemTemp.createTemp('starmd-wiki');
      addTearDown(() => root.delete(recursive: true));
      final repo = await Directory(p.join(root.path, 'repo')).create();
      final runtime = wikiRuntimeFile(
        Directory(p.join(root.path, 'private')),
        repo,
      );
      final live = await WikiStore.open(runtime, create: true);
      addTearDown(live.close);
      live.database.execute('PRAGMA wal_autocheckpoint=0');
      final row = WikiRelation('relation', '规则', 'a.md', '0' * 64, '三回合');
      live.database.execute(
        'INSERT INTO wiki_relations VALUES (?,?,?,?,?,?,?)',
        row.fields,
      );
      expect(File('${runtime.path}-wal').lengthSync(), greaterThan(32));
      final snapshot = File(p.join(repo.path, wikiSnapshotPath));
      snapshot.parent.createSync(recursive: true);
      await live.snapshot(snapshot);
      final copy = await WikiStore.open(snapshot);
      try {
        expect(copy.libraryId, live.libraryId);
        expect(copy.relations.values.single.fields, row.fields);
      } finally {
        copy.close();
      }
      expect(snapshot.parent.listSync().map((v) => p.basename(v.path)), [
        'wiki.sqlite',
      ]);
      await expectLater(
        live.snapshot(snapshot),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  wikiStorageTest();
}
