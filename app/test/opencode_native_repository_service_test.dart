import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/git/repository_service.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late RepositoryService native;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    native = RepositoryService(fixture.store);
    await native.execute(RepositoryCommand.init);
  });
  tearDown(() => fixture.dispose());

  File file(String name) => File(p.join(fixture.store.root.path, name));

  Future<File> put(String name, String text) => file(name).writeAsString(text);

  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((value) => value.code, 'code', code);

  void configureIdentity(String name, String email) {
    final repo = Repository.open(fixture.store.root.path);
    final config = repo.config;
    try {
      config['user.name'] = name;
      config['user.email'] = email;
    } finally {
      config.free();
      repo.free();
    }
  }

  Future<RepositorySnapshot> initialCommit() => native.execute(
    RepositoryCommand.commit,
    name: 'Fixture',
    email: 'fixture@example.invalid',
    message: 'initial',
  );

  Future<RepositorySnapshot> base() => native.execute(
    RepositoryCommand.status,
    agent: true,
    includeDiffs: false,
  );

  Future<void> stage(String path) async {
    await native.execute(RepositoryCommand.stage, path: path);
  }

  test('a literal bracket filename never unstages a different path', () async {
    const bracket = 'a[bc].md';
    const sibling = 'ab.md';
    for (final path in [bracket, sibling]) {
      await put(path, 'original\n');
      await stage(path);
    }
    await initialCommit();
    for (final path in [bracket, sibling]) {
      await put(path, 'edit\n');
      await stage(path);
    }
    final state = await native.execute(
      RepositoryCommand.unstage,
      path: bracket,
    );
    expect(state.staged, [sibling]);
    expect(state.unstaged, [bracket]);
    expect(await file(sibling).readAsString(), 'edit\n');
  });

  test('Unstage is an exact Index entry operation', () async {
    final folder = await Directory(file('notes').path).create();
    await put('notes/kept.md', 'baseline\n');
    await stage('notes/kept.md');
    await initialCommit();
    await folder.delete(recursive: true);
    await stage('notes/kept.md');
    final before = await base();
    expect(before.staged, ['notes/kept.md']);
    await expectLater(
      native.execute(
        RepositoryCommand.unstage,
        agent: true,
        includeDiffs: false,
        path: 'notes',
      ),
      throwsA(failure(AppErrorCode.invalidPath)),
    );
    expect((await base()).stagedIdentity, before.stagedIdentity);
    final restored = await native.execute(
      RepositoryCommand.unstage,
      agent: true,
      includeDiffs: false,
      path: 'notes/kept.md',
    );
    expect(restored.staged, isEmpty);
    expect(restored.unstaged, ['notes/kept.md']);
  });

  test(
    'agent commit uses the authorized Index and configured signature',
    () async {
      const path = 'note.md';
      await put(path, 'original\n');
      await stage(path);
      await initialCommit();
      configureIdentity('Configured fixture', 'configured@example.invalid');

      await put(path, 'A\n');
      await stage(path);
      final expected = await base();
      await put(path, 'B\n');

      final after = await native.execute(
        RepositoryCommand.commit,
        agent: true,
        includeDiffs: false,
        expectedIndex: expected,
        message: 'staged only',
      );
      expect(after.headOid, isNot(expected.headOid));
      expect(after.staged, isEmpty);
      expect(after.unstaged, [path]);
      expect(await file(path).readAsString(), 'B\n');

      // Reopen with native libgit2; no Git CLI for this fixture or its oracle.
      final repo = Repository.open(fixture.store.root.path);
      final commit = repo.headCommit;
      final author = commit.author;
      final tree = commit.tree;
      final blobOid = tree[path].oid;
      final commitOid = commit.oid;
      final blob = Blob.lookup(repo: repo, oid: blobOid);
      try {
        expect(commitOid.sha, after.headOid);
        expect(blob.content, 'A\n');
        expect(author.name, 'Configured fixture');
        expect(author.email, 'configured@example.invalid');
      } finally {
        blob.free();
        blobOid.free();
        commitOid.free();
        tree.free();
        author.free();
        commit.free();
        repo.free();
      }
    },
  );

  test(
    'agent commit refuses a stale Index or missing/partial identity',
    () async {
      const first = 'first.md', second = 'second.md';
      await put(first, 'seed');
      await stage(first);
      await initialCommit();
      configureIdentity('Configured fixture', 'configured@example.invalid');

      await put(first, 'first staged');
      await stage(first);
      final expected = await base();
      await put(second, 'newly staged, not part of prior authority');
      await stage(second);
      await expectLater(
        native.execute(
          RepositoryCommand.commit,
          agent: true,
          includeDiffs: false,
          expectedIndex: expected,
          message: 'stale',
        ),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
      await expectLater(
        native.execute(
          RepositoryCommand.commit,
          agent: true,
          includeDiffs: false,
          name: 'incomplete override',
          message: 'partial identity',
        ),
        throwsA(failure(AppErrorCode.invalidInput)),
      );
      // Repository-local empties override any real host's default identity.
      configureIdentity('', '');
      await expectLater(
        native.execute(
          RepositoryCommand.commit,
          agent: true,
          includeDiffs: false,
          message: 'missing identity',
        ),
        throwsA(failure(AppErrorCode.invalidInput)),
      );
      expect((await base()).headOid, expected.headOid);
      expect((await base()).staged, [first, second]);
    },
  );

  test(
    'no-patch status and authorized per-path patches use both Git sides',
    () async {
      const visible = 'visible.txt', private = 'private.txt';
      for (final path in [visible, private]) {
        await put(path, 'base $path\n');
        await stage(path);
      }
      await initialCommit();
      for (final path in [visible, private]) {
        await put(path, 'staged $path\n');
        await stage(path);
        await put(path, 'worktree $path\n');
      }

      final plain = await base();
      expect(plain.staged, [private, visible]);
      expect(plain.unstaged, [private, visible]);
      expect(plain.stagedDiff, isEmpty);
      expect(plain.worktreeDiff, isEmpty);
      expect(plain.history, isEmpty);
      expect(plain.stagedChanges, isEmpty);
      expect(plain.worktreeChanges, isEmpty);
      expect(plain.stagedIdentity, isNotNull);
      final diff = await native.execute(
        RepositoryCommand.status,
        agent: true,
        diffPaths: {visible},
      );
      expect(diff.stagedIdentity, plain.stagedIdentity);
      expect(diff.stagedChanges.keys, [visible]);
      expect(diff.worktreeChanges.keys, [visible]);
      expect(diff.stagedDiff, contains('+staged $visible'));
      expect(diff.worktreeDiff, contains('+worktree $visible'));
      expect(diff.stagedDiff, isNot(contains(private)));
      expect(diff.worktreeDiff, isNot(contains(private)));
      expect(diff.history, isEmpty);

      final all = await native.execute(RepositoryCommand.status);
      expect(all.history, isNotEmpty);
      expect(all.stagedDiff, contains('+staged $private'));
      expect(all.worktreeDiff, contains('+worktree $private'));
    },
  );

  test('queued native writes recheck dispatch and preserve a denial', () async {
    const path = 'note.md';
    await put(path, 'not staged yet');
    final queued = Completer<void>(), resume = Completer<void>();
    final held = fixture.store.queue.run(() async {
      queued.complete();
      await resume.future;
    });
    await queued.future;
    final denied = StateError('authorization revoked after enqueueing');
    var checked = false;
    final writing = native.execute(
      RepositoryCommand.stage,
      path: path,
      agent: true,
      includeDiffs: false,
      beforeDispatch: () {
        checked = true;
        throw denied;
      },
    );
    final failure = expectLater(writing, throwsA(same(denied)));
    expect(checked, isFalse);
    resume.complete();
    await held;
    await failure;
    expect(checked, isTrue);
    expect((await base()).staged, isEmpty);
  });

  test('agent does not follow Git metadata outside the selected worktree', () async {
    final marker = fixture.store.root.path;
    final foreign = p.join(fixture.container.path, 'foreign-git');
    await Directory(p.join(marker, '.git')).rename(foreign);
    await file('.git').writeAsString('gitdir: ../foreign-git\n');
    // Existing repository clients may deliberately use a Git worktree pointer.
    expect((await native.execute(RepositoryCommand.status)).branch, 'main');
    await expectLater(base(), throwsA(failure(AppErrorCode.invalidPath)));
    expect(
      await File(p.join(foreign, 'HEAD')).readAsString(),
      contains('main'),
    );
  });

  test(
    'agent refuses an external common Git directory before opening it',
    () async {
      final marker = p.join(fixture.store.root.path, '.git', 'commondir');
      await Directory(p.join(fixture.container.path, 'foreign')).create();
      await File(marker).writeAsString('../../foreign\n');
      await expectLater(base(), throwsA(failure(AppErrorCode.invalidPath)));
    },
  );

  test(
    'metadata validation does not normalize away a symlink before dot-dot',
    () async {
      final root = fixture.store.root.path;
      await Directory(p.join(root, '.git')).rename(p.join(root, '.inside'));
      final outside = await Directory(
        p.join(fixture.container.path, 'elsewhere'),
      ).create();
      final child = await Directory(p.join(outside.path, 'child')).create();
      final external = await Directory(p.join(outside.path, '.inside'))
          .create();
      await Link(p.join(root, 'hop')).create(child.path);
      final input = p.join(root, 'hop', '..', '.inside');
      expect(await Directory(input).resolveSymbolicLinks(), external.path);
      await file('.git').writeAsString('gitdir: hop/../.inside\n');
      await expectLater(base(), throwsA(failure(AppErrorCode.invalidPath)));
    },
    skip: Platform.isWindows
        ? 'The synthetic link may require host privileges.'
        : false,
  );
}
