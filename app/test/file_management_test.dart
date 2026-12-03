import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  setUp(() async => fixture = await IsolatedWorkspace.create());
  tearDown(() => fixture.dispose());
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);

  test(
    'document extensions and folder renames preserve the chosen targets',
    () async {
      final store = fixture.store;
      await store.createDirectory('old.v1');
      for (final (typed, expected) in [
        ('文档', '文档.md'),
        ('a.MD', 'a.MD'),
        ('a.notes.txt', 'a.notes.txt'),
      ]) {
        expect(await store.createDocument('old.v1/$typed'), 'old.v1/$expected');
        expect(
          await File(p.join(store.root.path, 'old.v1', expected)).exists(),
          isTrue,
        );
      }
      final session = await store.open('old.v1/a.MD');
      addTearDown(session.dispose);
      await store.createDirectory('taken');
      await expectLater(
        store.renameDirectory('old.v1', 'taken', [session]),
        throwsA(failure(AppErrorCode.pathAlreadyExists)),
      );
      await store.renameDirectory('old.v1', 'new', [session]);
      expect(session.path, 'new/a.MD');
      session.edit('after rename');
      await store.save(session);
      expect(
        await File(p.join(store.root.path, 'new', 'a.MD')).readAsString(),
        'after rename',
      );
      final manager = WorkspaceManager(store);
      await manager.load();
      await manager.renameLabel('local', 'My notes');
      final reopened = WorkspaceManager(store);
      await reopened.load();
      expect(reopened.entries.single.label, 'My notes');
      expect(reopened.store('local').root.path, store.root.path);
    },
  );

  test(
    'empty nested directories and duplicate imports keep their target',
    () async {
      final store = fixture.store;
      await store.createDirectory('notes');
      await store.createDirectory('notes/empty');
      const bytes = [239, 187, 191, 65, 13, 10, 66, 13];
      await store.import('notes/a.md', bytes);
      expect(await store.import('notes/a.md', [67]), 'notes/a (1).md');
      expect((await store.scan()).directories, ['notes', 'notes/empty']);
      expect(await store.list(), ['notes/a (1).md', 'notes/a.md']);
      expect(
        await File(p.join(store.root.path, 'notes/a.md')).readAsBytes(),
        bytes,
      );
    },
  );

  test(
    'rename preserves session, bytes and subsequent save destination',
    () async {
      final store = fixture.store;
      await store.import('a.md', [239, 187, 191, ...utf8.encode('A\r\nB  ')]);
      final session = await store.open('a.md');
      addTearDown(session.dispose);
      await store.createDirectory('folder');
      await store.rename(session, 'folder/b.md');
      expect(session.path, 'folder/b.md');
      expect(session.dirty, isFalse);
      expect(await File(p.join(store.root.path, 'a.md')).exists(), isFalse);
      session.edit('C\r\nB  ');
      await store.save(session);
      expect(await File(p.join(store.root.path, session.path)).readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode('C\r\nB  '),
      ]);
      await store.delete(session);
      expect(await store.list(), isEmpty);
    },
  );

  test(
    'rename collision, dirty buffers and external changes do not overwrite',
    () async {
      final store = fixture.store;
      await store.import('a.md', [65]);
      await store.import('b.md', [66]);
      final session = await store.open('a.md');
      addTearDown(session.dispose);
      await expectLater(
        store.rename(session, 'b.md'),
        throwsA(failure(AppErrorCode.pathAlreadyExists)),
      );
      session.edit('draft');
      await expectLater(
        store.delete(session),
        throwsA(failure(AppErrorCode.unsavedDocuments)),
      );
      await store.save(session);
      await File(p.join(store.root.path, 'a.md')).writeAsString('external');
      await expectLater(
        store.rename(session, 'c.md'),
        throwsA(failure(AppErrorCode.fileChangedExternally)),
      );
      await expectLater(
        store.delete(session),
        throwsA(failure(AppErrorCode.fileChangedExternally)),
      );
      expect((await store.open('a.md')).text, 'external');
      expect((await store.open('b.md')).text, 'B');
    },
  );

  test('invalid directory and Windows alias paths are rejected', () async {
    for (final path in [
      '../escape',
      '.git',
      '.starmd-save-private',
      'NUL',
      'folder.',
      'C:evil',
      'x/y',
    ]) {
      await expectLater(
        fixture.store.createDirectory(path),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
    }
    for (final path in ['nul.md', 'file.md:stream', 'a?.md']) {
      await expectLater(
        fixture.store.import(path, [65]),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
    }
    expect(await fixture.store.list(), isEmpty);
  });

  test(
    'external workspace registration restores without copying or duplication',
    () async {
      final external = await IsolatedWorkspace.create();
      addTearDown(external.dispose);
      await external.store.import('external.md', [65]);
      final manager = WorkspaceManager(fixture.store);
      final opened = await manager.openDirectory(external.store.root.path);
      expect(opened.root.path, external.store.root.path);
      await manager.openDirectory(external.store.root.path);
      expect(manager.entries.length, 2);
      expect(await fixture.store.list(), isEmpty);
      final restored = WorkspaceManager(fixture.store);
      expect((await restored.load()).root.path, external.store.root.path);
      await restored.load();
      expect(restored.entries.length, 2);
      await restored.select('local');
      expect(await external.store.list(), ['external.md']);
    },
  );

  test('selecting a registered clone directory reuses its project and rejects bare metadata', () async {
    final manager = WorkspaceManager(fixture.store);
    await manager.managed.create();
    final root = Directory(p.join(manager.managed.path, 'repo-clone'));
    await root.create();
    await manager.metadata.writeAsString(
      jsonEncode({
        'version': 2,
        'active': 'local',
        'repositories': [
          {'id': 'repo-clone', 'label': 'Existing'},
        ],
      }),
    );
    await manager.load();
    await manager.openDirectory(root.path);
    expect(manager.activeId, 'repo-clone');
    expect(manager.entries.length, 2);
    final bare = Directory(p.join(fixture.container.path, 'bare.git'));
    expect(
      (await Process.run('git', ['init', '--bare', bare.path])).exitCode,
      0,
    );
    await expectLater(
      WorkspaceManager.gitRootForDirectory(bare.path),
      throwsA(failure(AppErrorCode.gitWorkingTreeRequired)),
    );
  });

  test(
    'version one metadata migrates on write; future versions stay untouched',
    () async {
      final manager = WorkspaceManager(fixture.store);
      await manager.managed.create();
      await manager.metadata.writeAsString(
        '{"version":1,"active":"local","repositories":[]}',
      );
      await manager.load();
      await manager.select('local');
      expect(jsonDecode(await manager.metadata.readAsString())['version'], 2);
      const future = '{"version":99,"active":"future"}';
      await manager.metadata.writeAsString(future);
      await expectLater(
        manager.load(),
        throwsA(failure(AppErrorCode.invalidInput)),
      );
      await expectLater(
        manager.select('local'),
        throwsA(failure(AppErrorCode.invalidInput)),
      );
      expect(await manager.metadata.readAsString(), future);
    },
  );

  test(
    'missing recent directory preserves metadata and allows local recovery',
    () async {
      final external = await IsolatedWorkspace.create();
      addTearDown(external.dispose);
      final manager = WorkspaceManager(fixture.store);
      await manager.openDirectory(external.store.root.path);
      final manifest = await manager.metadata.readAsBytes();
      await external.store.root.delete();
      final restored = WorkspaceManager(fixture.store);
      await expectLater(
        restored.load(),
        throwsA(failure(AppErrorCode.invalidPath)),
      );
      expect(restored.activeId, 'local');
      expect(await manager.metadata.readAsBytes(), manifest);
      expect(
        (await restored.select('local')).root.path,
        fixture.store.root.path,
      );
    },
  );

  test(
    'directory links and ancestor junctions cannot escape the workspace',
    () async {
      final external = await IsolatedWorkspace.create();
      addTearDown(external.dispose);
      await external.store.import('outside.md', [65]);
      final link = Link(p.join(fixture.store.root.path, 'linked'));
      if (Platform.isWindows) {
        final result = await Process.run(
          'pwsh',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            'New-Item -ItemType Junction -Path \$env:STARMDS_LINK -Target \$env:STARMDS_TARGET | Out-Null',
          ],
          environment: {
            'STARMDS_LINK': link.path,
            'STARMDS_TARGET': external.container.path,
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
      } else {
        await link.create(external.container.path);
      }
      try {
        await expectLater(
          fixture.store.open('linked/workspace/outside.md'),
          throwsA(failure(AppErrorCode.invalidPath)),
        );
        final alias = DocumentStore(
          Directory(p.join(link.path, 'workspace')),
          fixture.store.queue,
        );
        await expectLater(
          alias.import('escape.md', [66]),
          throwsA(failure(AppErrorCode.invalidPath)),
        );
        await expectLater(
          WorkspaceManager(fixture.store).openDirectory(alias.root.path),
          throwsA(failure(AppErrorCode.invalidPath)),
        );
        expect(await external.store.list(), ['outside.md']);
        expect(await fixture.store.list(), isEmpty);
      } finally {
        await link.delete();
      }
    },
  );
}
