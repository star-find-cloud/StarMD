import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';

import 'support/isolated_workspace.dart';

/// Rewrite after the save has prepared its temporary file.
class _RacingStore extends DocumentStore {
  _RacingStore(DocumentStore store) : super(store.root, store.queue);
  int resolutions = 0;

  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) async {
    final file = await super.resolve(relative, markdownOnly: markdownOnly);
    if (++resolutions == 2) await file.writeAsString('last minute');
    return file;
  }
}

void main() {
  late IsolatedWorkspace fixture;
  late DocumentStore store;
  late DocumentSession session;
  late File file;
  final changed = throwsA(
    isA<AppError>().having(
      (e) => e.code,
      'code',
      AppErrorCode.fileChangedExternally,
    ),
  );

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    store = fixture.store;
    file = await File(p.join(store.root.path, 'a.md')).writeAsString('base');
    session = await store.open('a.md');
    addTearDown(session.dispose);
  });

  Future<DocumentSession> external(String text) async {
    await file.writeAsString(text);
    final fresh = await store.open('a.md');
    addTearDown(fresh.dispose);
    return fresh;
  }

  test(
    'back-to-back saves follow only earlier successful local writes',
    () async {
      session.edit('one');
      final first = store.save(session);
      session.edit('two');
      final second = store.save(session);
      session.edit('base');
      final third = store.save(session);
      await Future.wait([first, second, third]);
      expect(await file.readAsString(), 'base');
      expect(session.dirty, isFalse);
      expect(session.savedRevision, 3);
    },
  );

  test(
    'adopting matching external text invalidates an older queued save',
    () async {
      session.edit('one');
      final gate = Completer<void>();
      final blocked = store.queue.run(() => gate.future);
      final saving = store.save(session);
      session.edit('two');
      final disk = await external('two');
      expect(session.acceptMatchingDisk(disk), isTrue);
      gate.complete();
      await blocked;
      await expectLater(
        saving,
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.editorChanged,
          ),
        ),
      );
      expect(await file.readAsString(), 'two');
      expect(session.dirty, isFalse);
    },
  );

  test(
    'replacement failure never promotes the reviewed disk to baseline',
    () async {
      session.edit('mine');
      final reviewed = await external('theirs');
      final broken = DocumentStore(
        store.root,
        store.queue,
        replace: (_, _) async => throw const FileSystemException('injected'),
      );
      await expectLater(
        broken.save(session, reviewedDisk: reviewed),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.storageFailed,
          ),
        ),
      );
      expect(session.dirty, isTrue);
      expect(session.baselineBytes, utf8.encode('base'));
      expect(await file.readAsString(), 'theirs');
      await expectLater(store.save(session), changed);
      expect(await file.readAsString(), 'theirs');
    },
  );

  test('matching external text adopts BOM and clears only its draft without writing', () async {
    final journal = DraftStore(
      File(p.join(fixture.container.path, 'drafts.json')),
    );
    final backup = DraftBackup(journal)..bind(store, session);
    addTearDown(backup.dispose);
    session.edit('mine');
    await backup.flush();
    expect(await journal.list(store), hasLength(1));
    final other = await external('different');
    expect(session.acceptMatchingDisk(other), isFalse);
    expect(session.dirty, isTrue);
    const bom = [239, 187, 191];
    await file.writeAsBytes([...bom, ...utf8.encode('mine')]);
    final disk = await store.open('a.md');
    addTearDown(disk.dispose);
    final timestamp = await file.lastModified();
    expect(session.sameBaseline(disk), isFalse);
    var notified = 0;
    session.addListener(() => notified++);
    expect(session.acceptMatchingDisk(disk), isTrue);
    expect(session.acceptMatchingDisk(disk), isTrue);
    expect(notified, 1);
    expect(session.sameBaseline(disk), isTrue);
    expect(session.hasBom, isTrue);
    expect(session.dirty, isFalse);
    await backup.flush();
    expect(await journal.list(store), isEmpty);
    expect(await file.lastModified(), timestamp);
    session.edit('next');
    await store.save(session);
    await backup.flush();
    expect(await file.readAsBytes(), [...bom, ...utf8.encode('next')]);
    final withoutBom = await external('next');
    expect(session.acceptMatchingDisk(withoutBom), isTrue);
    expect(session.hasBom, isFalse);
  });

  test('reviewed overwrite rejects an external edit while queued', () async {
    session.edit('mine');
    final reviewed = await external('reviewed');
    final gate = Completer<void>();
    final blocked = store.queue.run(() => gate.future);
    final saving = store.save(session, reviewedDisk: reviewed);
    await file.writeAsString('newer');
    gate.complete();
    await blocked;
    await expectLater(saving, changed);
    expect(session.baselineBytes, utf8.encode('base'));
    expect(session.dirty, isTrue);
    expect(await file.readAsString(), 'newer');
  });

  test(
    'second check protects reviewed and ordinary saves before replacement',
    () async {
      session.edit('mine');
      for (final overwrite in [false, true]) {
        final reviewed = overwrite ? await external('reviewed') : null;
        final racing = _RacingStore(store);
        await expectLater(
          racing.save(session, reviewedDisk: reviewed),
          changed,
        );
        expect(session.dirty, isTrue);
        expect(session.baselineBytes, utf8.encode('base'));
        expect(await file.readAsString(), 'last minute');
        expect(await store.root.list().toList(), hasLength(1));
      }
    },
  );

  test(
    'confirmation writes only the requested revision even while queued',
    () async {
      session.edit('confirmed');
      final reviewed = await external('their edit');
      final gate = Completer<void>();
      final blocked = store.queue.run(() => gate.future);
      final saving = store.save(session, reviewedDisk: reviewed);
      session.edit('later');
      gate.complete();
      await blocked;
      await saving;
      expect(await file.readAsString(), 'confirmed');
      expect(session.baselineBytes, utf8.encode('confirmed'));
      expect(session.text, 'later');
      expect(session.dirty, isTrue);
      session.edit('confirmed');
      expect(session.dirty, isFalse);
    },
  );

  test('undo compares to the baseline and a completed write compares to current text', () async {
    session.edit('changed');
    session.edit('base');
    expect(session.dirty, isFalse);
    session.edit('first');
    final saving = store.save(session);
    session.edit('base');
    expect(session.dirty, isFalse);
    await saving;
    expect(session.dirty, isTrue);
    expect(session.text, 'base');
    expect(await file.readAsString(), 'first');
    final again = store.save(session);
    session.edit('second');
    session.edit('base');
    await again;
    expect(session.dirty, isFalse);
    expect(session.savedRevision, session.revision);
    expect(await file.readAsString(), 'base');
  });

  test('a legacy local link requires an exact reviewed snapshot', () async {
    final link = LinkedDocument.fromMap({'name': 'a.md', 'path': file.path});
    final linked = await link.open(store.queue);
    addTearDown(linked.dispose);
    linked.edit('mine');
    await file.writeAsString('theirs');
    final reviewed = await link.open(store.queue);
    addTearDown(reviewed.dispose);
    await file.writeAsBytes([239, 187, 191, ...utf8.encode('theirs')]);
    await expectLater(
      link.save(linked, store.queue, reviewedDisk: reviewed),
      changed,
    );
    expect(linked.dirty, isTrue);
    final latest = await link.open(store.queue);
    addTearDown(latest.dispose);
    await link.save(linked, store.queue, reviewedDisk: latest);
    expect(await file.readAsString(), 'mine');
    expect(linked.dirty, isFalse);
  });
}
