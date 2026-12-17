import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/file_tools/workspace_file_image.dart';
import 'package:starmd/ai/file_tools/workspace_file_writer.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_file_mode.dart';
import 'package:starmd/git/repository_service.dart';

const _session = 's1';

// Exact v1 table from 1397768, created only on a SQLite that supports it.
const _previousJournalSql = '''
CREATE TABLE turn_file_backup (
  session_id TEXT NOT NULL,
  turn_id TEXT NOT NULL,
  path_key TEXT NOT NULL,
  path TEXT NOT NULL,
  before_version TEXT NOT NULL,
  before_bytes BLOB,
  before_mode INTEGER CHECK (before_mode BETWEEN 0 AND 511),
  before_name TEXT,
  after_version TEXT,
  attempt_version TEXT,
  attempt_id TEXT,
  stage_intent TEXT,
  PRIMARY KEY (session_id, turn_id, path_key),
  CHECK ((before_bytes IS NULL) = (before_version = 'missing')),
  CHECK (before_bytes IS NOT NULL OR (before_mode IS NULL AND before_name IS NULL)),
  CHECK ((attempt_id IS NULL) = (attempt_version IS NULL)),
  CHECK (turn_id = '' OR stage_intent IS NULL)
) STRICT;
CREATE INDEX turn_file_backup_path_key ON turn_file_backup(path_key);
''';

const _portableV1Sql = '''
CREATE TABLE turn_file_backup (
  session_id TEXT NOT NULL CHECK (typeof(session_id) = 'text'),
  turn_id TEXT NOT NULL CHECK (typeof(turn_id) = 'text'),
  path_key TEXT NOT NULL CHECK (typeof(path_key) = 'text'),
  path TEXT NOT NULL CHECK (typeof(path) = 'text'),
  before_version TEXT NOT NULL CHECK (typeof(before_version) = 'text'),
  before_bytes BLOB CHECK (before_bytes IS NULL OR typeof(before_bytes) = 'blob'),
  before_mode INTEGER CHECK (
    before_mode IS NULL OR (typeof(before_mode) = 'integer' AND before_mode BETWEEN 0 AND 511)
  ),
  before_name TEXT CHECK (before_name IS NULL OR typeof(before_name) = 'text'),
  after_version TEXT CHECK (after_version IS NULL OR typeof(after_version) = 'text'),
  attempt_version TEXT CHECK (attempt_version IS NULL OR typeof(attempt_version) = 'text'),
  attempt_id TEXT CHECK (attempt_id IS NULL OR typeof(attempt_id) = 'text'),
  stage_intent TEXT CHECK (stage_intent IS NULL OR typeof(stage_intent) = 'text'),
  PRIMARY KEY (session_id, turn_id, path_key),
  CHECK ((before_bytes IS NULL) = (before_version = 'missing')),
  CHECK (before_bytes IS NOT NULL OR (before_mode IS NULL AND before_name IS NULL)),
  CHECK ((attempt_id IS NULL) = (attempt_version IS NULL)),
  CHECK (turn_id = '' OR stage_intent IS NULL)
);
CREATE INDEX turn_file_backup_path_key ON turn_file_backup(path_key);
''';

typedef _Prepared = ({
  OpencodeTurnFileMutation attempt,
  WorkspaceFileImage original,
});

class _Fixture {
  _Fixture(this.temp, this.workspace, this.privateDirectory);

  static Future<_Fixture> create() async {
    final temp = await Directory.systemTemp.createTemp('starmd-turn-file-');
    final root = await Directory(p.join(temp.path, 'workspace')).create();
    final private = await Directory(p.join(temp.path, 'private')).create();
    return _Fixture(temp, DocumentStore(root, WorkspaceQueue()), private);
  }

  final Directory temp, privateDirectory;
  final DocumentStore workspace;
  final unsaved = <String>{};
  final denied = <String>{};
  OpencodeTurnFileBackup? _journal;
  OpencodeTurnFileBackup get journal => _journal!;

  String get journalPath =>
      p.join(privateDirectory.path, 'turn-file-recovery.sqlite3');

  Future<void> reopen() async {
    _journal?.close();
    _journal = await OpencodeTurnFileBackup.open(
      workspace: workspace,
      privateDirectory: privateDirectory,
      hasUnsavedChanges: unsaved.contains,
      canAccess: (path) => !denied.contains(path),
    );
  }

