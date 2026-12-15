// Host baseline, not the Agent's per-turn rollback. From app/:
//   flutter test --no-pub --reporter expanded test/file_recovery_baseline_test.dart
// Use Directory.systemTemp with no ancestor .git marker (TMPDIR on POSIX,
// TEMP on Windows). The private catalog is a sibling of the worktree; a .git
// inside the isolated worktree is valid, one above the catalog is not.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/repository_service.dart';

import 'support/isolated_workspace.dart';

Matcher failsWith(AppErrorCode code) =>
    throwsA(isA<AppError>().having((error) => error.code, 'code', code));

void main() {
  late IsolatedWorkspace fixture;
  late DocumentStore store;
  late Directory managed;
  late DocumentBackups backups;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    store = fixture.store;
    managed = Directory(p.join(fixture.container.path, '.workspace-managed'));
    backups = DocumentBackups(managed, workspaceRoots: () => [store.root.path]);
  });

  Future<DocumentSession> open(String path) async {
    final session = await store.open(path);
    addTearDown(session.dispose);
    return session;
  }

  test('ordinary directory: manual rotation and exact recovery', () async {
    const path = 'note.md';
    final root = store.root.path;
    final recoveryBytes = utf8.encode('\uFEFF未保存\r\nline  \n');
    await store.import(path, utf8.encode('A'));
    final editor = await open(path);

    await backups.protect(root, path, recoveryBytes);
    await backups.retainEditing(root, path);
    for (final text in ['B', 'C', 'D']) {
      editor.edit(text);
      expect((await backups.save(store, editor)).cleanupFailed, isFalse);
      expect(await (await store.resolve(path)).readAsString(), text);
    }

    // Reopen the catalog. Previous disk versions rotate, whereas an unfinished
    // edit explicitly retained for recovery has its own lifetime.
    backups = DocumentBackups(managed, workspaceRoots: () => [root]);
    final versions = await backups.list();
    final previous = await Future.wait(
      versions
          .where((entry) => entry.kind == BackupKind.previous)
          .map((entry) async => utf8.decode(await backups.read(entry))),
    );
    expect(previous, unorderedEquals(['B', 'C']));
    final recovery = versions.singleWhere(
      (entry) => entry.kind == BackupKind.recovery,
    );
    expect(recovery.root, root);
    expect(recovery.path, path);
    final reviewed = await open(path);
    final restore = DocumentSession.fromBytes(
      path,
      await backups.read(recovery),
    );
    addTearDown(restore.dispose);
    expect(
      (await backups.save(
        store,
        restore,
        reviewedDisk: reviewed,
        preserveId: recovery.id,
      )).cleanupFailed,
      isFalse,
    );
    expect(await (await store.resolve(path)).readAsBytes(), recoveryBytes);
    expect(await backups.read(recovery), recoveryBytes);
    expect(await store.list(), [path]);
  });

  test('ordinary directory: equal bytes do not prove file identity', () async {
    const path = 'note.md';
    const baseline = 'same baseline';
    await store.import(path, utf8.encode(baseline));
    final opened = await open(path);
    final file = await store.resolve(path);
    // An external writer substitutes a different file with identical bytes.
    // Keep the first object at a second path so this is not inode reuse.
    final original = await file.rename(p.join(fixture.container.path, 'first'));
    await store.import(path, utf8.encode(baseline));
    expect(await FileSystemEntity.identical(original.path, file.path), isFalse);
    expect(await file.readAsBytes(), opened.baselineBytes);

    opened.edit('accepted because the prior bytes match');
    await store.save(opened);
    expect(await file.readAsString(), opened.text);
    expect(await original.readAsString(), baseline);

    // Current byte-mismatch protection still works. Neither outcome provides
    // an identity token a later Agent rollback can rely on.
    await file.writeAsString('new external contents');
    opened.edit('must not overwrite newer bytes');
    await expectLater(
      store.save(opened),
      failsWith(AppErrorCode.fileChangedExternally),
    );
    expect(await file.readAsString(), 'new external contents');
  });

  for (final occupied in [false, true]) {
    final label = occupied ? 'existing' : 'absent';
    test('isolated native repo: recover move with $label target', () async {
      const source = 'old/note.md';
      const target = 'new/note.md';
      const other = 'other.md';
      final root = store.root.path;
      final sourceBytes = utf8.encode('\uFEFF来源\r\nmixed\n');
      final targetBytes = utf8.encode('different target bytes\r\n');
      final git = RepositoryService(store);
      await git.execute(RepositoryCommand.init);
      await store.createDirectory('old');
      await store.createDirectory('new');
      await store.import(source, sourceBytes);
      if (occupied) await store.import(target, targetBytes);
      await store.import(other, utf8.encode('committed text'));
      for (final path in [source, if (occupied) target, other]) {
        await git.execute(RepositoryCommand.stage, path: path);
      }
      await git.execute(
        RepositoryCommand.commit,
        name: 'Synthetic',
        email: 'test@example.invalid',
        message: 'Initial fixture',
      );
      final otherFile = await store.resolve(other);
      await otherFile.writeAsString('index text');
      await git.execute(RepositoryCommand.stage, path: other);
      await otherFile.writeAsString('later worktree edit');
      final before = await git.execute(RepositoryCommand.status);
      expect(before.staged, [other]);
      expect(before.unstaged, [other]);

      final original = await open(source);
      final sourceFile = await store.resolve(source);
      final targetFile = await store.resolve(target);
      expect(await targetFile.exists(), occupied);
      await backups.protect(
        root,
        source,
        original.baselineBytes,
        previous: true,
      );
      if (occupied) {
        final priorTarget = await open(target);
        await backups.protect(
          root,
          target,
          priorTarget.baselineBytes,
          previous: true,
        );
        await expectLater(
          store.rename(original, target),
          failsWith(AppErrorCode.pathAlreadyExists),
        );
        expect(await sourceFile.readAsBytes(), sourceBytes);
        expect(await targetFile.readAsBytes(), targetBytes);
        // Separate, explicit removal to set up the move; rename cannot replace
        // an existing target. The two original paths have distinct backups.
        await store.delete(priorTarget);
      }
      final versions = await backups.list();
      expect(
        versions.map((entry) => entry.path),
        unorderedEquals([source, if (occupied) target]),
      );
      await store.rename(original, target);
      expect(original.path, target);
      expect(await sourceFile.exists(), isFalse);
      expect(await targetFile.readAsBytes(), sourceBytes);

      // Restoring a missing source does not also delete or replace its target.
      final sourceEntry = versions.singleWhere((entry) => entry.path == source);
      await store.restoreMissing(
        source,
        await backups.read(sourceEntry),
        stillCurrent: () => true,
      );
      expect(await sourceFile.readAsBytes(), sourceBytes);
      expect(await targetFile.readAsBytes(), sourceBytes);
      final moved = await open(target);
      if (occupied) {
        final targetEntry = versions.singleWhere(
          (entry) => entry.path == target,
        );
        final oldTarget = await backups.read(targetEntry);
        await expectLater(
          store.restoreMissing(target, oldTarget, stillCurrent: () => true),
          failsWith(AppErrorCode.fileChangedExternally),
        );
        final restore = DocumentSession.fromBytes(target, oldTarget);
        addTearDown(restore.dispose);
        await backups.save(
          store,
          restore,
          reviewedDisk: moved,
          preserveId: targetEntry.id,
        );
        expect(await targetFile.readAsBytes(), targetBytes);
      } else {
        // There is no backup entry for absence. Removing a known moved file
        // is a separate operation, not something the source backup can do.
        await store.delete(moved);
        expect(await targetFile.exists(), isFalse);
      }
      expect(await sourceFile.readAsBytes(), sourceBytes);
      expect(await otherFile.readAsString(), 'later worktree edit');
      final after = await git.execute(RepositoryCommand.status);
      expect(after.headOid, before.headOid);
      expect(after.branch, before.branch);
      expect(after.stagedIdentity, before.stagedIdentity);
      expect(after.stagedDiff, before.stagedDiff);
      expect(after.worktreeDiff, before.worktreeDiff);
    });
  }

  test('private backup rejects an enclosing Git marker', () async {
    await store.import('note.md', utf8.encode('keep original'));
    final marker = File(p.join(fixture.container.path, '.git'));
    await marker.writeAsString('gitdir: elsewhere\n');
    await expectLater(
      backups.protect(store.root.path, 'note.md', utf8.encode('pending')),
      failsWith(AppErrorCode.invalidPath),
    );
    expect(await managed.exists(), isFalse);
    expect(
      await (await store.resolve('note.md')).readAsString(),
      'keep original',
    );
  });
}
