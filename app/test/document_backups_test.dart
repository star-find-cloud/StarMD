import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/editing_backup.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late Directory managed;
  late Directory folder;
  late File journal;
  late File index;
  late String root;
  late DocumentBackups storage;
  late List<String> roots;

  Matcher fails(AppErrorCode code) =>
      throwsA(isA<AppError>().having((error) => error.code, 'code', code));
  final storageFailed = fails(AppErrorCode.draftStorageFailed);
  final incompatible = fails(AppErrorCode.draftIncompatible);
  final invalidPath = fails(AppErrorCode.invalidPath);

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    root = fixture.store.root.path;
    managed = Directory(p.join(fixture.container.path, '.workspace-managed'));
    folder = Directory(p.join(managed.path, 'backups'));
    index = File(p.join(folder.path, 'index.json'));
    journal = File(p.join(managed.path, 'document-drafts.json'));
    roots = [root];
    storage = DocumentBackups(managed, workspaceRoots: () => roots);
  });

  test(
    'corrupt duplicate on restart cannot destroy a valid recovery',
    () async {
      await storage.protect(root, 'a.md', [65]);
      await storage.retainEditing(root, 'a.md');
      final original = (await storage.list()).single;
      await storage.protect(root, 'a.md', [65]);
      final latest = (await storage.list()).singleWhere(
        (e) => e.kind == BackupKind.editing,
      );
      await File(p.join(folder.path, latest.id, 'a.bak.md')).writeAsString('X');
      final restarted = DocumentBackups(managed);
      expect(await restarted.read(original), [65]);
    },
  );

  test('failed writes on different baselines retain the last successful predecessor', () async {
    final store = fixture.store;
    final file = await File(p.join(root, 'a.md')).writeAsString('A');
    final doc = await store.open('a.md');
    addTearDown(doc.dispose);
    Future<SaveOutcome> save(DocumentStore target, DocumentSession disk) =>
        storage.save(target, doc, reviewedDisk: disk);
    doc.edit('B');
    final first = await store.open('a.md');
    addTearDown(first.dispose);
    await save(store, first);
    final original = (await storage.list()).single;
    doc.edit('C');
    final locked = DocumentStore(
      store.root,
      store.queue,
      replace: (_, _) async => throw const FileSystemException('locked'),
    );
    for (final baseline in ['B', 'D']) {
      await file.writeAsString(baseline);
      final disk = await store.open('a.md');
      addTearDown(disk.dispose);
      await expectLater(save(locked, disk), fails(AppErrorCode.storageFailed));
      expect(await file.readAsString(), baseline);
      expect(await storage.read(original), [65]);
    }
    final disk = await store.open('a.md');
    addTearDown(disk.dispose);
    await save(store, disk);
    expect(await file.readAsString(), 'C');
    final finalCopies = await storage.list();
    expect([
      for (final item in finalCopies) (await storage.read(item)).single,
    ], unorderedEquals([66, 68]));
  });

  test(
    'pruning after a successful write cannot mark the write as failed',
    () async {
      final store = fixture.store;
      final file = await File(p.join(root, 'a.md')).writeAsString('A');
      final doc = await store.open('a.md');
      addTearDown(doc.dispose);
      final catalog = DocumentBackups(
        managed,
        replace: (temp, target) async {
          if (await file.readAsString() == 'D') {
            throw const FileSystemException('index locked');
          }
          await temp.rename(target.path);
        },
      );
      for (final value in ['B', 'C', 'D']) {
        doc.edit(value);
        final result = await catalog.save(store, doc);
        expect(result.cleanupFailed, value == 'D');
        expect(doc.dirty, isFalse);
        expect(await file.readAsString(), value);
      }
      expect(await catalog.list(), hasLength(3));
      // Reopen without the injected lock and let the next save prune again.
      doc.edit('E');
      expect((await storage.save(store, doc)).cleanupFailed, isFalse);
      expect(await storage.list(), hasLength(2));
    },
  );

  test(
    'a failed restore keeps the source and last successful predecessor',
    () async {
      final store = fixture.store;
      final file = await File(p.join(root, 'a.md')).writeAsString('A');
      final doc = await store.open('a.md');
      addTearDown(doc.dispose);
      for (final value in ['B', 'C']) {
        doc.edit(value);
        await storage.save(store, doc);
      }
      final copies = await storage.list();
      final source = (await storage.read(copies.first)).single == 65
          ? copies.first
          : copies.last;
      final last = copies.singleWhere((e) => e.id != source.id);
      final restored = DocumentSession.fromBytes(
        'a.md',
        await storage.read(source),
      );
      addTearDown(restored.dispose);
      final locked = DocumentStore(
        store.root,
        store.queue,
        replace: (_, _) async => throw const FileSystemException('locked'),
      );
      await expectLater(
        storage.save(
          locked,
          restored,
          reviewedDisk: doc,
          preserveId: source.id,
        ),
        fails(AppErrorCode.storageFailed),
      );
      expect(await file.readAsString(), 'C');
      expect(await storage.read(source), [65]);
      expect(await storage.read(last), [66]);
    },
  );

  test(
    'a failed clear from a closed session cannot erase newer edits',
    () async {
      var denied = false;
      final catalog = DocumentBackups(
        managed,
        replace: (temporary, target) async {
          if (denied) throw const FileSystemException('busy');
          await temporary.rename(target.path);
        },
      );
      final edits = EditingBackup(catalog);
      addTearDown(edits.dispose);
      final workspace = fixture.store;
      await workspace.import('a.md', utf8.encode('disk'));
      final first = await workspace.open('a.md');
      edits.bind(workspace, first);
      first.edit('older');
      await edits.flush();
      denied = true;
      first.edit('disk');
      await expectLater(edits.flush(), storageFailed);
      edits.unbind(first);
      first.dispose();
      denied = false;
      final second = await workspace.open('a.md');
      edits.bind(workspace, second);
      second.edit('newer');
      await edits.flush();
      expect(edits.failure, isNull);
      expect(
        utf8.decode(await catalog.read((await catalog.list()).single)),
        'newer',
      );
      edits.unbind(second);
      second.dispose();
    },
  );

  Future<List<File>> bodies() => folder
      .list(recursive: true, followLinks: false)
      .where((f) => f is File && f.path.endsWith('.bak.md'))
      .cast<File>()
      .toList();

  Future<Link> linkDirectory(String path, String target) async {
    final link = Link(path);
    if (!Platform.isWindows) return link.create(target);
    final result = await Process.run(
      'pwsh',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'New-Item -ItemType Junction -Path $env:STARMDS_LINK -Target $env:STARMDS_TARGET',
      ],
      environment: {'STARMDS_LINK': path, 'STARMDS_TARGET': target},
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return link;
  }

  Map<String, Object> legacy(String path, String text, {DateTime? editedAt}) =>
      {
        'root': root,
        'path': path,
        'baseline': base64Encode(utf8.encode('\uFEFF初始内容\r\n')),
        'text': text,
        'revision': 2,
        if (editedAt != null) 'editedAt': editedAt.toIso8601String(),
      };

  Future<String> writeLegacy(List<Map<String, Object>> documents) async {
    await managed.create();
    final raw = jsonEncode({'version': 1, 'documents': documents});
    await journal.writeAsString(raw);
    return raw;
  }

  test(
    'real Markdown preserves bytes across paths, projects and links',
    () async {
      final clone = p.join(managed.path, 'repo-example');
      final external = p.join(fixture.container.path, '外部');
      roots.addAll([clone, external]);
      await Directory(clone).create(recursive: true);
      await Directory(external).create();
      final link = LinkedDocument.fromMap({
        'uri': 'content://docs/something',
        'name': '同名.md',
      });
      final inputs = {
        (root, '甲/同名.md'): utf8.encode('\uFEFF正文秘密  \r\n📝\n尾部'),
        (root, '乙/同名.md'): <int>[],
        (clone, '甲/同名.md'): utf8.encode('托管'),
        (external, '甲/同名.md'): utf8.encode('外部'),
        (root, link.key): utf8.encode('授权文件'),
      };
      await Future.wait([
        for (final item in inputs.entries)
          storage.protect(
            item.key.$1,
            item.key.$2,
            item.value,
            name: item.key.$2 == link.key ? link.name : null,
          ),
      ]);
      final entries = await storage.list();
      expect(entries.length, inputs.length);
      expect(entries.map((e) => e.id).toSet(), hasLength(inputs.length));
      for (final entry in entries) {
        expect(entry.name, '同名.md');
        expect(entry.kind, BackupKind.editing);
        expect(await storage.read(entry), inputs[(entry.root, entry.path)]);
        final body = File(p.join(folder.path, entry.id, '同名.bak.md'));
        expect(await body.readAsBytes(), inputs[(entry.root, entry.path)]);
      }
      final raw = await index.readAsString();
      expect(raw, isNot(contains('正文秘密')));
      expect(raw, isNot(contains(base64Encode(inputs.values.first))));
      for (final path in roots) {
        expect(await Directory(path).list().toList(), isEmpty);
      }
    },
  );

  test(
    'coalesced editing is separate from bounded previous versions',
    () async {
      final bytes = [65];
      final write = storage.protect(root, 'a.md', bytes);
      bytes[0] = 66;
      await write;
      final review = (await storage.list()).single;
      expect(await storage.read(review), [65]);
      await Future.wait([
        for (var i = 0; i < 12; i++) storage.protect(root, 'a.md', [i]),
      ]);
      expect(await storage.read((await storage.list()).single), [11]);
      await expectLater(storage.read(review), storageFailed);
      expect(await bodies(), hasLength(1));
      Future<void> previous(int n, {String? preserve}) => storage.protect(
        root,
        'a.md',
        [n],
        previous: true,
        preserveId: preserve,
      );
      await previous(1);
      final one = (await storage.list()).singleWhere(
        (e) => e.kind == BackupKind.previous,
      );
      await previous(2);
      await previous(2);
      await previous(3, preserve: one.id);
      await storage.clearEditing(root, 'a.md');
      expect(await storage.read(one), [1]);
      expect(await bodies(), hasLength(3));
      await previous(4);
      await expectLater(storage.read(one), storageFailed);
      final reopened = DocumentBackups(managed);
      final saved = await reopened.list();
      expect(saved.map((e) => e.kind), everyElement(BackupKind.previous));
      expect([
        for (final entry in saved) (await reopened.read(entry)).single,
      ], unorderedEquals([3, 4]));
      expect(await bodies(), hasLength(2));
    },
  );

  test(
    'session exit and restart retain edits without replacing v1 recovery',
    () async {
      final editedAt = DateTime.utc(2026, 3, 4);
      await writeLegacy([legacy('a.md', '旧内容  \r\n结尾', editedAt: editedAt)]);
      await storage.protect(root, 'a.md', [65]);
      await storage.protect(root, 'b.md', [66]);
      await storage.retainEditing(root, 'a.md');
      final live = await storage.list();
      expect(
        live.singleWhere((e) => e.path == 'b.md').kind,
        BackupKind.editing,
      );
      expect(live.where((e) => e.kind == BackupKind.recovery), hasLength(2));
      final reopened = DocumentBackups(managed);
      await reopened.clearEditing(root, 'b.md');
      await reopened.protect(root, 'a.md', [67]);
      await reopened.retainEditing(root, 'a.md');
      await reopened.protect(root, 'a.md', [68]);
      await reopened.clearEditing(root, 'a.md');
      await reopened.protect(root, 'a.md', [69]);
      final restarted = DocumentBackups(managed);
      await restarted.list();
      await restarted.protect(root, 'a.md', [69]);
      await restarted.retainEditing(root, 'a.md');
      final recovered = await restarted.list();
      expect(recovered, hasLength(5));
      expect(recovered.map((e) => e.kind), everyElement(BackupKind.recovery));
      expect(recovered.last.editedAt, editedAt);
      expect(
        await reopened.read(recovered.last),
        utf8.encode('\uFEFF旧内容  \r\n结尾'),
      );
      expect([
        for (final entry in recovered.take(4))
          (await restarted.read(entry)).single,
      ], unorderedEquals([65, 66, 67, 69]));
      expect(await journal.exists(), isFalse);
      expect(await bodies(), hasLength(5));
    },
  );

  test(
    'interrupted v1 migration is repeatable and keeps the only source',
    () async {
      final local = LinkedDocument.fromMap({
        'path': p.join(root, '原件.md'),
        'name': '原件.md',
      });
      final provider = LinkedDocument.fromMap({
        'uri': 'content://docs/123',
        'name': '文档.md',
      });
      final raw = await writeLegacy([
        legacy(local.key, '已关联'),
        legacy(provider.key, '提供方'),
        legacy('a.md', ''),
      ]);
      final broken = DocumentBackups(
        managed,
        replace: (_, _) async => throw const FileSystemException('interrupted'),
      );
      await expectLater(broken.list(), storageFailed);
      expect(await journal.readAsString(), raw);
      expect(await bodies(), isEmpty);
      final migrated = await storage.list();
      expect(migrated, hasLength(3));
      expect(migrated.singleWhere((e) => e.path == local.key).name, '原件.md');
      expect(
        await storage.read(migrated.singleWhere((e) => e.path == provider.key)),
        utf8.encode('\uFEFF提供方'),
      );
      expect(
        await storage.read(migrated.singleWhere((e) => e.path == 'a.md')),
        [239, 187, 191],
      );
      // Simulate power loss after the catalog switch and before legacy cleanup.
      await journal.writeAsString(raw);
      final replay = await DocumentBackups(managed).list();
      expect(
        replay.map((e) => e.id),
        unorderedEquals(migrated.map((e) => e.id)),
      );
      expect(await bodies(), hasLength(3));
      expect(await journal.exists(), isFalse);
      expect(await index.readAsString(), isNot(contains('已关联')));
    },
  );

  test('a late save cannot clear the edit made by a second window', () async {
    await storage.protect(root, 'a.md', [65]);
    final other = DocumentBackups(managed);
    await other.protect(root, 'a.md', [66]);
    await storage.clearEditing(root, 'a.md');
    final entries = await other.list();
    expect(entries, hasLength(2));
    final live = entries.singleWhere((e) => e.kind == BackupKind.editing);
    expect(await other.read(live), [66]);
    await other.clearEditing(root, 'a.md');
    expect(await storage.read((await storage.list()).single), [65]);
  });

  test(
    'queued restore revalidates any source kind before rotating disk history',
    () async {
      await storage.protect(root, 'a.md', [65]);
      final live = (await storage.list()).single;
      await storage.protect(
        root,
        'a.md',
        [66],
        previous: true,
        preserveId: live.id,
      );
      await storage.retainEditing(root, 'a.md');
      final retained = (await storage.list()).singleWhere(
        (e) => e.kind == BackupKind.recovery,
      );
      await storage.protect(
        root,
        'a.md',
        [67],
        previous: true,
        preserveId: retained.id,
      );
      final original = await index.readAsBytes();
      await expectLater(
        storage.protect(
          root,
          'b.md',
          [68],
          previous: true,
          preserveId: retained.id,
        ),
        storageFailed,
      );
      await File(p.join(folder.path, retained.id, 'a.bak.md'))
          .writeAsBytes([69]);
      await expectLater(
        storage.protect(
          root,
          'a.md',
          [68],
          previous: true,
          preserveId: retained.id,
        ),
        storageFailed,
      );
      expect(await index.readAsBytes(), original);
    },
  );

  test(
    'a failure just after publishing migrated bytes leaves both copies intact',
    () async {
      final raw = await writeLegacy([legacy('a.md', '唯一内容')]);
      final interrupted = DocumentBackups(
        managed,
        replace: (temp, target) async {
          await temp.rename(target.path);
          throw const FileSystemException('interrupted after rename');
        },
      );
      await expectLater(interrupted.list(), storageFailed);
      expect(await journal.readAsString(), raw);
      expect(
        await (await bodies()).single.readAsBytes(),
        utf8.encode('\uFEFF唯一内容'),
      );
      final replay = (await storage.list()).single;
      expect(await storage.read(replay), utf8.encode('\uFEFF唯一内容'));
      expect(await journal.exists(), isFalse);
      expect(await bodies(), hasLength(1));
    },
  );

  test(
    'unreadable or duplicate legacy records are not silently dropped',
    () async {
      for (final item in [
        legacy('../bad.md', 'outside'),
        legacy('a.md', 'duplicate'),
        legacy('.starmd-links/!!!', 'malformed'),
        {...legacy('b.md', 'broken'), 'baseline': '!!!'},
      ]) {
        final raw = await writeLegacy([legacy('a.md', 'mine'), item]);
        await expectLater(storage.protect(root, 'c.md', [65]), incompatible);
        expect(await journal.readAsString(), raw);
        expect(await index.exists(), isFalse);
        expect(await bodies(), isEmpty);
      }
    },
  );

  test(
    'replacement failure preserves the last committed index and body',
    () async {
      await storage.protect(root, 'a.md', [65], previous: true);
      final original = (await storage.list()).single;
      final raw = await index.readAsBytes();
      final broken = DocumentBackups(
        managed,
        replace: (_, _) async => throw const FileSystemException('busy'),
      );
      await expectLater(
        broken.protect(root, 'a.md', [66], previous: true),
        storageFailed,
      );
      expect(await index.readAsBytes(), raw);
      expect(await storage.read(original), [65]);
      expect(await bodies(), hasLength(1));
      await storage.protect(root, 'a.md', [67], previous: true);
      expect(await bodies(), hasLength(2));
    },
  );

  test(
    'unknown catalog/version and traversal preserve existing copies',
    () async {
      await storage.protect(root, 'a.md', [65]);
      final valid = await index.readAsString();
      for (final raw in [
        valid.replaceFirst('"version":1', '"version":2'),
        valid.replaceFirst('"editing"', '"future"'),
        valid.replaceFirst('"name":"a.md"', '"name":"../b.md"'),
        valid.replaceFirst(RegExp(r'"id":"[^"]+"'), '"id":"../escape"'),
      ]) {
        await index.writeAsString(raw);
        await expectLater(storage.clearEditing(root, 'a.md'), incompatible);
        expect(await index.readAsString(), raw);
        expect(await (await bodies()).single.readAsBytes(), [65]);
      }
    },
  );

  test('read verifies the selected metadata and exact body again', () async {
    await storage.protect(root, 'a.md', [65], previous: true);
    final original = (await storage.list()).single;
    final raw = await index.readAsString();
    await index.writeAsString(raw.replaceFirst('"previous"', '"recovery"'));
    await expectLater(storage.read(original), storageFailed);
    await index.writeAsString(raw);
    final body = (await bodies()).single;
    await body.writeAsBytes([66]);
    await expectLater(storage.read(original), storageFailed);
    await expectLater(
      storage.protect(root, 'a.md', [65], previous: true),
      storageFailed,
    );
    expect(await body.readAsBytes(), [66]);
    await body.delete();
    await expectLater(storage.read(original), storageFailed);
  });

  test(
    'workspace overlap and enclosing Git checkouts block any backup',
    () async {
      await expectLater(
        storage.protect(fixture.container.path, 'a.md', [65]),
        invalidPath,
      );
      roots.add(p.join(folder.path, 'nested'));
      await expectLater(storage.list(), invalidPath);
      roots.removeLast();
      roots.add(fixture.container.path);
      await expectLater(storage.protect(root, 'a.md', [65]), invalidPath);
      roots.removeLast();
      await File(p.join(fixture.container.path, '.git'))
          .writeAsString('gitdir: linked');
      await expectLater(storage.protect(root, 'a.md', [65]), invalidPath);
      expect(await managed.exists(), isFalse);
    },
  );

  test(
    'same bytes retain the latest spelling of Windows directories and roots',
    () async {
      await storage.protect(root, 'docs/a.md', [65]);
      await storage.protect(root.toUpperCase(), 'Docs/a.md', [65]);
      final entry = (await storage.list()).single;
      expect(entry.root, root.toUpperCase());
      expect(entry.path, 'Docs/a.md');
      expect(await storage.read(entry), [65]);
    },
    skip: !Platform.isWindows,
  );

  test(
    'directory links cannot redirect storage, reads or old-version cleanup',
    () async {
      final outside = fixture.store.root;
      final marker = await File(p.join(root, 'a.bak.md'))
          .writeAsString('untouched');
      for (final path in [managed.path, folder.path]) {
        final link = await linkDirectory(path, outside.path);
        try {
          await expectLater(storage.protect(root, 'a.md', [65]), invalidPath);
        } finally {
          await link.delete();
        }
        await managed.create();
      }
      await storage.protect(root, 'a.md', [65]);
      final entry = (await storage.list()).single;
      final body = (await bodies()).single;
      await body.delete();
      await body.parent.delete();
      final link = await linkDirectory(body.parent.path, outside.path);
      try {
        await expectLater(storage.read(entry), invalidPath);
        await storage.protect(root, 'a.md', [66]);
        expect(await marker.readAsString(), 'untouched');
        expect(await fixture.store.root.list().toList(), hasLength(1));
      } finally {
        await link.delete();
      }
    },
  );
}