  Future<void> dispose() async {
    _journal?.close();
    await temp.delete(recursive: true);
  }

  File file(String path) => File(p.join(workspace.root.path, path));

  late final writer = WorkspaceFileWriter(workspace);

  Future<_Prepared> begin(String turn, String path) async {
    final original = await writer.capture(path);
    final attempt = await journal.begin(
      sessionId: _session,
      turnId: turn,
      originals: {path: original},
    );
    return (attempt: attempt, original: original);
  }

  Future<void> write(
    String turn,
    String path,
    List<int> data, {
    bool recallable = true,
  }) => _apply(turn, path, data, recallable: recallable);

  Future<void> remove(String turn, String path) => _apply(turn, path, null);

  Future<void> _apply(
    String turn,
    String path,
    List<int>? data, {
    bool recallable = true,
  }) async {
    final prepared = await begin(turn, path);
    try {
      await physicalWrite(prepared, path, data);
      expect(
        await prepared.attempt.recordApplied(
          path,
          expected: data == null
              ? const OpencodeTurnFileResult.missing()
              : OpencodeTurnFileResult.bytes(
                  data,
                  identity: writer.landedIdentity(path),
                ),
        ),
        recallable,
      );
    } finally {
      expect(await prepared.attempt.finish(), isTrue);
    }
  }

  // Separate the physical effect from the receipt to simulate a process exit.
  Future<void> physicalWrite(
    _Prepared prepared,
    String path,
    List<int>? data,
  ) => writer.apply(
    path,
    prepared.original,
    data,
    createParents: false,
    dispatch: () => prepared.attempt.markDispatched(path),
    applied: (_) async {},
  );

  Future<OpencodeTurnFileReport> stage(List<String> turns) =>
      journal.stage(sessionId: _session, turnIds: turns);
}

