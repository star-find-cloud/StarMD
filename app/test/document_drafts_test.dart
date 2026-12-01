import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late DraftStore journal;
  late DocumentSession session;
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    journal = DraftStore(
      File(
        '${WorkspaceManager(fixture.store).managed.path}/document-drafts.json',
      ),
    );
    await fixture.store.import('a.md', [
      239,
      187,
      191,
      ...utf8.encode('A\r\nB  \rC'),
    ]);
    session = await fixture.store.open('a.md');
  });
  tearDown(() async {
    session.dispose();
    await fixture.dispose();
  });

  test(
    'a fresh journal restores exact baseline and dirty text outside worktree',
    () async {
      final original = session.baselineBytes;
      session.edit('changed\r\nB  \rC');
      await journal.put(DocumentDraft.capture(fixture.store, session));
      final draft = (await DraftStore(journal.file).list(fixture.store)).single;
      expect(draft.baseline, original);
      final disk = await fixture.store.open('a.md');
      expect(draft.matches(disk), isTrue);
      disk.dispose();
      final restored = draft.restore();
      expect(restored.hasBom, isTrue);
      expect(restored.dirty, isTrue);
      expect(restored.text, session.text);
      expect(await fixture.store.list(), ['a.md']);
      await fixture.store.save(restored);
      await journal.remove(draft);
      expect(await journal.list(fixture.store), isEmpty);
      expect(await File('${fixture.store.root.path}/a.md').readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode(session.text),
      ]);
      restored.dispose();
    },
  );

  test(
    'stale and missing files retain drafts without overwriting disk',
    () async {
      session.edit('draft');
      final draft = DocumentDraft.capture(fixture.store, session);
      await journal.put(draft);
      final file = File('${fixture.store.root.path}/a.md');
      await file.writeAsString('external');
      final disk = await fixture.store.open('a.md');
      expect(draft.matches(disk), isFalse);
      disk.dispose();
      final restored = draft.restore();
      await expectLater(
        fixture.store.save(restored),
        throwsA(failure(AppErrorCode.fileChangedExternally)),
      );
      expect(await file.readAsString(), 'external');
      await file.delete();
      expect(draft.matches(null), isFalse);
      await expectLater(
        fixture.store.save(restored),
        throwsA(failure(AppErrorCode.storageFailed)),
      );
      expect((await journal.list(fixture.store)).single.text, 'draft');
      expect(restored.dirty, isTrue);
      restored.dispose();
    },
  );

  test(
    'saving A while editing B keeps B and advances only its disk baseline',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final delayed = DocumentStore(
        fixture.store.root,
        fixture.store.queue,
        replace: (temp, target) async {
          started.complete();
          await release.future;
          await temp.rename(target.path);
        },
      );
      final backup = DraftBackup(journal)..bind(delayed, session);
      session.edit('A saved');
      final saving = delayed.save(session);
      await started.future;
      session.edit('B dirty');
      release.complete();
      await saving;
      await backup.flush();
      final restored = (await journal.list(fixture.store)).single.restore();
      expect(restored.text, 'B dirty');
      expect(restored.baselineBytes, [
        239,
        187,
        191,
        ...utf8.encode('A saved'),
      ]);
      expect(restored.dirty, isTrue);
      backup.dispose();
      restored.dispose();
    },
  );

  test(
    'failed backup replacement preserves previous journal and supports retry',
    () async {
      session.edit('first');
      await journal.put(DocumentDraft.capture(fixture.store, session));
      final previous = await journal.file.readAsBytes();
      var fail = true;
      final unreliable = DraftStore(
        journal.file,
        replace: (temp, target) async {
          if (fail) throw const FileSystemException('synthetic');
          await temp.rename(target.path);
        },
      );
      final backup = DraftBackup(unreliable)..bind(fixture.store, session);
      session.edit('second');
      await expectLater(
        backup.flush(),
        throwsA(failure(AppErrorCode.draftStorageFailed)),
      );
      expect(await journal.file.readAsBytes(), previous);
      expect(session.dirty, isTrue);
      fail = false;
      await backup.flush();
      expect((await journal.list(fixture.store)).single.text, 'second');
      await fixture.store.save(session);
      await backup.flush();
      expect(await journal.list(fixture.store), isEmpty);
      backup.dispose();
    },
  );

  test(
    'unknown or corrupt draft formats are not replaced or removed',
    () async {
      await journal.file.parent.create(recursive: true);
      for (final source in [
        '{"version":99}',
        '{"version":1,"documents":[{}]}',
        'broken',
      ]) {
        await journal.file.writeAsString(source);
        final draft = DocumentDraft.capture(fixture.store, session);
        await expectLater(
          journal.put(draft),
          throwsA(failure(AppErrorCode.draftIncompatible)),
        );
        await expectLater(
          journal.remove(draft),
          throwsA(failure(AppErrorCode.draftIncompatible)),
        );
        expect(await journal.file.readAsString(), source);
      }
    },
  );

  test(
    'cleanup failure after replacement reports saved with a distinct warning',
    () async {
      final store = DocumentStore(
        fixture.store.root,
        fixture.store.queue,
        cleanup: (_) async =>
            throw const FileSystemException('synthetic cleanup'),
      );
      session.edit('saved');
      final result = await store.save(session);
      expect(result.cleanupFailed, isTrue);
      expect(session.dirty, isFalse);
      expect((await fixture.store.open('a.md')).text, 'saved');
    },
  );

  test('discard of a reviewed snapshot does not remove newer input', () async {
    session.edit('reviewed');
    final reviewed = DocumentDraft.capture(fixture.store, session);
    await journal.put(reviewed);
    session.edit('later input');
    await journal.put(DocumentDraft.capture(fixture.store, session));
    await journal.discard(reviewed);
    expect((await journal.list(fixture.store)).single.text, 'later input');
  });

  test(
    'workspace roots cannot include the private recovery directory',
    () async {
      final manager = WorkspaceManager(fixture.store);
      await expectLater(
        manager.openDirectory(fixture.container.path),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
      await manager.managed.create(recursive: true);
      await manager.metadata.writeAsString(
        jsonEncode({
          'version': 2,
          'active': 'repo-ancestor',
          'repositories': [
            {
              'id': 'repo-ancestor',
              'label': 'ancestor',
              'externalPath': fixture.container.path,
            },
          ],
        }),
      );
      await expectLater(
        manager.load(),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
      expect(manager.activeId, 'local');
    },
  );

  test(
    'Windows read-only target rejects replacement and preserves draft',
    () async {
      final file = File('${fixture.store.root.path}/a.md');
      final original = await file.readAsBytes();
      session.edit('draft');
      expect((await Process.run('attrib', ['+R', file.path])).exitCode, 0);
      try {
        await expectLater(
          fixture.store.save(session),
          throwsA(failure(AppErrorCode.storageFailed)),
        );
        expect(await file.readAsBytes(), original);
        expect(session.dirty, isTrue);
      } finally {
        expect((await Process.run('attrib', ['-R', file.path])).exitCode, 0);
      }
      await fixture.store.save(session);
      expect(session.dirty, isFalse);
    },
    skip: !Platform.isWindows,
  );
}
