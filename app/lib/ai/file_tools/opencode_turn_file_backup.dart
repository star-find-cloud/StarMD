// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// session/revert.ts and session/runner/step.ts; the StarMD backend persists
// exact file bytes, not snapshots of the repository or its Git metadata.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../../core/errors/app_error.dart';
import '../../files/document_backups.dart';
import '../../files/document_store.dart';
import 'workspace_file_identity.dart';
import 'workspace_file_image.dart';

typedef OpencodeTurnFileLock = Future<T> Function<T>(
  Iterable<String> paths,
  Future<T> Function() action,
);

/// Expected result reported by the writer only after a physical action
/// succeeded. The journal independently reads actual contents and identity.
final class OpencodeTurnFileResult {
  OpencodeTurnFileResult.bytes(
    List<int> bytes, {
    required this.identity,
    this.basename,
  }) : _digest = sha256.convert(bytes).toString();

  const OpencodeTurnFileResult.missing()
    : _digest = null,
      basename = null,
      identity = null;

  const OpencodeTurnFileResult.directory(this.identity)
    : _digest = _directory,
      basename = null;

  final String? _digest;
  final String? identity;

  bool matches(WorkspaceFileImage actual) {
    if (_digest != actual.digest) return false;
    if (_digest == null) return actual.version == _missing;
    return actual.matchesIdentity(identity);
  }

  /// Exact leaf spelling expected after a checked physical case-only rename.
  final String? basename;
}

final class OpencodeTurnFileReport {
  OpencodeTurnFileReport._(
    List<String> restored,
    List<String> unchanged,
    Map<String, AppErrorCode> failures,
  ) : restored = List.unmodifiable(restored),
      unchanged = List.unmodifiable(unchanged),
      failures = Map.unmodifiable(failures);

  final List<String> restored, unchanged;
  final Map<String, AppErrorCode> failures;
  bool get complete => failures.isEmpty;
}

/// Recall journal handle for one tool call. It only keeps recall evidence:
/// the writer owns authorization, concurrency checks, the physical effect and
/// whether that effect succeeded. Recording never reports a landed write as
/// failed; it only answers whether the change remains safely recallable.
final class OpencodeTurnFileMutation {
  OpencodeTurnFileMutation._(
    this._owner,
    this._session,
    this._turn,
    this._id,
    this._paths,
    this._unsafe,
    this._protectedTarget,
  );

  final OpencodeTurnFileBackup _owner;
  final String _session, _turn, _id;
  final Map<String, String> _paths;
  final Set<String> _unsafe;
  final String? _protectedTarget;
  final _dispatched = <String>{};

  // Only undo the temporary protection this attempt actually installed.
  // A pre-existing conflict on the target must survive a successful move.
  void _releaseTarget() {
    if (_protectedTarget == null) return;
    _owner._write(
      'UPDATE turn_file_backup SET external_change = 0 '
      'WHERE session_id = ? AND turn_id = ? AND path_key = ?',
      [_session, _turn, _protectedTarget],
    );
  }

  /// The writer calls this immediately before a physical action that may
  /// change [path]. Attempts never marked here are known to be untouched.
  void markDispatched(String path) => _dispatched.add(_key(_path(path)));

  /// Journal both sides of a physical rename together. A directory rename
  /// changes every listed entry in the same native operation. Returns false
  /// when the result cannot be confirmed as this call's own move; recall then
  /// keeps the current files and reports a conflict for those paths.
  Future<bool> recordMoves(Map<String, String> moves) async {
    final actual = <String, (WorkspaceFileImage?, bool)>{};
    for (final entry in moves.entries) {
      final from = entry.key, to = entry.value;
      // Reverting only the destination would discard the user's intervening
      // edits that travelled with a source we can no longer restore.
      if (_unsafe.contains(_key(from))) _unsafe.add(_key(to));
      Object? before;
      try {
        before = _owner._row(_session, _turn, _path(from))?['attempt_version'];
      } on AppError {
        before = null;
      }
      final after = await _actual(to);
      final moved =
          before is String &&
          before != _missing &&
          WorkspaceFileImage.reliableVersion(before) &&
          after != null &&
          after.version != _missing &&
          _sameEntry(before, after.version) &&
          (after.name == null || p.posix.basename(to) == after.name);
      actual[to] = (after, moved);
      if (_key(from) != _key(to)) {
        final removed = await _actual(from);
        actual[from] = (removed, removed?.version == _missing);
      }
    }
    var complete = true;
    try {
      _owner._transaction(() {
        for (final entry in actual.entries) {
          final (image, verified) = entry.value;
          if (!_record(entry.key, image, verified: verified)) complete = false;
        }
      });
    } on AppError {
      return false;
    }
    return complete;
  }

