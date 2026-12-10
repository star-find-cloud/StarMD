import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late DocumentStore parent;
  late DocumentStore child;
  late DraftStore journal;
  late File file;
  late int replacements;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    parent = fixture.store;
    child = DocumentStore(
      await Directory(p.join(parent.root.path, 'nested')).create(),
      WorkspaceQueue(),
    );
    file = await File(p.join(child.root.path, 'a.md')).writeAsString('base');
    replacements = 0;
    journal = DraftStore(
      File(p.join(fixture.container.path, 'drafts.json')),
      replace: (temp, target) async {
        replacements++;
        await temp.rename(target.path);
      },
    );
  });

  DocumentDraft draft(DocumentStore store, String path, String text) =>
      DocumentDraft(store.root.path, path, utf8.encode('base'), text, 1);

  test(
    'overlapping roots share one draft but same names stay separate',
    () async {
      await journal.put(draft(parent, 'a.md', 'top'));
      await journal.put(draft(parent, 'nested/a.md', 'inner'));
      final recovered = (await DraftStore(journal.file).list(child)).single;
      expect(recovered.path, 'a.md');
      expect(recovered.text, 'inner');
      expect(recovered.identifies(parent, 'nested/a.md'), isTrue);
      expect(recovered.identifies(parent, 'a.md'), isFalse);
      if (Platform.isWindows) {
        expect(recovered.identifies(parent, 'Nested/A.MD'), isTrue);
      }
      await journal.put(draft(child, 'a.md', 'newer'));
      await journal.discard(recovered);
      await file.delete();
      final records = await journal.list(parent);
      expect(
        {for (final d in records) d.path: d.text},
        {'a.md': 'top', 'nested/a.md': 'newer'},
      );
      await journal.discard(
        records.singleWhere((d) => d.path == 'nested/a.md'),
      );
      expect(await journal.list(child), isEmpty);
      expect((await journal.list(parent)).single.text, 'top');
    },
  );

  test(
    'legacy file links project to local roots while URIs stay scoped',
    () async {
      final owner = DocumentStore(
        await Directory(p.join(fixture.container.path, 'owner')).create(),
        WorkspaceQueue(),
      );
      final link = LinkedDocument.fromMap({'name': 'a.md', 'path': file.path});
      final uri = LinkedDocument.fromMap({
        'name': 'a.md',
        'uri': 'content://docs/a',
      });
      await journal.put(draft(owner, link.key, 'legacy'));
      await journal.put(draft(owner, uri.key, 'provider'));
      expect((await journal.list(owner)).map((d) => d.path), [
        link.key,
        uri.key,
      ]);
      expect((await journal.list(parent)).single.path, 'nested/a.md');
      final local = (await journal.list(child)).single;
      expect(local.path, 'a.md');
      expect(local.text, 'legacy');
      expect(local.identifies(owner, link.key), isTrue);
      await journal.discard(local);
      expect((await journal.list(owner)).single.text, 'provider');
    },
  );

  test(
    'duplicate aliases and unsafe legacy paths leave the journal intact',
    () async {
      final incompatible = throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.draftIncompatible,
        ),
      );
      final original = draft(parent, 'nested/a.md', 'original');
      for (final other in [
        draft(child, 'a.md', 'second'),
        draft(child, '../a.md', 'unsafe'),
        draft(parent, '.starmd-links/!!!', 'broken'),
      ]) {
        final data = jsonEncode({
          'version': 1,
          'documents': [original, other],
        });
        await journal.file.writeAsString(data);
        await expectLater(journal.list(parent), incompatible);
        await expectLater(journal.put(original), incompatible);
        await expectLater(journal.discard(original), incompatible);
        expect(await journal.file.readAsString(), data);
      }
      expect(replacements, 0);
    },
  );

  test(
    'a missing file can recover a draft undone back to its baseline',
    () async {
      await journal.put(draft(parent, 'nested/a.md', 'base'));
      await file.delete();
      final restored = (await journal.list(child)).single.restore();
      addTearDown(restored.dispose);
      expect(restored.text, 'base');
      expect(restored.dirty, isTrue);
    },
  );

  test(
    'read-only flush cannot remove pending drafts or rewrite backups',
    () async {
      final clean = await child.open('a.md');
      addTearDown(clean.dispose);
      final backup = DraftBackup(journal)..bind(child, clean);
      addTearDown(backup.dispose);
      await backup.flush();
      expect(await journal.file.exists(), isFalse);
      final pending = draft(parent, 'nested/a.md', 'mine');
      await journal.put(pending);
      await backup.flush();
      expect((await journal.list(child)).single.text, 'mine');
      backup.unbind(clean);
      final restored = (await journal.list(child)).single.restore();
      addTearDown(restored.dispose);
      backup.bind(child, restored, alreadyBackedUp: true);
      expect(backup.pending, isFalse);
      await backup.flush();
      expect(replacements, 1);
      restored.edit('again');
      await backup.flush();
      await backup.flush();
      expect(replacements, 2);
      await child.save(restored);
      await backup.flush();
      expect(replacements, 3);
      expect(await journal.list(parent), isEmpty);
    },
  );

  test(
    'saving a restored draft immediately clears the original record',
    () async {
      await journal.put(draft(parent, 'nested/a.md', 'restored'));
      final restored = (await journal.list(child)).single.restore();
      addTearDown(restored.dispose);
      final backup = DraftBackup(journal)
        ..bind(child, restored, alreadyBackedUp: true);
      addTearDown(backup.dispose);
      expect(backup.pending, isFalse);
      await child.save(restored);
      await backup.flush();
      expect(await journal.list(parent), isEmpty);
      expect(await file.readAsString(), 'restored');
      expect(replacements, 2);
    },
  );
}
