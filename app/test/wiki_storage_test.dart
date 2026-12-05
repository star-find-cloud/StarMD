import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/wiki/wiki_store.dart';

void wikiStorageTest() {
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
