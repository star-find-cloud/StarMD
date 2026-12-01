import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/repository_service.dart';

void main() {
  late Directory root;
  late DocumentStore store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd_formal_');
    store = DocumentStore(root, WorkspaceQueue());
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  test(
    'replacement failure keeps original and draft; queue accepts retry',
    () async {
      await store.import('a.md', utf8.encode('original'));
      final session = await store.open('a.md');
      session.edit('draft');
      final failing = DocumentStore(
        root,
        store.queue,
        replace: (_, _) async {
          throw const FileSystemException('synthetic');
        },
      );
      await expectLater(
        failing.save(session),
        throwsA(failure(AppErrorCode.storageFailed)),
      );
      expect(await File('${root.path}/a.md').readAsString(), 'original');
      expect(session.dirty, true);
      await store.save(session);
      expect(session.dirty, false);
      expect((await root.list().toList()).whereType<Directory>(), isEmpty);
    },
  );
  test(
    'editing during save advances only the saved snapshot revision',
    () async {
      await store.import('a.md', utf8.encode('original'));
      final started = Completer<void>();
      final release = Completer<void>();
      final delayed = DocumentStore(
        root,
        store.queue,
        replace: (temporary, target) async {
          started.complete();
          await release.future;
          await temporary.rename(target.path);
        },
      );
      final session = await delayed.open('a.md');
      session.edit('revision 1');
      final save = delayed.save(session);
      await started.future;
      session.edit('revision 2');
      release.complete();
      await save;
      expect(await File('${root.path}/a.md').readAsString(), 'revision 1');
      expect(session.savedRevision, 1);
      expect(session.dirty, true);
      expect(session.text, 'revision 2');
      await store.save(session);
      expect(session.dirty, false);
    },
  );
  test(
    'BOM mixed newlines and trailing spaces survive open and local edit',
    () async {
      final original = [
        239,
        187,
        191,
        ...utf8.encode('# 标题\r\n\nword  \r\n📝'),
      ];
      await store.import('notes.md', original);
      final session = await store.open('notes.md');
      await store.save(session);
      expect(await File('${root.path}/notes.md').readAsBytes(), original);
      session.edit(session.text.replaceFirst('word', 'changed'));
      await store.save(session);
      expect(session.dirty, false);
      expect(await File('${root.path}/notes.md').readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode('# 标题\r\n\nchanged  \r\n📝'),
      ]);
    },
  );
  test('external changes and missing target preserve draft and disk', () async {
    await store.import('a.md', utf8.encode('original'));
    final session = await store.open('a.md');
    session.edit('draft');
    final file = File('${root.path}/a.md');
    await file.writeAsString('external');
    await expectLater(
      store.save(session),
      throwsA(failure(AppErrorCode.fileChangedExternally)),
    );
    expect(await file.readAsString(), 'external');
    expect(session.text, 'draft');
    expect(session.dirty, true);
    await file.delete();
    await expectLater(
      store.save(session),
      throwsA(failure(AppErrorCode.storageFailed)),
    );
    expect(session.dirty, true);
  });
  test('invalid paths and encoding do not overwrite imported bytes', () async {
    for (final name in ['../a.md', '/a.md', '.git/a.md', 'x\\a.md', 'a.txt']) {
      await expectLater(
        store.import(name, [1]),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
    }
    await store.import('bad.md', [255]);
    await expectLater(
      store.open('bad.md'),
      throwsA(failure(AppErrorCode.unsupportedEncoding)),
    );
    expect(await File('${root.path}/bad.md').readAsBytes(), [255]);
    expect(await store.import('bad.md', [1]), 'bad (1).md');
    expect(await File('${root.path}/bad.md').readAsBytes(), [255]);
  });
  test('native Git commits index A while worktree B remains dirty; PC Git verifies', () async {
    final service = RepositoryService(store);
    await service.execute(RepositoryCommand.init);
    await store.import('a.md', utf8.encode('A\n'));
    var state = await service.execute(RepositoryCommand.stage, path: 'a.md');
    expect(state.staged, ['a.md']);
    await service.execute(RepositoryCommand.unstage, path: 'a.md');
    state = await service.execute(RepositoryCommand.status);
    expect(state.staged, isEmpty);
    await service.execute(RepositoryCommand.stage, path: 'a.md');
    final session = await store.open('a.md');
    session.edit('B\n');
    await store.save(session);
    state = await service.execute(
      RepositoryCommand.commit,
      name: 'Synthetic',
      email: 'test@example.invalid',
      message: 'index A',
    );
    expect(state.staged, isEmpty);
    expect(state.unstaged, ['a.md']);
    expect(state.history.single, contains('index A'));
    Future<String> git(List<String> args) async {
      final result = await Process.run('git', ['-C', root.path, ...args]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return result.stdout as String;
    }

    expect(await git(['show', 'HEAD:a.md']), 'A\n');
    expect(await git(['status', '--porcelain=v1']), contains(' M a.md'));
    expect(await git(['diff', '--cached']), isEmpty);
    expect(await git(['diff']), contains('+B'));
    expect(
      (await git(['rev-list', '--parents', '-1', 'HEAD'])).trim().split(' '),
      hasLength(1),
    );
    await git(['fsck', '--full']);
    await service.execute(RepositoryCommand.stage, path: 'a.md');
    await service.execute(RepositoryCommand.unstage, path: 'a.md');
    expect(await git(['show', ':a.md']), 'A\n');
  });
}
