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
  late RepositoryService service;

  File file(String path) =>
      File(p.joinAll([fixture.store.root.path, ...path.split('/')]));

  Future<void> write(String path, String text) async {
    await file(path).parent.create(recursive: true);
    await file(path).writeAsString(text);
  }

  Future<void> stage(String path) async {
    await service.execute(RepositoryCommand.stage, path: path);
  }

  Future<RepositorySnapshot> commit(String message) => service.execute(
    RepositoryCommand.commit,
    name: 'Synthetic',
    email: 'test@example.invalid',
    message: message,
  );

  RepositoryBranch choice(BranchCatalog from, String name) =>
      from.branches.singleWhere((b) => b.name == name && b.remote == null);

  Future<void> ordinarySwitch(String name) async {
    final from = await service.branchCatalog();
    await service.switchBranch(choice(from, name), from);
  }

  T inspect<T>(T Function(Repository) body) {
    final repo = Repository.open(fixture.store.root.path);
    try {
      return body(repo);
    } finally {
      repo.free();
    }
  }

  String blob(Repository repo, Oid oid) {
    final value = Blob.lookup(repo: repo, oid: oid);
    try {
      return value.content;
    } finally {
      value.free();
      oid.free();
    }
  }

  List<String> stashOids() => inspect((repo) {
    final stashes = Stash.list(repo);
    try {
      return [for (final stash in stashes) stash.oid.sha];
    } finally {
      for (final stash in stashes) {
        stash.oid.free();
      }
    }
  });

  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((error) => error.code, 'code', code);

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    service = RepositoryService(fixture.store);
    await service.execute(RepositoryCommand.init);
    // Make the fixture independent of developer/global newline settings.
    inspect((repo) {
      final config = repo.config;
      try {
        config['core.autocrlf'] = 'false';
      } finally {
        config.free();
      }
    });
    for (final path in ['staged.md', 'unstaged.md', 'previous.md']) {
      await write(path, 'base\n');
      await stage(path);
    }
    await commit('main baseline');
  });

  test(
    'native plan covers checkout and both sides of the dirty worktree',
    () async {
      await service.createAndSwitchBranch(
        'topic',
        await service.branchCatalog(),
      );
      await file('previous.md').rename(file('destination.md').path);
      await stage('previous.md');
      await stage('destination.md');
      final topic = await commit('destination rename');
      await ordinarySwitch('main');
      await write('staged.md', 'A staged\n');
      await stage('staged.md');
      await write('staged.md', 'B worktree\n');
      await write('unstaged.md', 'only working\n');
      await write('new/nested.txt', 'not tracked\n');

      final from = await service.branchCatalog(agent: true);
      final target = choice(from, 'topic');
      final plan = await service.planBranchSwitch(
        from: from,
        target: target,
        agent: true,
      );
      expect(plan.mode, RepositoryBranchPlanMode.switchLocal);
      expect(plan.targetOid, topic.headOid);
      expect(plan.affectedPaths, [
        'destination.md',
        'new/nested.txt',
        'previous.md',
        'staged.md',
        'unstaged.md',
      ]);
      expect(() => plan.affectedPaths.clear(), throwsUnsupportedError);
      expect(await file('previous.md').exists(), isTrue);
      expect(await file('destination.md').exists(), isFalse);
      expect(stashOids(), isEmpty);

      await service.switchBranch(target, from, agent: true, expectedPlan: plan);
      final after = await service.execute(RepositoryCommand.status);
      expect(after.branch, 'topic');
      expect(after.headOid, topic.headOid);
      expect(after.staged, ['staged.md']);
      expect(after.unstaged, ['new/nested.txt', 'staged.md', 'unstaged.md']);
      expect(await file('destination.md').readAsString(), 'base\n');
      expect(await file('previous.md').exists(), isFalse);
      expect(
        inspect((repo) {
          final index = repo.index;
          try {
            return blob(repo, index['staged.md'].oid);
          } finally {
            index.free();
          }
        }),
        'A staged\n',
      );
      expect(await file('staged.md').readAsString(), 'B worktree\n');
      expect(await file('new/nested.txt').readAsString(), 'not tracked\n');
      expect(stashOids(), isEmpty);
    },
  );

  test(
    'new paths queued after planning prevent creation before any stash',
    () async {
      final from = await service.branchCatalog(agent: true);
      final plan = await service.planBranchSwitch(
        from: from,
        newName: 'new',
        agent: true,
      );
      expect(plan.mode, RepositoryBranchPlanMode.createLocal);
      expect(plan.targetOid, from.headOid);
      expect(plan.affectedPaths, isEmpty);
      final entered = Completer<void>();
      final release = Completer<void>();
      final queuedEdit = fixture.store.queue.run(() async {
        entered.complete();
        await release.future;
        await write('new-while-waiting.md', 'must stay in place');
      });
      await entered.future;
      var dispatched = false;
      final switching = service.createAndSwitchBranch(
        'new',
        from,
        expectedPlan: plan,
        agent: true,
        beforeDispatch: () {
          dispatched = true;
          expect(file('new-while-waiting.md').existsSync(), isTrue);
        },
      );
      final failed = expectLater(
        switching,
        throwsA(failure(AppErrorCode.branchSelectionChanged)),
      );
      expect(dispatched, isFalse);
      release.complete();
      await queuedEdit;
      await failed;
      expect(dispatched, isTrue);
      final after = await service.branchCatalog(agent: true);
      expect(after.branch, 'main');
      expect(after.headOid, from.headOid);
      expect(after.branches.map((b) => b.name), isNot(contains('new')));
      expect(
        await file('new-while-waiting.md').readAsString(),
        'must stay in place',
      );
      expect(stashOids(), isEmpty);
    },
  );

  test(
    'a moved destination is stale even when its affected paths are identical',
    () async {
      await service.createAndSwitchBranch(
        'topic',
        await service.branchCatalog(),
      );
      await write('destination.md', 'version one');
      await stage('destination.md');
      final first = await commit('version one');
      await service.createAndSwitchBranch(
        'next',
        await service.branchCatalog(),
      );
      await write('destination.md', 'version two');
      await stage('destination.md');
      final second = await commit('version two');
      await ordinarySwitch('main');
      final from = await service.branchCatalog(agent: true);
      final target = choice(from, 'topic');
      final plan = await service.planBranchSwitch(
        from: from,
        target: target,
        agent: true,
      );
      expect(plan.targetOid, first.headOid);
      expect(plan.affectedPaths, ['destination.md']);

      inspect((repo) {
        final oid = Oid.fromSHAParse(second.headOid!);
        try {
          Reference.setTarget(
            repo: repo,
            name: 'refs/heads/topic',
            target: oid,
          );
        } finally {
          oid.free();
        }
      });
      final sameChoice = choice(
        await service.branchCatalog(agent: true),
        'topic',
      );
      expect(sameChoice, target);
      final moved = await service.planBranchSwitch(
        from: from,
        target: target,
        agent: true,
      );
      expect(moved.targetOid, second.headOid);
      expect(moved.affectedPaths, plan.affectedPaths);
      await expectLater(
        service.switchBranch(target, from, agent: true, expectedPlan: plan),
        throwsA(failure(AppErrorCode.branchSelectionChanged)),
      );
      expect((await service.branchCatalog(agent: true)).branch, 'main');
      expect(await file('destination.md').exists(), isFalse);
      expect(stashOids(), isEmpty);
    },
  );

  test(
    'stash conflict preserves the same native recovery OID and actual checkout',
    () async {
      await service.createAndSwitchBranch(
        'topic',
        await service.branchCatalog(),
      );
      await write('collision.txt', 'destination contents');
      await stage('collision.txt');
      final topic = await commit('destination tracked');
      await ordinarySwitch('main');
      await write('collision.txt', 'untracked contents');
      final from = await service.branchCatalog(agent: true);
      final target = choice(from, 'topic');
      final plan = await service.planBranchSwitch(
        from: from,
        target: target,
        agent: true,
      );
      expect(plan.affectedPaths, ['collision.txt']);

      late final String recovery;
      try {
        await service.switchBranch(
          target,
          from,
          agent: true,
          expectedPlan: plan,
        );
        fail('Expected a retained native recovery stash');
      } on BranchStashRecovery catch (error) {
        recovery = error.oid;
      }
      final after = await service.branchCatalog(agent: true);
      expect(after.branch, 'topic');
      expect(after.headOid, topic.headOid);
      expect(stashOids(), [recovery]);
      expect(
        await file('collision.txt').readAsString(),
        'destination contents',
      );
      expect(
        inspect((repo) {
          final oid = Oid.fromSHAParse(recovery);
          final stash = Commit.lookup(repo: repo, oid: oid);
          final parents = stash.parents;
          try {
            final untracked = Commit.lookup(repo: repo, oid: parents[2]);
            final tree = untracked.tree;
            try {
              return blob(repo, tree['collision.txt'].oid);
            } finally {
              tree.free();
              untracked.free();
            }
          } finally {
            for (final parent in parents) {
              parent.free();
            }
            stash.free();
            oid.free();
          }
        }),
        'untracked contents',
      );
    },
  );

  test('dispatch refusal crosses no native boundary, current target is a native no-op', () async {
    await write('staged.md', 'dirty but untouched');
    final from = await service.branchCatalog(agent: true);
    final target = choice(from, 'main');
    final plan = await service.planBranchSwitch(
      from: from,
      target: target,
      agent: true,
    );
    expect(plan.mode, RepositoryBranchPlanMode.unchanged);
    expect(plan.affectedPaths, isEmpty);
    final refusal = StateError('authorization expired');
    await expectLater(
      service.switchBranch(
        target,
        from,
        agent: true,
        expectedPlan: plan,
        beforeDispatch: () => throw refusal,
      ),
      throwsA(same(refusal)),
    );
    await service.switchBranch(target, from, agent: true, expectedPlan: plan);
    expect(await file('staged.md').readAsString(), 'dirty but untouched');
    expect(stashOids(), isEmpty);
  });

  test(
    'remote tracking checkout uses the exact cached ref without network',
    () async {
      await service.createAndSwitchBranch(
        'fixture',
        await service.branchCatalog(),
      );
      await write('tracked.md', 'from cached remote ref');
      await stage('tracked.md');
      final destination = await commit('tracking destination');
      await ordinarySwitch('main');
      inspect((repo) {
        Remote.create(
          repo: repo,
          name: 'origin',
          url: 'https://unused.invalid/fixture.git',
        ).free();
        final oid = Oid.fromSHAParse(destination.headOid!);
        try {
          Reference.create(
            repo: repo,
            name: 'refs/remotes/origin/topic',
            target: oid,
          ).free();
        } finally {
          oid.free();
        }
      });
      final from = await service.branchCatalog(agent: true);
      final target = from.branches.singleWhere(
        (b) => b.remoteBranch == 'origin/topic',
      );
      expect(target.createLocal, isTrue);
      final plan = await service.planBranchSwitch(
        from: from,
        target: target,
        agent: true,
      );
      expect(plan.mode, RepositoryBranchPlanMode.trackRemote);
      expect(plan.targetBranch, 'topic');
      expect(plan.targetOid, destination.headOid);
      expect(plan.affectedPaths, ['tracked.md']);
      await service.switchBranch(target, from, expectedPlan: plan, agent: true);

      expect(await file('tracked.md').readAsString(), 'from cached remote ref');
      final after = await service.branchCatalog(agent: true);
      expect(after.branch, 'topic');
      expect(after.headOid, destination.headOid);
      expect(choice(after, 'topic').upstream, 'refs/remotes/origin/topic');
      expect(stashOids(), isEmpty);
    },
  );

  test('agent branch catalog rejects outside linked Git metadata', () async {
    final outside = await IsolatedWorkspace.create();
    addTearDown(outside.dispose);
    final marker = File(p.join(outside.store.root.path, '.git'));
    await marker.writeAsString(
      'gitdir: ${p.join(fixture.store.root.path, '.git')}\n',
    );
    await expectLater(
      RepositoryService(outside.store).branchCatalog(agent: true),
      throwsA(failure(AppErrorCode.invalidPath)),
    );
    expect((await service.branchCatalog(agent: true)).branch, 'main');
  });
}