  static bool _sameEntry(String before, String after) {
    try {
      return _entry(before) == _entry(after);
    } on AppError {
      return false;
    }
  }

  Future<WorkspaceFileImage?> _actual(String path) async {
    try {
      return await _owner._capture(_path(path), checkAuthority: false);
    } on AppError {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  static String _entry(String version) {
    final parts = version.split('|');
    if (parts.length != 4) throw _storage;
    final identity = version.startsWith(_directoryPrefix)
        ? parts.first
        : workspaceFileEntryId(parts.first);
    return '$identity|${parts[1]}|${parts[2]}';
  }

  /// Record the actual state after the writer's physical effect landed.
  /// Never throws: returns true only when the recorded state is exactly the
  /// writer's expected result. Otherwise the path is marked so that recall
  /// keeps the current file and reports a conflict instead of guessing.
  Future<bool> recordApplied(
    String path, {
    required OpencodeTurnFileResult expected,
  }) async {
    final actual = await _actual(path);
    final verified =
        actual != null &&
        expected.matches(actual) &&
        (expected.basename == null ||
            expected.basename == (actual.name ?? p.posix.basename(path)));
    try {
      return _owner._transactionResult<bool>(
        () => _record(path, actual, verified: verified),
      );
    } on AppError {
      return false;
    }
  }

  /// Never attribute an intervening external edit to this write on restart.
  bool _record(
    String path,
    WorkspaceFileImage? actual, {
    required bool verified,
  }) {
    final key = _key(path);
    if (actual == null || !verified) {
      _owner._write(
        'UPDATE turn_file_backup SET external_change = 1 WHERE session_id = ? '
        'AND turn_id = ? AND path_key = ? AND attempt_id = ?',
        [_session, _turn, key, _id],
      );
      return false;
    }
    final safe = !_unsafe.contains(key);
    _owner._write(
      'UPDATE turn_file_backup SET after_version = ?, attempt_version = NULL, '
      'attempt_id = NULL, external_change = MAX(external_change, ?) '
      'WHERE session_id = ? AND turn_id = ? AND path_key = ? AND attempt_id = ?',
      [actual.version, safe ? 0 : 1, _session, _turn, key, _id],
    );
    final confirmed = _owner._db.updatedRows == 1 && safe;
    if (confirmed) _releaseTarget();
    return confirmed;
  }

  /// Retire attempts the writer never dispatched, and dispatched attempts
  /// whose path is provably unchanged. An uncertain effect remains visible to
  /// recovery after process loss or an I/O error; it is never inferred from
  /// the proposed contents alone. Never throws, so it cannot turn a landed
  /// write into a reported failure; returns false if cleanup was incomplete.
  Future<bool> finish() async {
    var complete = true;
    for (final path in _paths.values) {
      try {
        final row = _owner._row(_session, _turn, path);
        if (row?['attempt_id'] != _id) continue;
        if (_dispatched.contains(_key(path))) {
          final current = await _actual(path);
          if (current?.version != row!['attempt_version']) {
            complete = false;
            continue;
          }
        }
        _owner._transaction(() {
          _owner._write(
            'UPDATE turn_file_backup SET attempt_version = NULL, '
            'attempt_id = NULL WHERE session_id = ? AND turn_id = ? '
            'AND path_key = ? AND attempt_id = ?',
            [_session, _turn, _key(path), _id],
          );
          if (_owner._db.updatedRows == 1) _releaseTarget();
          // A row that never recorded an effect or an outside change holds
          // no recall evidence. Marked rows stay so recall reports them.
          _owner._write(
            'DELETE FROM turn_file_backup WHERE session_id = ? AND turn_id = ? '
            'AND path_key = ? AND after_version IS NULL AND attempt_id IS NULL '
            'AND external_change = 0',
            [_session, _turn, _key(path)],
          );
        });
      } on AppError {
        complete = false;
      }
    }
    return complete;
  }

  String _path(String path) => _paths[_key(path)] ?? (throw _invalid);
}

/// One private journal per workspace. [sessionId] and [turnId] are ownership
/// keys from the session store, not tool arguments. The caller holds the
/// mutation lock from [begin] through physical effects and their recording.
/// The journal neither notifies the workspace of tool effects nor decides
/// whether a write succeeded; the writer does both.
final class OpencodeTurnFileBackup {
  OpencodeTurnFileBackup._(
    this._workspace,
    this._db,
    this._hasUnsavedChanges,
    this._canAccess,
    this._withPaths,
  );

  final DocumentStore _workspace;
  final Database _db;
  final bool Function(String)? _hasUnsavedChanges, _canAccess;
  final OpencodeTurnFileLock? _withPaths;

  /// Use the app's backups owner, or pass a directory that the owner of the
  /// test/host has already prepared as private storage. It cannot overlap the
  /// workspace and its canonical location must not follow any links.
  static Future<OpencodeTurnFileBackup> open({
    required DocumentStore workspace,
    DocumentBackups? backups,
    Directory? privateDirectory,
    bool Function(String)? hasUnsavedChanges,
    bool Function(String)? canAccess,
    OpencodeTurnFileLock? withPaths,
  }) async {
    if ((backups == null) == (privateDirectory == null)) throw _invalid;
    await workspace.inspectWorkspacePath('');
    final root = workspace.root.absolute.path;
    final location =
        (privateDirectory ?? await backups!.turnRecoveryDirectory(root))
            .absolute;
    if (await FileSystemEntity.type(location.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(location.path, await location.resolveSymbolicLinks()) ||
        p.equals(location.path, root) ||
        p.isWithin(location.path, root) ||
        p.isWithin(root, location.path)) {
      throw _invalid;
    }
    final database = File(p.join(location.path, 'turn-file-recovery.sqlite3'));
    final schema = await rootBundle.loadString(
      'assets/opencode_session/turn_file_backup.sql',
    );
    // The directory is app-private. Refuse symbolic links for SQLite's file
    // and sibling files before giving the path to the native driver.
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final kind = await FileSystemEntity.type(
        database.path + suffix,
        followLinks: false,
      );
      if (kind != FileSystemEntityType.notFound &&
          kind != FileSystemEntityType.file) {
        throw _invalid;
      }
    }
    Database? db;
    try {
      final connection = db = sqlite3.open(database.path);
      final journal = OpencodeTurnFileBackup._(
        workspace,
        connection,
        hasUnsavedChanges,
        canAccess,
        withPaths,
      );
      if (connection.userVersion != _schemaVersion) {
        journal._transaction(() {
          switch (connection.userVersion) {
            case 0
                when connection
                    .select('SELECT name FROM sqlite_schema')
                    .isEmpty:
              connection.execute(schema);
            case 1:
              connection.execute(_upgradeToVersion2);
            default:
              // Unknown or newer journals are never written by this build.
              throw _storage;
          }
          connection.userVersion = _schemaVersion;
        });
      }
      return journal;
    } on SqliteException {
      db?.close();
      throw _storage;
    } catch (_) {
      db?.close();
      rethrow;
    }
  }

  void close() => _db.close();

  /// Save each path's original state before the writer's first change in
  /// this turn. Fails only if the original cannot be captured or stored, in
  /// which case the writer must not overwrite the file. Earlier recall
  /// records never refuse a write: an outside change since the last recorded
  /// state is marked so recall later keeps the current file and reports it.
  Future<OpencodeTurnFileMutation> begin({
    required String sessionId,
    required String turnId,
    required Map<String, WorkspaceFileImage> originals,
    String? movedTo,
  }) async {
    if (sessionId.isEmpty || turnId.isEmpty) throw _invalid;
    final canonical = <String, String>{};
    for (final path in originals.keys) {
      if (!DocumentStore.validRelativePath(path)) throw _invalid;
      canonical.putIfAbsent(_key(path), () => path);
    }
    final unsafe = <String>{};
    String? protectedTarget;
    final id = _operationId();
    _transaction(() {
      for (final path in canonical.values) {
        final image = originals[path]!;
        if (!image.reliable) unsafe.add(_key(path));
        final row = _row(sessionId, turnId, path);
        if (row == null) {
          _write(
            'INSERT INTO turn_file_backup (session_id, turn_id, path_key, path, '
            'before_version, before_bytes, before_mode, before_name, '
            'attempt_version, attempt_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              sessionId,
              turnId,
              _key(path),
              path,
              image.version,
              image.bytes,
              image.mode,
              image.name,
              image.version,
              id,
            ],
          );
          continue;
        }
        final previous =
            row['attempt_version'] ??
            row['after_version'] ??
            row['before_version'];
        if (previous != image.version || row['external_change'] != 0) {
          unsafe.add(_key(path));
        }
        _write(
          'UPDATE turn_file_backup SET attempt_version = ?, attempt_id = ?, '
          'external_change = MAX(external_change, ?) '
          'WHERE session_id = ? AND turn_id = ? AND path_key = ?',
          [
            image.version,
            id,
            previous == image.version ? 0 : 1,
            sessionId,
            turnId,
            _key(path),
          ],
        );
      }
      // Patch moves write the target first. Until source deletion is known
      // to be safe (or never happened), the target may be the only copy.
      if (movedTo != null) {
        _write(
          'UPDATE turn_file_backup SET external_change = 1 '
          'WHERE session_id = ? AND turn_id = ? AND path_key = ? '
          'AND external_change = 0 AND attempt_id IS NULL',
          [sessionId, turnId, _key(movedTo)],
        );
        if (_db.updatedRows == 1) protectedTarget = _key(movedTo);
      }
    });
    return OpencodeTurnFileMutation._(
      this,
      sessionId,
      turnId,
      id,
      canonical,
      unsafe,
      protectedTarget,
    );
  }

  /// Reads existing journal evidence only. A matching fingerprint confirms
  /// a recorded after-state, never an interrupted call's overall success.
  Future<
    ({List<String> confirmed, List<String> unchanged, List<String> ambiguous})
  >
  assessRestart({
    required String sessionId,
    required String turnId,
    bool Function(String relative)? allowed,
  }) async {
    final confirmed = <String>[],
        unchanged = <String>[],
        ambiguous = <String>[];
    final paths = _rows(sessionId, turnId)
        .map((row) => row['path'] as String)
        .where((path) => allowed?.call(path) ?? true)
        .toList();
    Future<void> assess() async {
      for (final path in paths) {
        if (allowed?.call(path) == false) continue;
        final row = _row(sessionId, turnId, path);
        if (row == null) continue;
        try {
          final version = (await _capture(path)).version;
          if (allowed?.call(path) == false) continue;
          if (row['attempt_id'] == null && version == row['after_version']) {
            confirmed.add(path);
          } else if (version ==
              (row['attempt_version'] ?? row['before_version'])) {
            unchanged.add(path);
          } else {
            ambiguous.add(path);
          }
        } on AppError {
          if (allowed?.call(path) != false) ambiguous.add(path);
        } on FileSystemException {
          if (allowed?.call(path) != false) ambiguous.add(path);
        }
      }
    }

    final lock = _withPaths;
    await (lock == null ? assess() : lock(paths, assess));
    List<String> visible(List<String> paths) =>
        paths.where((path) => allowed?.call(path) ?? true).toList();
    return (
      confirmed: visible(confirmed),
      unchanged: visible(unchanged),
      ambiguous: visible(ambiguous),
    );
  }

  /// Take the full turn suffix in oldest-first message order, not just
  /// the newly added turn. A narrower stage restores paths no longer in it.
  Future<OpencodeTurnFileReport> stage({
    required String sessionId,
    required List<String> turnIds,
    String? intentId,
  }) async {
    if (sessionId.isEmpty ||
        intentId == '' ||
        turnIds.any((turn) => turn.isEmpty)) {
      throw _invalid;
    }
    final rows = <String, List<Row>>{};
    for (final turn in turnIds.toSet()) {
      for (final row in _rows(sessionId, turn)) {
        rows.putIfAbsent(row['path_key'] as String, () => []).add(row);
      }
    }
    final staged = _staged(sessionId);
    return _recover(
      {
        for (final entry in staged.entries)
          entry.key: entry.value['path'] as String,
        for (final rows in rows.values)
          rows.first['path_key'] as String: rows.first['path'] as String,
      },
      (path) =>
          _stagePath(sessionId, path, rows[_key(path)] ?? const [], intentId),
      directions: {
        for (final entry in staged.entries)
          entry.key: _direction(
            entry.value['after_version'],
            entry.value['before_version'],
          ),
        for (final entry in rows.entries)
          entry.key: _direction(
            entry.value.last['after_version'],
            entry.value.first['before_version'],
          ),
      },
    );
  }

  Future<OpencodeTurnFileReport> clear(String sessionId) {
    final staged = _staged(sessionId);
    return _recover(
      {
        for (final entry in staged.entries)
          entry.key: entry.value['path'] as String,
      },
      (path) => _clearPath(sessionId, path),
      directions: {
        for (final entry in staged.entries)
          entry.key: _direction(
            entry.value['after_version'],
            entry.value['before_version'],
          ),
      },
    );
  }

  // Ancestors exist before restored files, and empty destinations are removed
  // only after their descendants. Unrelated file paths still run in parallel.
  static int _direction(Object? current, Object? desired) {
    if (desired is String && desired.startsWith(_directoryPrefix)) return -1;
    if (current is String && current.startsWith(_directoryPrefix)) return 1;
    return 0;
  }

  /// Accept only completed files, never ambiguous write attempts. When
  /// replaying a durable chat commit, supply the corresponding stage token.
  /// This does not touch the workspace or Git.
  void commit(String sessionId, {String? intentId}) => _write(
    "DELETE FROM turn_file_backup WHERE session_id = ? AND turn_id = '' "
    "AND attempt_id IS NULL AND (? IS NULL OR stage_intent = ?)",
    [sessionId, intentId, intentId],
  );

  Future<bool> _stagePath(
    String sessionId,
    String path,
    List<Row> turns,
    String? intentId,
  ) async {
    final previous = _row(sessionId, '', path);
    if (turns.isEmpty) return _clearPath(sessionId, path);
    final current = await _capture(path);
    final head = previous?['before_version'] ?? current.version;
    WorkspaceFileImage? desired;
    Object? latest;
    for (var i = 0; i < turns.length; i++) {
      final row = turns[i];
      // An outside edit or unconfirmed result inside this turn: restoring the
      // original would silently discard it, so keep the current file.
      if (row['external_change'] != 0) throw _conflict;
      final baseline = row['before_version'] as String;
      if (latest != null && latest != baseline) throw _conflict;
      final next = i + 1 == turns.length
          ? head
          : turns[i + 1]['before_version'];
      final pending = row['attempt_version'];
      if (pending != null && pending != next) throw _conflict;
      final applied = row['after_version'];
      if (applied != null && applied != baseline) {
        desired ??= _before(row);
      }
      latest = applied ?? baseline;
    }
    if (desired == null) return _clearPath(sessionId, path);
    if (latest != head) throw _conflict;
    return _restore(
      sessionId,
      path,
      current,
      desired,
      previous,
      intentId: intentId,
    );
  }

  Future<bool> _clearPath(String sessionId, String path) async {
    final staged = _row(sessionId, '', path);
    if (staged == null) return false;
    return _restore(
      sessionId,
      path,
      await _capture(path),
      _before(staged),
      staged,
      clearing: true,
    );
  }

  Future<bool> _restore(
    String sessionId,
    String path,
    WorkspaceFileImage current,
    WorkspaceFileImage desired,
    Row? staged, {
    bool clearing = false,
    String? intentId,
  }) async {
    final expected = staged?['after_version'] ?? staged?['before_version'];
    if (expected != null && current.version != expected) throw _conflict;
    final actualPath = _withName(path, current.name);
    final desiredPath = _withName(path, desired.name);
    if (_key(actualPath) != _key(desiredPath)) throw _invalid;
    void checkAliases() {
      _checkAuthority(actualPath);
      if (desiredPath != actualPath) _checkAuthority(desiredPath);
    }

    checkAliases();

    // Verify before applying and keep the original on disk *before* any
    // physical revert. Reopen after an ambiguous write reports the path and
    // leaves the evidence, instead of believing the intended result.
    final id = _operationId();
    _write(
      "INSERT INTO turn_file_backup (session_id, turn_id, path_key, path, "
      "before_version, before_bytes, before_mode, before_name, "
      "attempt_version, attempt_id, stage_intent) VALUES (?, '', ?, ?, ?, ?, ?, ?, ?, ?, ?) "
      "ON CONFLICT(session_id, turn_id, path_key) DO UPDATE SET "
      "attempt_version = excluded.attempt_version, attempt_id = excluded.attempt_id, "
      "stage_intent = COALESCE(excluded.stage_intent, turn_file_backup.stage_intent)",
      [
        sessionId,
        _key(path),
        path,
        current.version,
        current.bytes,
        current.mode,
        current.name,
        current.version,
        id,
        intentId,
      ],
    );

    var verifiedVersion = current.version;
    Future<void> verify() async {
      checkAliases();
      if ((await _capture(actualPath)).version != verifiedVersion ||
          _row(sessionId, '', path)?['attempt_id'] != id) {
        throw _conflict;
      }
    }

    // A content replacement installs a new entry. A case-only rename must
    // retain that entry, or the original one if no replacement was needed.
    var expectedEntry = current.entryId;
    final verifyEntry =
        desired.bytes != null && (!desired.directory || current.directory);
    Future<WorkspaceFileImage> restoredImage(
      String relative,
      String? name,
    ) async {
      final actual = await _capture(relative, checkAuthority: false);
      if (actual.digest != desired.digest ||
          actual.mode != desired.mode ||
          actual.name != name ||
          (verifyEntry && actual.entryId != expectedEntry)) {
        throw _conflict;
      }
      return actual;
    }

    Future<void> record() async {
      final actual = await restoredImage(desiredPath, desired.name);
      _transaction(() {
        if (_row(sessionId, '', path)?['attempt_id'] != id) throw _conflict;
        // Only a verified restoration can rebase an exact historical stamp
        // onto the fresh inode produced by our own restoration.
        if (desired.version != actual.version) {
          _write(
            'UPDATE turn_file_backup SET before_version = ? WHERE path_key = ? '
            'AND before_version = ?',
            [actual.version, _key(path), desired.version],
          );
          _write(
            'UPDATE turn_file_backup SET after_version = ? WHERE path_key = ? '
            'AND after_version = ?',
            [actual.version, _key(path), desired.version],
          );
        }
        if (clearing) {
          _write(
            "DELETE FROM turn_file_backup WHERE session_id = ? AND turn_id = '' "
            "AND path_key = ?",
            [sessionId, _key(path)],
          );
        } else {
          _write(
            "UPDATE turn_file_backup SET after_version = ?, attempt_version = NULL, "
            "attempt_id = NULL WHERE session_id = ? AND turn_id = '' AND path_key = ?",
            [actual.version, sessionId, _key(path)],
          );
        }
      });
    }

    final recase =
        current.name != null &&
        desired.name != null &&
        actualPath != desiredPath;
    final contentsChanged =
        current.digest != desired.digest || current.mode != desired.mode;
    if (current.directory || desired.directory) {
      if (current.directory && desired.version == _missing) {
        await _workspace.removeWorkspaceDirectory(
          actualPath,
          check: verify,
          dispatch: checkAliases,
          applied: record,
        );
        return true;
      }
      if (desired.directory && current.version == _missing) {
        await _workspace.createDirectory(
          desiredPath,
          check: verify,
          beforeWrite: checkAliases,
          applied: record,
          mode: desired.mode,
        );
        return true;
      }
      if (current.directory &&
          desired.directory &&
          recase &&
          current.mode == desired.mode) {
        await _workspace.moveDirectory(
          actualPath,
          desiredPath,
          const [],
          check: verify,
          beforeWrite: checkAliases,
          applied: record,
        );
        return true;
      }
      if (!contentsChanged && !recase) {
        await verify();
        await record();
        return false;
      }
      throw _conflict;
    }
    if (contentsChanged) {
      if (desired.bytes case final bytes?) {
        await _workspace.replaceWorkspaceBytes(
          current.bytes == null ? desiredPath : actualPath,
          bytes,
          createParents: false,
          existed: current.bytes != null,
          mode: desired.mode,
          check: verify,
          dispatch: checkAliases,
          prepared: (path) =>
              expectedEntry = workspaceFileEntryId(workspaceFileIdentity(path)),
          applied: recase
              ? () async {
                  // The bytes are already restored even if the separate
                  // same-file rename fails. Keep that exact intermediate
                  // version and retain the unsettled stage/clear intent.
                  final actual = await restoredImage(actualPath, current.name);
                  _write(
                    "UPDATE turn_file_backup SET after_version = ?, attempt_version = ? "
                    "WHERE session_id = ? AND turn_id = '' AND path_key = ? "
                    "AND attempt_id = ?",
                    [actual.version, actual.version, sessionId, _key(path), id],
                  );
                  if (_db.updatedRows != 1) throw _conflict;
                  verifiedVersion = actual.version;
                }
              : record,
        );
      } else {
        await _workspace.removeWorkspaceFile(
          actualPath,
          check: verify,
          dispatch: checkAliases,
          applied: record,
        );
      }
    }
    if (recase) {
      await _workspace.renameWorkspaceFileCase(
        actualPath,
        desiredPath,
        check: verify,
        dispatch: checkAliases,
        applied: record,
      );
    } else if (!contentsChanged) {
      await verify();
      await record();
    }
    return contentsChanged || recase;
  }

  Future<OpencodeTurnFileReport> _recover(
    Map<String, String> paths,
    Future<bool> Function(String) handle, {
    Map<String, int> directions = const {},
  }) async {
    Future<({String path, bool changed, AppErrorCode? failure})> apply(
      String path,
    ) async {
      try {
        final lock = _withPaths;
        final changed = await (lock == null
            ? handle(path)
            : lock([path], () => handle(path)));
        return (path: path, changed: changed, failure: null);
      } on AppError catch (error) {
        return (path: path, changed: false, failure: error.code);
      } on FileSystemException {
        return (
          path: path,
          changed: false,
          failure: AppErrorCode.storageFailed,
        );
      }
    }

    final phases = <(int, int), List<String>>{};
    for (final entry in paths.entries) {
      final direction = directions[entry.key] ?? 0;
      final depth = p.posix.split(entry.value).length;
      // Creation goes top-down and removal bottom-up, with file work between.
      final level = direction < 0
          ? depth
          : direction > 0
          ? -depth
          : 0;
      phases.putIfAbsent((direction, level), () => []).add(entry.value);
    }
    final ordered = phases.keys.toList()
      ..sort((a, b) {
        final direction = a.$1.compareTo(b.$1);
        return direction != 0 ? direction : a.$2.compareTo(b.$2);
      });
    final outcomes = [
      for (final phase in ordered)
        ...await Future.wait(phases[phase]!.map(apply)),
    ];
    return OpencodeTurnFileReport._(
      [
        for (final item in outcomes)
          if (item.changed) item.path,
      ],
      [
        for (final item in outcomes)
          if (!item.changed && item.failure == null) item.path,
      ],
      {for (final item in outcomes) item.path: ?item.failure},
    );
  }

  void _checkAuthority(String path) {
    if (_canAccess?.call(path) == false) throw _invalid;
    if (_hasUnsavedChanges?.call(path) == true) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
  }

  Future<WorkspaceFileImage> _capture(
    String path, {
    bool checkAuthority = true,
  }) async {
    final image = await WorkspaceFileImage.capture(
      _workspace,
      path,
      checkPath: checkAuthority ? _checkAuthority : null,
    );
    // Contents alone cannot prove that an identically named replacement
    // belongs to this turn. Never restore or confirm it without identity.
    if (!image.reliable) throw _conflict;
    return image;
  }

  Row? _row(String session, String turn, String path) {
    try {
      return _db.select(
        'SELECT * FROM turn_file_backup WHERE session_id = ? AND turn_id = ? AND path_key = ?',
        [session, turn, _key(path)],
      ).singleOrNull;
    } on SqliteException {
      throw _storage;
    }
  }

  ResultSet _rows(String session, String turn) => _db.select(
    'SELECT * FROM turn_file_backup WHERE session_id = ? AND turn_id = ? ORDER BY path_key',
    [session, turn],
  );

  Map<String, Row> _staged(String session) => {
    for (final row in _rows(session, '')) row['path_key'] as String: row,
  };

  static WorkspaceFileImage _before(Row row) {
    final version = row['before_version'] as String;
    final bytes = row['before_bytes'] as Uint8List?;
    final mode = row['before_mode'] as int?;
    final name = row['before_name'] as String?;
    final directory = version.startsWith(_directoryPrefix);
    final digest = bytes == null
        ? null
        : directory
        ? _directory
        : sha256.convert(bytes).toString();
    if (directory && bytes?.isEmpty != true ||
        (name != null &&
            (name.contains('/') || !DocumentStore.validRelativePath(name))) ||
        (bytes == null
            ? version != _missing
            : !version.endsWith(fileVersionContent(mode, digest, name)))) {
      throw _storage;
    }
    return WorkspaceFileImage(version, bytes, digest, mode, name);
  }

  void _write(String sql, List<Object?> args) {
    try {
      _db.execute(sql, args);
    } on SqliteException {
      throw _storage;
    }
  }

  void _transaction(void Function() action) => _transactionResult(action);

  T _transactionResult<T>(T Function() action) {
    _write('BEGIN IMMEDIATE', []);
    try {
      final result = action();
      _write('COMMIT', []);
      return result;
    } catch (_) {
      _write('ROLLBACK', []);
      rethrow;
    }
  }
}

String _withName(String path, String? name) =>
    name == null ? path : path.substring(0, path.lastIndexOf('/') + 1) + name;

String _key(String path) => Platform.isWindows ? path.toLowerCase() : path;

String _operationId() {
  final random = Random.secure();
  return base64Url.encode(List.generate(16, (_) => random.nextInt(256)));
}

const _missing = 'missing';
const _schemaVersion = 2;
// v2 adds external_change; existing v1 rows keep their meaning with 0.
const _upgradeToVersion2 =
    'ALTER TABLE turn_file_backup ADD COLUMN external_change INTEGER NOT NULL '
    "DEFAULT 0 CHECK (typeof(external_change) = 'integer' "
    'AND external_change IN (0, 1))';
// v1 stores an empty blob for an existing directory. The explicit kind in
// its version distinguishes it from the SHA-256 digest of an empty file.
const _directory = 'directory';
const _directoryPrefix = 'directory:';
const _conflict = AppError(AppErrorCode.fileChangedExternally);
const _invalid = AppError(AppErrorCode.invalidPath);
const _storage = AppError(AppErrorCode.draftStorageFailed);