Matcher _appError(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture fixture;

  setUp(() async {
    fixture = await _Fixture.create();
    addTearDown(fixture.dispose);
    await fixture.reopen();
  });

  test(
    'portable v2 distinguishes empty bytes and rejects malformed journal rows',
    () async {
      const empty = 'empty.md', created = 'new.md';
      await fixture.file(empty).create();
      await fixture.write('portable', empty, utf8.encode('overwritten'));
      await fixture.write('portable', created, utf8.encode('created'));
      final db = sqlite3.open(fixture.journalPath);
      try {
        final definition =
            db
                    .select(
                      "SELECT sql FROM sqlite_schema WHERE name = 'turn_file_backup'",
                    )
                    .single['sql']
                as String;
        expect(
          definition,
          isNot(matches(RegExp(r'\)\s+STRICT\b', caseSensitive: false))),
        );
        expect(db.userVersion, 2);
        final emptyRow = db.select(
          'SELECT before_bytes FROM turn_file_backup WHERE path = ?',
          [empty],
        ).single;
        final missingRow = db.select(
          'SELECT before_bytes FROM turn_file_backup WHERE path = ?',
          [created],
        ).single;
        expect(
          emptyRow['before_bytes'],
          isA<Uint8List>().having((value) => value.length, 'length', 0),
        );
        expect(missingRow['before_bytes'], isNull);
        final blob = Uint8List.fromList([0xff]);
        for (final (column, value) in [
          ('before_bytes', 'text instead of a blob'),
          ('before_mode', 420.5),
          ('before_mode', 512),
          ('external_change', 2),
          ('before_name', blob),
          ('path', blob),
          ('before_version', 'missing'),
          ('attempt_id', 'orphaned attempt'),
          ('stage_intent', 'not a staged path'),
        ]) {
          expect(
            () => db.execute(
              'UPDATE turn_file_backup SET $column = ? WHERE path = ?',
              [value, empty],
            ),
            throwsA(
              isA<SqliteException>().having(
                (error) => error.extendedResultCode,
                'extended error code',
                SqlExtendedError.SQLITE_CONSTRAINT_CHECK,
              ),
            ),
            reason: column,
          );
        }
      } finally {
        db.close();
      }
      await fixture.reopen();
      final restored = await fixture.stage(['portable']);
      expect(restored.restored, unorderedEquals([empty, created]));
      expect(await fixture.file(empty).readAsBytes(), isEmpty);
      expect(await fixture.file(created).exists(), isFalse);
    },
  );

  for (final (kind, sql) in [
    ('portable', _portableV1Sql),
    ('STRICT', _previousJournalSql),
  ]) {
    test(
      'upgrade a populated $kind v1 journal and restore its recorded effect',
      () async {
        const path = 'legacy.md';
        final legacy = await _Fixture.create();
        addTearDown(legacy.dispose);
        final file = legacy.file(path);
        await file.writeAsString('prior version');
        final before = await legacy.writer.capture(path);
        await file.writeAsString('later version');
        final after = await legacy.writer.capture(path);
        final db = sqlite3.open(legacy.journalPath);
        try {
          db.execute(sql);
          db.execute(
            'INSERT INTO turn_file_backup (session_id, turn_id, path_key, path, '
            'before_version, before_bytes, before_mode, before_name, after_version) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              _session,
              'previous',
              path,
              path,
              before.version,
              before.bytes,
              before.mode,
              before.name,
              after.version,
            ],
          );
          db.userVersion = 1;
        } finally {
          db.close();
        }
        await legacy.reopen();
        final upgraded = sqlite3.open(legacy.journalPath);
        try {
          expect(upgraded.userVersion, 2);
          expect(
            upgraded
                .select('SELECT external_change FROM turn_file_backup')
                .single['external_change'],
            0,
          );
          if (kind == 'STRICT') {
            expect(
              upgraded
                  .select(
                    "SELECT sql FROM sqlite_schema WHERE name = 'turn_file_backup'",
                  )
                  .single['sql'],
              contains(') STRICT'),
            );
          }
        } finally {
          upgraded.close();
        }
        await legacy.reopen();
        final recovered = await legacy.stage(['previous']);
        expect(recovered.restored, [path]);
        expect(await file.readAsString(), 'prior version');
        expect((await legacy.journal.clear(_session)).restored, [path]);
        expect(await file.readAsString(), 'later version');
      },
      skip: kind == 'STRICT' && sqlite3.version.versionNumber < 3037000
          ? 'This engine could never have created a STRICT v1 journal'
          : false,
    );
  }

  test('an outside edit allows later writes but prevents same-turn recall after restart', () async {
    const path = 'shared.md';
    final file = fixture.file(path);
    await file.writeAsString('before');
    await fixture.write('t1', path, utf8.encode('first'));
    await file.writeAsString('outside edit');
    await fixture.write(
      't1',
      path,
      utf8.encode('outside edit plus agent text'),
      recallable: false,
    );
    await fixture.write('t1', path, utf8.encode('final'), recallable: false);
    await fixture.write('t1', 'safe.md', utf8.encode('safe'));
    expect(await file.readAsString(), 'final');
    await fixture.reopen();
    final report = await fixture.stage(['t1']);
    expect(report.failures, {path: AppErrorCode.fileChangedExternally});
    expect(report.restored, ['safe.md']);
    expect(await fixture.file('safe.md').exists(), isFalse);
    expect(await file.readAsString(), 'final');
  });

  test('stage and clear after reopen preserve exact markup, empty files and absence', () async {
    const original = [0xef, 0xbb, 0xbf, 0x41, 0x0d, 0x0a, 0x42, 0x0a, 0x43];
    await fixture.file('before.md').writeAsBytes(original);
    await fixture.file('empty.md').create();
    await fixture.file('other.md').writeAsString('outside the turn');
    await Future.wait([
      fixture.write('t1', 'before.md', utf8.encode('replacement')),
      fixture.write('t1', 'empty.md', utf8.encode('filled')),
      fixture.write('t1', 'new.md', const []),
    ]);
    await fixture.reopen();

    final staged = await fixture.stage(['t1']);
    expect(staged.complete, isTrue, reason: staged.failures.toString());
    expect(
      staged.restored,
      unorderedEquals(['before.md', 'empty.md', 'new.md']),
    );
    expect(await fixture.file('before.md').readAsBytes(), original);
    expect(await fixture.file('empty.md').readAsBytes(), isEmpty);
    expect(await fixture.file('new.md').exists(), isFalse);
    expect(await fixture.file('other.md').readAsString(), 'outside the turn');

    await fixture.reopen();
    final cleared = await fixture.journal.clear(_session);
    expect(cleared.complete, isTrue, reason: cleared.failures.toString());
    expect(await fixture.file('before.md').readAsString(), 'replacement');
    expect(await fixture.file('empty.md').readAsString(), 'filled');
    expect(await fixture.file('new.md').readAsBytes(), isEmpty);
  });

  test(
    'repeated writes and consecutive stages retain each correct origin',
    () async {
      final file = fixture.file('note.md');
      await file.writeAsString('base');
      await fixture.write('t1', 'note.md', utf8.encode('intermediate'));
      await fixture.write('t1', 'note.md', utf8.encode('first'));
      await fixture.write('t2', 'note.md', utf8.encode('second'));
      expect((await fixture.stage(['t2'])).complete, isTrue);
      expect(await file.readAsString(), 'first');
      final retry = await fixture.stage(['t2']);
      expect(retry.unchanged, ['note.md']);
      expect(retry.complete, isTrue);
      await fixture.reopen();
      final extended = await fixture.stage(['t1', 't2']);
      expect(extended.complete, isTrue, reason: extended.failures.toString());
      expect(await file.readAsString(), 'base');
      expect((await fixture.stage(['t2'])).complete, isTrue);
      expect(await file.readAsString(), 'first');

      final cleared = await fixture.journal.clear(_session);
      expect(cleared.complete, isTrue, reason: cleared.failures.toString());
      expect(await file.readAsString(), 'second');
      expect((await fixture.stage(['t2'])).complete, isTrue);
      fixture.journal.commit(_session);
      await fixture.reopen();
      expect((await fixture.journal.clear(_session)).unchanged, isEmpty);
      expect(await file.readAsString(), 'first');
      expect((await fixture.stage(['t1'])).complete, isTrue);
      expect(await file.readAsString(), 'base');
    },
  );

  test(
    'reopen protects the move destination after unacknowledged source deletion',
    () async {
      await fixture.file('a.md').writeAsString('source');
      await fixture.write('t1', 'b.md', utf8.encode('moved'));
      final original = await fixture.writer.capture('a.md');
      final attempt = await fixture.journal.begin(
        sessionId: _session,
        turnId: 't1',
        originals: {'a.md': original},
        movedTo: 'b.md',
      );
      await fixture.physicalWrite(
        (attempt: attempt, original: original),
        'a.md',
        null,
      );
      await fixture.reopen();
      final report = await fixture.stage(['t1']);
      expect(report.failures.keys, unorderedEquals(['a.md', 'b.md']));
      expect(await fixture.file('b.md').readAsString(), 'moved');
    },
  );

  test('restore exact move endpoints, not a source left untouched after partial failure', () async {
    final source = fixture.file('source.md'),
        target = fixture.file('target.md');
    await source.writeAsString('source');
    await target.writeAsString('prior target');
    await fixture.write('t1', 'target.md', await source.readAsBytes());
    final refused = await fixture.begin('t1', 'source.md');
    await refused.attempt.finish(); // Source was never physically removed.
    await fixture.reopen();
    expect((await fixture.stage(['t1'])).restored, ['target.md']);
    expect(await source.readAsString(), 'source');
    expect(await target.readAsString(), 'prior target');
    expect((await fixture.journal.clear(_session)).complete, isTrue);

    await fixture.write('t2', 'new-target.md', await source.readAsBytes());
    await fixture.remove('t2', 'source.md');
    expect(await source.exists(), isFalse);
    await fixture.reopen();
    final moved = await fixture.stage(['t2']);
    expect(moved.restored, unorderedEquals(['source.md', 'new-target.md']));
    expect(await source.readAsString(), 'source');
    expect(await fixture.file('new-target.md').exists(), isFalse);
  });

  test('dirty and revoked paths can be retried; a same-byte new file still conflicts', () async {
    for (final path in ['safe.md', 'dirty.md', 'denied.md']) {
      await fixture.file(path).writeAsString('before');
      await fixture.write('t1', path, utf8.encode('after'));
    }
    final replaced = fixture.file('created.md');
    await fixture.write('t1', 'created.md', utf8.encode('agent bytes'));
    await fixture.file('external.tmp').writeAsString('agent bytes');
    await fixture.file('external.tmp').rename(replaced.path);
    fixture.unsaved.add('dirty.md');
    fixture.denied.add('denied.md');
    await fixture.reopen();

    final partial = await fixture.stage(['t1']);
    expect(partial.restored, ['safe.md']);
    expect(partial.failures, {
      'dirty.md': AppErrorCode.unsavedDocuments,
      'denied.md': AppErrorCode.invalidPath,
      'created.md': AppErrorCode.fileChangedExternally,
    });
    expect(await replaced.readAsString(), 'agent bytes');
    expect(await fixture.file('dirty.md').readAsString(), 'after');
    expect(await fixture.file('denied.md').readAsString(), 'after');
    expect(await fixture.file('safe.md').readAsString(), 'before');

    fixture.unsaved.clear();
    fixture.denied.clear();
    final retry = await fixture.stage(['t1']);
    expect(retry.restored, unorderedEquals(['dirty.md', 'denied.md']));
    expect(retry.failures.keys, ['created.md']);
    await fixture.file('safe.md').writeAsString('current user edit');
    final cleared = await fixture.journal.clear(_session);
    expect(cleared.failures, {'safe.md': AppErrorCode.fileChangedExternally});
    expect(await fixture.file('safe.md').readAsString(), 'current user edit');
    expect(await fixture.file('dirty.md').readAsString(), 'after');
  });

  test(
    'outside edit after prepare stops dispatch and is not guessed on reopen',
    () async {
      final file = fixture.file('note.md');
      await file.writeAsString('original');
      final prepared = await fixture.begin('t1', 'note.md');
      await file.writeAsString('manual external update');
      await expectLater(
        fixture.physicalWrite(prepared, 'note.md', utf8.encode('agent intent')),
        throwsA(_appError(AppErrorCode.fileChangedExternally)),
      );
      expect(await prepared.attempt.finish(), isTrue);
      await fixture.reopen();
      final result = await fixture.stage(['t1']);
      expect(result.restored, isEmpty);
      expect(result.failures, isEmpty);
      expect(await file.readAsString(), 'manual external update');
    },
  );

  test(
    'an edit between dispatch and receipt is not attributed to AI on restart',
    () async {
      final file = fixture.file('note.md');
      await file.writeAsString('before');
      final prepared = await fixture.begin('t1', 'note.md');
      final bytes = utf8.encode('agent');
      await fixture.physicalWrite(prepared, 'note.md', bytes);
      final identity = fixture.writer.landedIdentity('note.md');
      await file.writeAsString('outside');
      expect(
        await prepared.attempt.recordApplied(
          'note.md',
          expected: OpencodeTurnFileResult.bytes(bytes, identity: identity),
        ),
        isFalse,
      );
      expect(await prepared.attempt.finish(), isFalse);
      await fixture.reopen();
      final evidence = await fixture.journal.assessRestart(
        sessionId: _session,
        turnId: 't1',
      );
      expect(evidence.confirmed, isEmpty);
      expect(evidence.ambiguous, ['note.md']);
      expect((await fixture.stage(['t1'])).failures, {
        'note.md': AppErrorCode.fileChangedExternally,
      });
      expect(await file.readAsString(), 'outside');
    },
  );

  test('reopen distinguishes recorded effects from filesystem writes missing a receipt', () async {
    await fixture.file('confirmed.md').writeAsString('before');
    final confirmed = await fixture.begin('t1', 'confirmed.md');
    final bytes = utf8.encode('new data');
    await fixture.physicalWrite(confirmed, 'confirmed.md', bytes);
    await confirmed.attempt.recordApplied(
      'confirmed.md',
      expected: OpencodeTurnFileResult.bytes(
        bytes,
        identity: fixture.writer.landedIdentity('confirmed.md'),
      ),
    );
    final unknown = await fixture.begin('t1', 'unknown.md');
    await fixture.physicalWrite(unknown, 'unknown.md', bytes);
    await fixture.reopen(); // The second attempt did not publish a result.

    final evidence = await fixture.journal.assessRestart(
      sessionId: _session,
      turnId: 't1',
    );
    expect(evidence.confirmed, ['confirmed.md']);
    expect(evidence.ambiguous, ['unknown.md']);
    expect(evidence.unchanged, isEmpty);
    final staged = await fixture.stage(['t1']);
    expect(staged.restored, ['confirmed.md']);
    expect(staged.failures, {'unknown.md': AppErrorCode.fileChangedExternally});
    expect(await fixture.file('confirmed.md').readAsString(), 'before');
    expect(await fixture.file('unknown.md').readAsString(), 'new data');
  });

  test(
    'prepared journal storage cannot overlap the selected workspace',
    () async {
      await expectLater(
        OpencodeTurnFileBackup.open(
          workspace: fixture.workspace,
          privateDirectory: fixture.workspace.root,
        ),
        throwsA(_appError(AppErrorCode.invalidPath)),
      );
    },
  );
  test(
    'only the exact durable commit intent retires a staged recovery',
    () async {
      final file = fixture.file('note.md');
      await file.writeAsString('before');
      await fixture.write('t1', 'note.md', utf8.encode('after'));
      final first = await fixture.journal.stage(
        sessionId: _session,
        turnIds: ['t1'],
        intentId: 'staged-a',
      );
      expect(first.restored, ['note.md']);
      await fixture.reopen();
      fixture.journal.commit(_session, intentId: 'unrelated');
      expect((await fixture.journal.clear(_session)).restored, ['note.md']);
      expect(await file.readAsString(), 'after');

      final next = await fixture.journal.stage(
        sessionId: _session,
        turnIds: ['t1'],
        intentId: 'staged-b',
      );
      expect(next.restored, ['note.md']);
      await fixture.reopen();
      fixture.journal.commit(_session, intentId: 'staged-b');
      expect((await fixture.journal.clear(_session)).restored, isEmpty);
      expect(await file.readAsString(), 'before');
    },
  );

  test(
    'matching commit cannot erase an ambiguous interrupted restoration',
    () async {
      final file = fixture.file('note.md');
      await file.writeAsString('before');
      await fixture.write('t1', 'note.md', utf8.encode('after'));
      final crashy = await OpencodeTurnFileBackup.open(
        workspace: DocumentStore(
          fixture.workspace.root,
          WorkspaceQueue(),
          replace: (temporary, target) async {
            await temporary.rename(target.path);
            throw FileSystemException('result lost after replacement');
          },
        ),
        privateDirectory: fixture.privateDirectory,
      );
      addTearDown(crashy.close);
      final result = await crashy.stage(
        sessionId: _session,
        turnIds: ['t1'],
        intentId: 'uncertain',
      );
      expect(result.failures, {'note.md': AppErrorCode.storageFailed});
      expect(await file.readAsString(), 'before');
      await fixture.reopen();
      fixture.journal.commit(_session, intentId: 'uncertain');
      final cleared = await fixture.journal.clear(_session);
      expect(cleared.failures, {'note.md': AppErrorCode.fileChangedExternally});
      expect(await file.readAsString(), 'before');
    },
  );
  test('isolated native Git worktree recovers files without touching Index or HEAD', () async {
    final repo = RepositoryService(fixture.workspace);
    await repo.execute(RepositoryCommand.init);
    const path = 'note.md';
    final file = fixture.file(path);
    await file.writeAsString('HEAD content');
    await repo.execute(RepositoryCommand.stage, path: path);
    await repo.execute(
      RepositoryCommand.commit,
      name: 'Fixture',
      email: 'fixture@example.invalid',
      message: 'initial fixture',
    );
    await file.writeAsString('staged content');
    await repo.execute(RepositoryCommand.stage, path: path);
    final index = await fixture.file('.git/index').readAsBytes();
    final head = await fixture.file('.git/HEAD').readAsBytes();
    await file.writeAsString('worktree before');
    await fixture.write('t1', path, utf8.encode('agent result'));
    await fixture.reopen();
    final reverted = await fixture.stage(['t1']);
    expect(reverted.restored, [path]);
    expect(await file.readAsString(), 'worktree before');
    expect(await fixture.file('.git/index').readAsBytes(), index);
    expect(await fixture.file('.git/HEAD').readAsBytes(), head);
  });
  test(
    'reopen restores deleted executable mode and preserves private files',
    () async {
      final executable = fixture.file('run.sh');
      final private = fixture.file('private.md');
      await executable.writeAsString('local fixture');
      await private.writeAsString('before');
      const executableMode = 489; // 0751
      const privateMode = 384; // 0600
      setWorkspaceFileMode(executable.path, executableMode);
      setWorkspaceFileMode(private.path, privateMode);

      await fixture.remove('t1', 'run.sh');
      await fixture.write('t1', 'private.md', utf8.encode('after'));
      expect((await private.stat()).mode & 511, privateMode);
      await fixture.reopen();
      final restored = await fixture.stage(['t1']);
      expect(restored.restored, unorderedEquals(['run.sh', 'private.md']));
      expect(await executable.readAsString(), 'local fixture');
      expect((await executable.stat()).mode & 511, executableMode);
      expect(await private.readAsString(), 'before');
      expect((await private.stat()).mode & 511, privateMode);

      await fixture.reopen();
      final cleared = await fixture.journal.clear(_session);
      expect(cleared.restored, unorderedEquals(['run.sh', 'private.md']));
      expect(await executable.exists(), isFalse);
      expect(await private.readAsString(), 'after');
      expect((await private.stat()).mode & 511, privateMode);
    },
    skip: Platform.isWindows
        ? 'POSIX permission bits are not Windows ACLs'
        : false,
  );

  test(
    'equal bytes with changed permission bits are a real reversible effect',
    () async {
      const path = 'mode-only.md';
      final file = fixture.file(path);
      final bytes = utf8.encode('same content');
      const before = 416; // 0640
      const after = 384; // 0600
      await file.writeAsBytes(bytes);
      setWorkspaceFileMode(file.path, before);
      final mutation = await fixture.begin('t1', path);
      await fixture.workspace.replaceWorkspaceBytes(
        path,
        bytes,
        createParents: false,
        existed: true,
        mode: after,
        check: () => fixture.writer.validate(path, mutation.original),
        dispatch: () => mutation.attempt.markDispatched(path),
        applied: () => mutation.attempt.recordApplied(
          path,
          expected: OpencodeTurnFileResult.bytes(
            bytes,
            identity: fixture.writer.landedIdentity(path),
          ),
        ),
      );
      await mutation.attempt.finish();
      expect((await file.stat()).mode & 511, after);
      await fixture.reopen();

      expect((await fixture.stage(['t1'])).restored, [path]);
      expect(await file.readAsBytes(), bytes);
      expect((await file.stat()).mode & 511, before);
      expect((await fixture.journal.clear(_session)).restored, [path]);
      expect(await file.readAsBytes(), bytes);
      expect((await file.stat()).mode & 511, after);
    },
    skip: Platform.isWindows
        ? 'POSIX permission bits are not Windows ACLs'
        : false,
  );
  test(
    'case-distinct source and target are separate on Linux',
    () async {
      const source = 'readme.md';
      const target = 'README.md';
      await fixture.file(source).writeAsString('before');
      await fixture.write('t1', target, utf8.encode('after'));
      await fixture.remove('t1', source);
      await fixture.reopen();

      final staged = await fixture.stage(['t1']);
      expect(staged.restored, unorderedEquals([source, target]));
      expect(await fixture.file(source).readAsString(), 'before');
      expect(await fixture.file(target).exists(), isFalse);
      final cleared = await fixture.journal.clear(_session);
      expect(cleared.restored, unorderedEquals([source, target]));
      expect(await fixture.file(source).exists(), isFalse);
      expect(await fixture.file(target).readAsString(), 'after');
    },
    skip: !Platform.isLinux
        ? 'Runs against a real case-sensitive Linux worktree'
        : false,
  );

  test(
    'Windows case-only file move restores actual leaf spelling after reopen',
    () async {
      const source = 'readme.md';
      const target = 'README.md';
      await fixture.file(source).writeAsString('before');
      expect(
        await FileSystemEntity.identical(
          fixture.file(source).path,
          fixture.file(target).path,
        ),
        isTrue,
      );
      final bytes = utf8.encode('after');
      await fixture.write('t1', source, bytes);
      final original = await fixture.writer.capture(source);
      final rename = await fixture.journal.begin(
        sessionId: _session,
        turnId: 't1',
        originals: {source: original, target: original},
      );
      await fixture.workspace.renameWorkspaceFileCase(
        source,
        target,
        check: () => fixture.writer.validate(source, original),
        dispatch: () => rename.markDispatched(source),
        applied: () => rename.recordApplied(
          target,
          expected: OpencodeTurnFileResult.bytes(
            bytes,
            identity: fixture.writer.landedIdentity(target),
            basename: target,
          ),
        ),
      );
      await rename.finish();
      Future<List<String>> actualNames() => fixture.workspace.root
          .list(followLinks: false)
          .map((entry) => p.basename(entry.path))
          .toList();

      expect(await actualNames(), [target]);
      await fixture.reopen();
      final staged = await fixture.stage(['t1']);
      expect(staged.restored, [source], reason: staged.failures.toString());
      expect(await actualNames(), [source]);
      expect(await fixture.file(source).readAsString(), 'before');

      await fixture.reopen();
      final cleared = await fixture.journal.clear(_session);
      expect(cleared.restored, [source], reason: cleared.failures.toString());
      expect(await actualNames(), [target]);
      expect(await fixture.file(target).readAsString(), 'after');
    },
    skip: !Platform.isWindows
        ? 'Needs the real Windows case-folding filesystem'
        : false,
  );
}
