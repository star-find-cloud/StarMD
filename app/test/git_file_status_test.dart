import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/git/repository_service.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late RepositoryService service;
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    service = RepositoryService(fixture.store);
    await service.execute(RepositoryCommand.init);
  });
  tearDown(() => fixture.dispose());
  Future<String> git(List<String> args) async {
    final result = await Process.run('git', [
      '-C',
      fixture.store.root.path,
      ...args,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return result.stdout as String;
  }

  Future<RepositorySnapshot> commit(String message) => service.execute(
    RepositoryCommand.commit,
    name: 'Synthetic',
    email: 'test@example.invalid',
    message: message,
  );
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);

  test(
    'deleted nested directories stage and unstage without recreating files',
    () async {
      await fixture.store.createDirectory('nested');
      await fixture.store.import('nested/a.md', [65]);
      await service.execute(RepositoryCommand.stage, path: 'nested/a.md');
      await commit('initial');
      final root = Directory('${fixture.store.root.path}/nested');
      await File('${root.path}/a.md').delete();
      await root.delete();
      var state = await service.execute(RepositoryCommand.status);
      expect(state.unstaged, ['nested/a.md']);
      state = await service.execute(
        RepositoryCommand.stage,
        path: 'nested/a.md',
      );
      expect(state.staged, ['nested/a.md']);
      expect(state.stagedDiff, contains('deleted file'));
      state = await service.execute(
        RepositoryCommand.unstage,
        path: 'nested/a.md',
      );
      expect(state.staged, isEmpty);
      expect(state.unstaged, ['nested/a.md']);
      expect(await root.exists(), isFalse);
      expect(await git(['show', ':nested/a.md']), 'A');
      await service.execute(RepositoryCommand.stage, path: 'nested/a.md');
      await commit('delete');
      expect(await git(['ls-tree', '-r', '--name-only', 'HEAD']), isEmpty);
      await git(['fsck', '--full']);
    },
  );

  test(
    'rename and binary/non-Markdown changes retain index/worktree separation',
    () async {
      final root = fixture.store.root.path;
      await File('$root/asset.bin').writeAsBytes([0, 1, 2, 255]);
      await fixture.store.import('before.md', [65]);
      await service.execute(RepositoryCommand.stage, path: 'asset.bin');
      await service.execute(RepositoryCommand.stage, path: 'before.md');
      await commit('initial');
      await File('$root/before.md').rename('$root/after.md');
      await File('$root/asset.bin').writeAsBytes([0, 2, 3, 255]);
      var state = await service.execute(RepositoryCommand.status);
      expect(
        state.unstaged,
        containsAll(['before.md', 'after.md', 'asset.bin']),
      );
      await service.execute(RepositoryCommand.stage, path: 'before.md');
      await service.execute(RepositoryCommand.stage, path: 'after.md');
      state = await service.execute(RepositoryCommand.stage, path: 'asset.bin');
      expect(state.staged, contains('asset.bin'));
      await commit('rename and binary');
      expect(await git(['show', 'HEAD:after.md']), 'A');
      expect(
        await git(['ls-tree', '-r', '--name-only', 'HEAD']),
        isNot(contains('before.md')),
      );
      expect(await git(['status', '--porcelain=v1']), isEmpty);
      await git(['fsck', '--full']);
    },
  );

  test(
    'external index changes refresh and unfinished operations reject writes',
    () async {
      await fixture.store.import('a.md', [65]);
      await git(['add', 'a.md']);
      expect((await service.execute(RepositoryCommand.status)).staged, [
        'a.md',
      ]);
      await commit('external index');
      await expectLater(
        commit('duplicate'),
        throwsA(failure(AppErrorCode.nothingStaged)),
      );
      await File('${fixture.store.root.path}/.git/MERGE_HEAD')
          .writeAsString(await git(['rev-parse', 'HEAD']));
      await expectLater(
        service.execute(RepositoryCommand.stage, path: 'a.md'),
        throwsA(failure(AppErrorCode.repositoryBusy)),
      );
      await expectLater(
        service.execute(RepositoryCommand.init),
        throwsA(failure(AppErrorCode.repositoryBusy)),
      );
      expect(
        (await service.execute(RepositoryCommand.status)).history,
        hasLength(1),
      );
      expect(await git(['rev-list', '--count', 'HEAD']), '1\n');
    },
  );
}
