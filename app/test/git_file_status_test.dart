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

  test('native commit uses the staged bytes and leaves newer edits', () async {
    const path = 'note.md';
    final file = File('${fixture.store.root.path}/$path');
    await file.writeAsString('Original\n');
    await service.execute(RepositoryCommand.stage, path: path);
    await commit('initial');

    await file.writeAsString('A\n');
    await service.execute(RepositoryCommand.stage, path: path);
    await file.writeAsString('B\n');

    final before = await service.execute(RepositoryCommand.status);
    expect(before.staged, [path]);
    expect(before.unstaged, [path]);
    final after = await commit('staged only');

    // Git CLI is only an independent oracle here, not the implementation.
    expect(await git(['show', 'HEAD:$path']), 'A\n');
    expect(await git(['show', ':$path']), 'A\n');
    expect(await file.readAsString(), 'B\n');
    expect(after.staged, isEmpty);
    expect(after.unstaged, [path]);
  });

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
      final deletion = state.stagedChanges['nested/a.md']!;
      expect(deletion.kind, FileChangeKind.deleted);
      expect(deletion.additions, 0);
      expect(deletion.deletions, 1);
      expect(deletion.lines.single.number, 1);
      expect(deletion.lines.single.kind, ChangeLineKind.deletion);
      expect(deletion.lines.single.text, 'A');
      expect(deletion.lines.single.highlights, isEmpty);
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
      expect(state.worktreeChanges['asset.bin']!.binary, isTrue);
      expect(state.worktreeChanges['asset.bin']!.lines, isEmpty);
      expect(state.worktreeChanges['asset.bin']!.additions, 0);
      expect(state.worktreeChanges['asset.bin']!.deletions, 0);
      expect(state.worktreeChanges['after.md']!.kind, FileChangeKind.added);
      expect(state.worktreeChanges['before.md']!.kind, FileChangeKind.deleted);
      await service.execute(RepositoryCommand.stage, path: 'before.md');
      await service.execute(RepositoryCommand.stage, path: 'after.md');
      state = await service.execute(RepositoryCommand.stage, path: 'asset.bin');
      expect(state.staged, contains('asset.bin'));
      expect(state.stagedChanges['asset.bin']!.binary, isTrue);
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
    'patch rows keep real positions and words across both Git sides',
    () async {
      await fixture.store.createDirectory('文档');
      const path = '文档/幽狼.md';
      final file = File('${fixture.store.root.path}/$path');
      final original = [
        '标题',
        '原生行号',
        '活动时间为清晨。',
        ...List.generate(10, (i) => '说明 ${i + 1}'),
        '外观以灰色为主。',
        'Behavior is active 🐺.',
      ];
      await file.writeAsString(original.join('\r\n'));
      await service.execute(RepositoryCommand.stage, path: path);
      await commit('original');

      final index = [...original]
        ..[2] = '活动时间为夜间。'
        ..insert(3, '只在特殊季节出现。')
        ..[14] = '外观以白色为主。';
      await file.writeAsString(index.join('\r\n'));
      await service.execute(RepositoryCommand.stage, path: path);
      final worktree = [...index]..[15] = 'Behavior is inactive 🦊.';
      await file.writeAsString(worktree.join('\r\n'));
      await File('${fixture.store.root.path}/empty.md').create();

      final snapshot = await service.execute(RepositoryCommand.status);
      expect(snapshot.staged, [path]);
      expect(snapshot.unstaged, unorderedEquals([path, 'empty.md']));
      final staged = snapshot.stagedChanges[path]!;
      expect((staged.additions, staged.deletions), (3, 2));
      expect(staged.lines.first, (
        kind: ChangeLineKind.context,
        number: 1,
        text: '标题',
        highlights: const <({int start, int end})>[],
      ));
      final stagedChanged = staged.lines.where(
        (row) => row.kind != ChangeLineKind.context,
      );
      List<String> words(RepositoryChangeLine row) => [
        for (final range in row.highlights)
          row.text.substring(range.start, range.end),
      ];
      expect(stagedChanged.map((row) => [row.number, row.kind, words(row)]), [
        [
          3,
          ChangeLineKind.deletion,
          ['清晨'],
        ],
        [
          3,
          ChangeLineKind.addition,
          ['夜间'],
        ],
        [4, ChangeLineKind.addition, <String>[]],
        [
          14,
          ChangeLineKind.deletion,
          ['灰'],
        ],
        [
          15,
          ChangeLineKind.addition,
          ['白'],
        ],
      ]);
      expect(
        staged.lines
            .where((row) => row.kind == ChangeLineKind.context)
            .map((row) => row.number),
        [1, 2, 5, 6, 7, 12, 13, 14, 16],
      );

      final unstaged = snapshot.worktreeChanges[path]!;
      expect((unstaged.additions, unstaged.deletions), (1, 1));
      expect(unstaged.lines.first.number, 13);
      expect(
        unstaged.lines
            .where((row) => row.kind != ChangeLineKind.context)
            .map((row) => [row.number, row.kind, words(row)]),
        [
          [
            16,
            ChangeLineKind.deletion,
            ['active', '🐺'],
          ],
          [
            16,
            ChangeLineKind.addition,
            ['inactive', '🦊'],
          ],
        ],
      );
      final empty = snapshot.worktreeChanges['empty.md']!;
      expect(empty.kind, FileChangeKind.added);
      expect(empty.lines, isEmpty);
      expect((empty.additions, empty.deletions), (0, 0));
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
