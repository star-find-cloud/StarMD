import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late WorkspaceManager manager;
  final start = DateTime.utc(2026, 1, 1);
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    manager = WorkspaceManager(fixture.store);
  });
  tearDown(() => fixture.dispose());

  Future<void> hide(String relative, {bool recycle = true}) =>
      manager.hideDirectory(
        manager.activeId,
        relative,
        recycle: recycle,
        label: relative,
        now: start,
      );

  test(
    'remove hides a subtree across restart and leaves its bytes on disk',
    () async {
      await fixture.store.createDirectory('folder');
      await fixture.store.import('folder/page.md', [65]);
      await hide('folder', recycle: false);
      final restarted = WorkspaceManager(fixture.store);
      final store = await restarted.load();
      expect(
        (await store.scan(excludeDirectory: restarted.isHidden)).directories,
        isEmpty,
      );
      expect(await store.list(), ['folder/page.md']);
      expect(restarted.trash, isEmpty);
    },
  );

  test(
    'project restore preserves registration, Git files and all bytes',
    () async {
      final external = await IsolatedWorkspace.create();
      addTearDown(external.dispose);
      final git = await Directory(p.join(external.store.root.path, '.git'))
          .create();
      final head = await File(p.join(git.path, 'HEAD'))
          .writeAsString('ref: refs/heads/main');
      await manager.openDirectory(external.store.root.path);
      final id = manager.activeId;
      await hide('');
      expect(manager.activeId, 'local');
      expect(await external.store.root.exists(), isFalse);
      manager = WorkspaceManager(fixture.store);
      await manager.load();
      expect(manager.entries.map((e) => e.id), isNot(contains(id)));
      await manager.restoreDirectory(
        manager.trash.single.id,
        now: start.add(const Duration(days: 29)),
      );
      expect(manager.entries.map((e) => e.id), contains(id));
      expect(await head.readAsString(), 'ref: refs/heads/main');
    },
  );

  test(
    'expiry erases only the quarantined copy at the 30 day boundary',
    () async {
      await fixture.store.createDirectory('folder');
      await fixture.store.import('folder/old.md', [65]);
      await hide('folder');
      final item = manager.trash.single;
      final payload = Directory(
        p.join(manager.managed.path, '.starmd-trash-${item.id}'),
      );
      expect(await File(p.join(payload.path, 'old.md')).readAsBytes(), [65]);
      await fixture.store.createDirectory('folder');
      await fixture.store.import('folder/new.md', [66]);
      await manager.cleanExpired(
        now: item.expiresAt.subtract(const Duration(microseconds: 1)),
      );
      expect(await payload.exists(), isTrue);
      await expectLater(
        manager.restoreDirectory(item.id, now: start),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.pathAlreadyExists,
          ),
        ),
      );
      await expectLater(
        manager.restoreDirectory(item.id, now: item.expiresAt),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.trashExpired,
          ),
        ),
      );
      await manager.cleanExpired(now: item.expiresAt);
      expect(manager.trash, isEmpty);
      expect(await payload.exists(), isFalse);
      expect(await fixture.store.list(), ['folder/new.md']);
    },
  );

  test('stale window cannot drop a newer trash record', () async {
    final stale = WorkspaceManager(fixture.store);
    await stale.load();
    await fixture.store.createDirectory('folder');
    await hide('folder');
    await expectLater(
      stale.select('local'),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.workspaceCatalogChanged,
        ),
      ),
    );
    await stale.load();
    expect(stale.trash.single.id, manager.trash.single.id);
  });

  test('local project can be recycled and restored after restart', () async {
    await fixture.store.import('readme.md', [97]);
    await hide('');
    final id = manager.activeId;
    manager = WorkspaceManager(fixture.store);
    await manager.load();
    expect(manager.activeId, id);
    await manager.restoreDirectory(manager.trash.single.id, now: start);
    expect(await (await manager.select('local')).list(), ['readme.md']);
  });
}
