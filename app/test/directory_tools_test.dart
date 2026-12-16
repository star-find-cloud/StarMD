import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';

import 'support/legacy_journal.dart';

import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

Matcher failure(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  test(
    'workspace directory actions reserve Wiki metadata at every depth',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final metadata = await Directory(p.join(store.root.path, '.starmd'))
          .create();
      final snapshot = await File(p.join(metadata.path, 'wiki.sqlite'))
          .writeAsString('wiki');
      await store.createDirectory('notes');
      final nested = await Directory(
        p.join(store.root.path, 'notes', '.StArMd'),
      ).create();
      await File(p.join(nested.path, 'private.md')).writeAsString('private');

      final invalid = throwsA(failure(AppErrorCode.invalidPath));
      await expectLater(store.createDirectory('.StArMd/child'), invalid);
      await expectLater(store.resolveDirectory('notes/.StArMd'), invalid);
      await expectLater(store.moveDirectory('.starmd', 'exposed', []), invalid);
      await expectLater(store.moveDirectory('notes', '.STarMd', []), invalid);
      await expectLater(store.open('notes/.StArMd/private.md'), invalid);
      final manager = WorkspaceManager(store);
      await manager.load();
      await expectLater(manager.openDirectory(nested.path), invalid);
      expect(manager.activeId, 'local');
      expect((await store.scan()).directories, ['notes']);
      expect((await store.listDirectory('notes')).directories, isEmpty);
      expect(await store.list(), isEmpty);

      await store.validateRepositoryPath(DocumentStore.wikiSnapshotPath);
      final access = await store.resolve(
        DocumentStore.wikiSnapshotPath,
        markdownOnly: false,
      );
      expect(access.path, snapshot.path);
      expect(await access.readAsString(), 'wiki');
    },
  );

  test(
    'legacy metadata drafts do not block ordinary private backups',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final journal = DraftStore(
        File(p.join(fixture.container.path, 'drafts.json')),
      );
      final legacy = DocumentDraft(
        store.root.path,
        '.starmd/old.md',
        [],
        'legacy',
        1,
      );
      final ordinary = DocumentDraft(
        store.root.path,
        'notes.md',
        [],
        'ordinary',
        1,
      );
      await journal.put(legacy);
      await journal.put(ordinary);
      expect((await journal.listAll()).map((d) => d.path), [
        legacy.path,
        ordinary.path,
      ]);
      expect((await journal.list(store)).single.path, ordinary.path);
      expect(await legacy.inspect(), DraftAccess.unavailable);
    },
  );

  test(
    'case-only rename updates the draft journal without duplicating aliases',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('design');
      await store.import('design/notes.md', utf8.encode('base'));
      final journal = DraftStore(
        File(p.join(fixture.container.path, 'drafts.json')),
      );
      final backup = DraftBackup(journal);
      addTearDown(backup.dispose);
      final session = await store.open('design/notes.md');
      addTearDown(session.dispose);
      backup.bind(store, session);
      addTearDown(() => backup.unbind(session));
      session.edit('draft');
      await backup.flush();
      final previous = (await journal.listAll()).single;

      final alias = DocumentStore(
        await store.resolveDirectory('design'),
        store.queue,
      );
      await journal.put(
        DocumentDraft(
          alias.root.path,
          'notes.md',
          previous.baseline,
          previous.text,
          previous.revision,
        ),
      );
      expect((await journal.listAll()).single.path, previous.path);

      await store.moveDirectory('design', 'Design', [session]);
      await backup.flush();
      final renamed = (await DraftStore(journal.file).list(store)).single;
      expect(renamed.path, 'Design/notes.md');
      expect(renamed.key, previous.key);
      expect(renamed.text, previous.text);
      expect(renamed.baseline, previous.baseline);
      expect(renamed.editedAt, previous.editedAt);
    },
    skip: !Platform.isWindows,
  );
}
