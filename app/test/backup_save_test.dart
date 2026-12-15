import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

class _ConcurrentWriter extends DocumentStore {
  _ConcurrentWriter(DocumentStore store) : super(store.root, store.queue);
  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) async {
    final target = await super.resolve(relative, markdownOnly: markdownOnly);
    if (await target.exists()) await target.writeAsString('external');
    return target;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late IsolatedWorkspace fixture;
  late DocumentStore store;
  late File file;
  late WorkspaceManager manager;
  const initial = [0xef, 0xbb, 0xbf, 65, 13, 10];
  Matcher fails(AppErrorCode code) =>
      throwsA(isA<AppError>().having((e) => e.code, 'code', code));

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    store = fixture.store;
    manager = WorkspaceManager(store);
    file = await File(p.join(store.root.path, 'note.md')).writeAsBytes(initial);
  });

  test('queued saves capture the real predecessor once per write', () async {
    final session = await store.open('note.md');
    addTearDown(session.dispose);
    final history = <Uint8List>[];
    Future<void> capture(Uint8List bytes) async {
      expect(bytes, await file.readAsBytes());
      history.add(bytes);
    }

    await store.save(session, beforeReplace: capture);
    session.edit('one');
    final first = store.save(session, beforeReplace: capture);
    session.edit('two');
    final second = store.save(session, beforeReplace: capture);
    await Future.wait([first, second]);
    expect(history, [initial, utf8.encode('\uFEFFone')]);
    expect(await file.readAsBytes(), utf8.encode('\uFEFFtwo'));
    expect(session.dirty, isFalse);
  });

  test(
    'a failed backup aborts replacement and preserves unsaved input',
    () async {
      final session = await store.open('note.md');
      addTearDown(session.dispose);
      session.edit('pending');
      await expectLater(
        store.save(
          session,
          beforeReplace: (_) async =>
              throw const AppError(AppErrorCode.storageFailed),
        ),
        fails(AppErrorCode.storageFailed),
      );
      expect(session.dirty, isTrue);
      expect(session.text, 'pending');
      expect(session.baselineBytes, initial);
      expect(await file.readAsBytes(), initial);
      expect(await store.root.list().toList(), hasLength(1));
    },
  );

  test('restore copies and writes the reviewed bytes including BOM or empty content', () async {
    for (final text in ['mixed\nline\r\nend  ', '\uFEFF\uFEFF文\r\n', '']) {
      final disk = await store.open('note.md');
      addTearDown(disk.dispose);
      final input = Uint8List.fromList(utf8.encode(text));
      final restore = DocumentSession.fromBytes('note.md', input);
      addTearDown(restore.dispose);
      input.fillRange(0, input.length, 0);
      expect(restore.text, text.replaceFirst('\uFEFF', ''));
      expect(restore.dirty, isFalse);
      Uint8List? previous;
      await store.save(
        restore,
        reviewedDisk: disk,
        beforeReplace: (bytes) async {
          previous = bytes;
        },
      );
      expect(previous, disk.baselineBytes);
      expect(await file.readAsBytes(), utf8.encode(text));
      expect(restore.dirty, isFalse);
    }
  });

  test(
    'a stale preview or removed target never starts a backup or writes',
    () async {
      final disk = await store.open('note.md');
      addTearDown(disk.dispose);
      final snapshot = DocumentSession.fromBytes('note.md', Uint8List(0));
      addTearDown(snapshot.dispose);
      Future<SaveOutcome> restore() => store.save(
        snapshot,
        reviewedDisk: disk,
        beforeReplace: (_) async =>
            fail('stale restore must not capture bytes'),
      );
      await file.writeAsString('newer');
      await expectLater(restore(), fails(AppErrorCode.fileChangedExternally));
      expect(await file.readAsString(), 'newer');
      await file.delete();
      await expectLater(restore(), fails(AppErrorCode.storageFailed));
      expect(await file.exists(), isFalse);
    },
  );

  test('restore rechecks disk and editor state after backup', () async {
    final disk = await store.open('note.md');
    addTearDown(disk.dispose);
    final snapshot = DocumentSession.fromBytes('note.md', Uint8List(0));
    addTearDown(snapshot.dispose);
    var current = true;
    await expectLater(
      store.save(
        snapshot,
        reviewedDisk: disk,
        stillCurrent: () => current,
        beforeReplace: (_) async {
          current = false;
        },
      ),
      fails(AppErrorCode.operationCancelled),
    );
    expect(await file.readAsBytes(), initial);
    await expectLater(
      store.save(
        snapshot,
        reviewedDisk: disk,
        beforeReplace: (_) async {
          await file.writeAsString('newer');
        },
      ),
      fails(AppErrorCode.fileChangedExternally),
    );
    expect(await file.readAsString(), 'newer');
  });

  test(
    'missing recovery preserves empty files, BOM and original newlines',
    () async {
      await store.createDirectory('nested');
      final bytes = Uint8List.fromList(initial);
      final saving = store.restoreMissing(
        'nested/old.md',
        bytes,
        stillCurrent: () => true,
      );
      bytes.fillRange(0, bytes.length, 0);
      await saving;
      expect(
        await (await store.resolve('nested/old.md')).readAsBytes(),
        initial,
      );
      await store.restoreMissing(
        'nested/blank.md',
        Uint8List(0),
        stillCurrent: () => true,
      );
      expect(
        await (await store.resolve('nested/blank.md')).readAsBytes(),
        isEmpty,
      );
    },
  );

  test(
    'missing recovery never overwrites a new file or creates a missing parent',
    () async {
      final bytes = Uint8List.fromList(initial);
      await file.delete();
      final writing = store.queue.run(() => file.writeAsString('other'));
      final saving = store.restoreMissing(
        'note.md',
        bytes,
        stillCurrent: () => true,
      );
      await writing;
      await expectLater(saving, fails(AppErrorCode.fileChangedExternally));
      expect(await file.readAsString(), 'other');
      await file.delete();
      await expectLater(
        _ConcurrentWriter(store)
            .restoreMissing('note.md', bytes, stillCurrent: () => true),
        fails(AppErrorCode.fileChangedExternally),
      );
      expect(await file.readAsString(), 'external');
      await expectLater(
        store.restoreMissing('gone/note.md', bytes, stillCurrent: () => true),
        fails(AppErrorCode.invalidPath),
      );
      await expectLater(
        store.restoreMissing('cancel.md', bytes, stillCurrent: () => false),
        fails(AppErrorCode.operationCancelled),
      );
      expect((await store.scan()).directories, isEmpty);
      expect(await store.list(), ['note.md']);
    },
  );

  test(
    'local links capture the reviewed file instead of the old baseline',
    () async {
      final link = LinkedDocument.fromMap({
        'name': 'note.md',
        'path': file.path,
      });
      final session = await link.open(store.queue);
      addTearDown(session.dispose);
      session.edit('chosen');
      await file.writeAsString('external');
      final reviewed = await link.open(store.queue);
      addTearDown(reviewed.dispose);
      Uint8List? backup;
      await link.save(
        session,
        store.queue,
        reviewedDisk: reviewed,
        beforeReplace: (bytes) async {
          backup = bytes;
        },
      );
      expect(backup, utf8.encode('external'));
      expect(await file.readAsBytes(), utf8.encode('\uFEFFchosen'));
    },
  );

  test(
    'provider links reject changes during backup before invoking write',
    () async {
      final link = LinkedDocument.fromMap({
        'name': 'note.md',
        'uri': 'content://provider/doc',
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var disk = Uint8List.fromList(initial);
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'readLinkedDocument');
        return disk;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
      final session = await link.open(store.queue);
      addTearDown(session.dispose);
      session.edit('new');
      await expectLater(
        link.save(
          session,
          store.queue,
          beforeReplace: (bytes) async {
            expect(bytes, initial);
            disk = Uint8List(0);
          },
        ),
        fails(AppErrorCode.fileChangedExternally),
      );
      expect(session.dirty, isTrue);
      expect(session.baselineBytes, initial);
    },
  );

  test(
    'private Markdown cannot be registered as a root or linked document',
    () async {
      await manager.load();
      final root = await Directory(p.join(manager.managed.path, 'backups'))
          .create();
      final other = await root.createTemp('project-');
      final private = await File(p.join(other.path, 'note.bak.md'))
          .writeAsString('private');
      expect(manager.isPrivateBackup(private.path), isTrue);
      expect(
        manager.isPrivateBackup(
          p.join(store.root.path, 'backups', 'note.bak.md'),
        ),
        isFalse,
      );
      for (final directory in [
        fixture.container,
        manager.managed,
        root,
        other,
      ]) {
        await expectLater(
          manager.openDirectory(directory.path),
          fails(AppErrorCode.invalidPath),
        );
      }
      final index = LinkedDocumentIndex(manager.managed, store.queue);
      final link = LinkedDocument.fromMap({
        'name': 'note.bak.md',
        'path': private.path,
      });
      await expectLater(
        index.remember('local', link),
        fails(AppErrorCode.invalidPath),
      );
      expect(await index.list('local'), isEmpty);
      final oldIndex = File(
        p.join(manager.managed.path, 'linked-documents', 'local.json'),
      );
      await oldIndex.writeAsString(
        jsonEncode({
          'version': 1,
          'documents': [link],
        }),
      );
      await expectLater(index.list('local'), fails(AppErrorCode.invalidPath));
      expect(await store.list(), ['note.md']);
      expect(await private.readAsString(), 'private');
    },
  );

  test(
    'old manifests cannot expose backups, including inactive roots',
    () async {
      await manager.load();
      for (final path in [
        fixture.container.path,
        p.join(manager.managed.path, 'backups', 'old'),
      ]) {
        final raw = jsonEncode({
          'version': 2,
          'active': 'local',
          'repositories': [
            {'id': 'repo-other', 'label': 'old', 'externalPath': path},
          ],
        });
        await manager.metadata.writeAsString(raw);
        await expectLater(manager.load(), fails(AppErrorCode.invalidPath));
        expect(manager.workspaceRoots, [store.root.path]);
        expect(await manager.metadata.readAsString(), raw);
      }
    },
  );

  test(
    'backup isolation includes hidden registrations and managed clones',
    () async {
      await manager.load();
      final clone = await manager.managed.createTemp('repo-');
      await manager.metadata.writeAsString(
        jsonEncode({
          'version': 2,
          'active': 'local',
          'repositories': [
            {'id': p.basename(clone.path), 'label': 'clone'},
          ],
        }),
      );
      await manager.load();
      final external = await fixture.container.createTemp('external-');
      await manager.openDirectory(external.path);
      await manager.hideDirectory(
        manager.activeId,
        '',
        recycle: false,
        label: 'other',
      );
      expect(manager.entries, hasLength(2));
      expect(manager.workspaceRoots, [
        store.root.path,
        clone.path,
        external.path,
      ]);
    },
  );
}
