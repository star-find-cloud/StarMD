import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late DocumentStore store;
  late DraftStore journal;
  late File file;
  late DocumentSession session;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    store = fixture.store;
    file = await File(p.join(store.root.path, 'a.md')).writeAsString('base');
    session = await store.open('a.md');
    addTearDown(session.dispose);
    journal = DraftStore(File(p.join(fixture.container.path, 'journal.json')));
  });

  test(
    'catalog keeps original roots, UTC edit times and immutable snapshots',
    () async {
      final child = DocumentStore(
        await Directory(p.join(store.root.path, 'nested')).create(),
        WorkspaceQueue(),
      );
      final time = DateTime(2026, 1, 2, 3, 4, 5, 6, 7);
      final nested = DocumentDraft(
        child.root.path,
        'a.md',
        [],
        'inner',
        2,
        editedAt: time,
      );
      final old = DocumentDraft(store.root.path, 'a.md', [], 'top', 1);
      await journal.put(old);
      final first = journal.entries;
      await journal.put(nested);
      expect(first.single.text, 'top');
      expect(journal.entries, hasLength(2));
      expect(() => journal.entries.clear(), throwsUnsupportedError);
      final restart = DraftStore(journal.file);
      final all = await restart.listAll();
      expect(identical(restart.entries, all), isTrue);
      expect(all.first.editedAt, isNull);
      expect(all.last.editedAt, time.toUtc());
      expect(all.last.editedAt!.isUtc, isTrue);
      expect(all.last.root, child.root.path);
      expect(all.first.inWorkspace(child), isNull);
      final mapped = all.last.inWorkspace(store)!;
      expect(mapped.path, 'nested/a.md');
      expect(mapped.editedAt, time.toUtc());
      expect(mapped.key, nested.key);
      await restart.list(store);
      expect(restart.entries.last.path, 'a.md');
      await restart.discard(mapped);
      expect(restart.entries.single.text, 'top');
      expect(all, hasLength(2));
    },
  );

  test('legacy records stay undated and unchanged on no-op backup', () async {
    final old = DocumentDraft(
      store.root.path,
      'a.md',
      utf8.encode('base'),
      'draft',
      5,
    );
    final raw = jsonEncode({
      'version': 1,
      'documents': [old],
    });
    await journal.file.writeAsString(raw);
    expect((await journal.listAll()).single.editedAt, isNull);
    session.edit('draft');
    await journal.put(DocumentDraft.capture(store, session));
    expect(await journal.file.readAsString(), raw);
    expect(journal.entries.single.editedAt, isNull);
    session.edit('new');
    final edited = DocumentDraft.capture(store, session);
    await journal.put(edited);
    await journal.put(
      DocumentDraft.capture(store, session, editedAt: DateTime.utc(2099)),
    );
    expect((await journal.listAll()).single.editedAt, edited.editedAt);
  });

  test(
    'a damaged timestamp preserves both the old catalog and the journal',
    () async {
      session.edit('draft');
      final draft = DocumentDraft.capture(store, session);
      await journal.put(draft);
      final raw = jsonEncode({
        'version': 1,
        'documents': [
          {...draft.toJson(), 'editedAt': 'not a timestamp'},
        ],
      });
      await journal.file.writeAsString(raw);
      final incompatible = throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.draftIncompatible,
        ),
      );
      await expectLater(journal.listAll(), incompatible);
      await expectLater(journal.remove(draft), incompatible);
      expect(journal.entries.single.editedAt, draft.editedAt);
      expect(await journal.file.readAsString(), raw);
    },
  );

  test('inspection distinguishes baseline, changed, identical, unreadable and missing', () async {
    session.edit('draft');
    final draft = DocumentDraft.capture(store, session);
    expect(await draft.inspect(), DraftAccess.unchanged);
    await file.writeAsString('external');
    expect(await draft.inspect(), DraftAccess.changed);
    await file.writeAsBytes([239, 187, 191, ...utf8.encode('draft')]);
    expect(await draft.inspect(), DraftAccess.identical);
    await file.writeAsBytes([255, 254]);
    expect(await draft.inspect(), DraftAccess.unavailable);
    await file.delete();
    expect(await draft.inspect(), DraftAccess.missing);
    expect(await file.exists(), isFalse);
    expect(await journal.file.exists(), isFalse);
    await Directory(file.path).create();
    expect(await draft.inspect(), DraftAccess.unavailable);
  });

  test(
    'inspection rejects traversal, provider access and directory links',
    () async {
      final target = await fixture.container.createTemp('outside-');
      await File(p.join(target.path, 'a.md')).writeAsString('draft');
      final link = Link(p.join(store.root.path, 'linked'));
      if (Platform.isWindows) {
        final result = await Process.run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'New-Item -ItemType Junction -Path $env:STARMDS_LINK -Target $env:STARMDS_TARGET',
          ],
          environment: {
            'STARMDS_LINK': link.path,
            'STARMDS_TARGET': target.path,
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
      } else {
        await link.create(target.path);
      }
      addTearDown(link.delete);
      final uri = LinkedDocument.fromMap({
        'name': 'a.md',
        'uri': 'content://provider/a',
      });
      for (final path in ['../a.md', 'linked/a.md', uri.key]) {
        final draft = DocumentDraft(store.root.path, path, [], 'draft', 1);
        expect(await draft.inspect(), DraftAccess.unavailable);
      }
    },
  );

  test(
    'pending, failed and retry indicators belong to their document only',
    () async {
      await store.import('b.md', utf8.encode('b'));
      final other = await store.open('b.md');
      addTearDown(other.dispose);
      final started = Completer<void>();
      final release = Completer<void>();
      var attempt = 0;
      final unreliable = DraftStore(
        journal.file,
        replace: (temp, target) async {
          if (++attempt == 1) {
            started.complete();
            await release.future;
            throw const FileSystemException('injected');
          }
          await temp.rename(target.path);
        },
      );
      final backup = DraftBackup(unreliable)
        ..bind(store, session)
        ..bind(store, other);
      addTearDown(backup.dispose);
      session.edit('a draft');
      await started.future;
      expect(backup.isPending(session), isTrue);
      expect(backup.isPending(other), isFalse);
      other.edit('b draft');
      expect(backup.isPending(other), isTrue);
      final flushing = backup.flush();
      release.complete();
      await expectLater(flushing, throwsA(isA<AppError>()));
      expect(backup.failureFor(session), AppErrorCode.draftStorageFailed);
      expect(backup.failureFor(other), isNull);
      expect(backup.isPending(other), isFalse);
      expect(unreliable.entries.single.text, 'b draft');
      final retry = backup.flush();
      expect(backup.isPending(session), isTrue);
      expect(backup.failureFor(session), isNull);
      await retry;
      expect(backup.isPending(session), isFalse);
      expect(backup.failure, isNull);
      expect(unreliable.entries, hasLength(2));
    },
  );
}
