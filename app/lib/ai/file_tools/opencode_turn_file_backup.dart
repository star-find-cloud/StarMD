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
import 'opencode_turn_file_backup_identity.dart';

typedef OpencodeTurnFileLock = Future<T> Function<T>(
  Iterable<String> paths,
  Future<T> Function() action,
);

/// Expected result reported by the writer only after a physical action
/// succeeded. The journal independently reads actual contents and identity.
final class OpencodeTurnFileResult {
  OpencodeTurnFileResult.bytes(List<int> bytes, {this.basename})
    : _digest = sha256.convert(bytes).toString();

  const OpencodeTurnFileResult.missing() : _digest = null, basename = null;

  const OpencodeTurnFileResult.directory()
    : _digest = _directory,
      basename = null;

  final String? _digest;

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

final class OpencodeTurnFileMutation {
  OpencodeTurnFileMutation._(
    this._owner,
    this._session,
    this._turn,
    this._id,
    this._paths,
  );

  final OpencodeTurnFileBackup _owner;
  final String _session, _turn, _id;
  final Map<String, String> _paths;

  /// Call again immediately before replacement or unlink, under the same
  /// per-path lock used at capture. A concurrently changed path is not touched.
  Future<void> checkBeforeWrite(String path) async {
    final canonical = _path(path);
    final row = _owner._row(_session, _turn, canonical);
    if (row?['attempt_id'] != _id) throw _conflict;
    if ((await _owner._capture(canonical)).version != row!['attempt_version']) {
      throw _conflict;
    }
  }

  /// Synchronous final check after async validation of a multi-path move.
  void checkAuthority(String path) => _owner._checkAuthority(_path(path));

  /// Journal both sides of a physical rename together. A directory rename
  /// changes every listed entry in the same native operation.
  Future<void> recordMoves(Map<String, String> moves) async {
    final actual = <String, _FileImage>{};
    for (final entry in moves.entries) {
      final from = entry.key, to = entry.value;
      final source = _owner._row(_session, _turn, _path(from));
      if (source?['attempt_id'] != _id) throw _conflict;
      final before = source!['attempt_version'] as String;
      final after = await _owner._capture(_path(to), checkAuthority: false);
      if (before == _missing ||
          after.version == _missing ||
          _entry(before) != _entry(after.version) ||
          (after.name != null && p.posix.basename(to) != after.name)) {
        throw _conflict;
      }
      actual[to] = after;
      if (_key(from) != _key(to)) {
        final removed = await _owner._capture(
          _path(from),
          checkAuthority: false,
        );
        if (removed.version != _missing) throw _conflict;
        actual[from] = removed;
      }
    }
    _owner._transaction(() {
      for (final entry in actual.entries) {
        _record(entry.key, entry.value, notify: false);
      }
    });
    for (final path in actual.keys) {
      _owner._onApplied?.call(_session, _turn, path);
    }
  }

  static String _entry(String version) {
    final parts = version.split('|');
    if (parts.length != 4) throw _storage;
    final identity = parts.first.split(':');
    if (!version.startsWith(_directoryPrefix)) {
      // File versions end with the two native time fields (change, write).
      identity.removeRange(identity.length - 2, identity.length);
    }
    return '${identity.join(':')}|${parts[1]}|${parts[2]}';
  }

  /// Publish each completed physical effect before cancelling or releasing
  /// the lock. A move can publish its target even if removing its source fails.
  Future<void> recordApplied(
    String path, {
    required OpencodeTurnFileResult expected,
  }) async {
    final canonical = _path(path);
    final actual = await _owner._capture(canonical, checkAuthority: false);
    if (expected._digest != actual.digest ||
        (expected.basename != null &&
            expected.basename != (actual.name ?? p.posix.basename(path)))) {
      throw _conflict;
    }
    _record(path, actual);
  }

  void _record(String path, _FileImage actual, {bool notify = true}) {
    _owner._write(
      'UPDATE turn_file_backup SET after_version = ?, attempt_version = NULL, '
      'attempt_id = NULL WHERE session_id = ? AND turn_id = ? AND path_key = ? '
      'AND attempt_id = ?',
      [actual.version, _session, _turn, _key(path), _id],
    );
    if (_owner._db.updatedRows != 1) throw _conflict;
    if (notify) _owner._onApplied?.call(_session, _turn, path);
  }

  /// Retire only untouched attempts. An uncertain effect remains visible to
  /// recovery after process loss or an I/O error; it is never inferred from
  /// the proposed contents alone.
  Future<void> finish() async {
    for (final path in _paths.values) {
      final row = _owner._row(_session, _turn, path);
      if (row?['attempt_id'] != _id) continue;
      _FileImage current;
      try {
        current = await _owner._capture(path, checkAuthority: false);
      } on AppError {
        continue;
      } on FileSystemException {
        continue;
      }
      if (current.version != row!['attempt_version']) continue;
      _owner._write(
        'UPDATE turn_file_backup SET attempt_version = NULL, attempt_id = NULL '
        'WHERE session_id = ? AND turn_id = ? AND path_key = ? AND attempt_id = ?',
        [_session, _turn, _key(path), _id],
      );
      if (row['after_version'] == null) {
        _owner._write(
          'DELETE FROM turn_file_backup WHERE session_id = ? AND turn_id = ? '
          'AND path_key = ? AND after_version IS NULL AND attempt_id IS NULL',
          [_session, _turn, _key(path)],
        );
      }
    }
  }

  String _path(String path) => _paths[_key(path)] ?? (throw _invalid);
}

/// One private journal per workspace. [sessionId] and [turnId] are ownership
/// keys from the session store, not tool arguments. The caller holds the
/// mutation lock from [begin] through physical effects and their recording.
final class OpencodeTurnFileBackup {
  OpencodeTurnFileBackup._(
    this._workspace,
    this._db,
    this._hasUnsavedChanges,
    this._canAccess,
    this._withPaths,
    this._onApplied,
  );

  final DocumentStore _workspace;
  final Database _db;
  final bool Function(String)? _hasUnsavedChanges, _canAccess;
  final OpencodeTurnFileLock? _withPaths;
  final void Function(String sessionId, String turnId, String relativePath)?
  _onApplied;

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
    // Notify the workspace of each verified tool effect, including partial
    // writes and subagents. Stage and clear return their own path reports.
    void Function(String sessionId, String turnId, String relativePath)?
    onApplied,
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
        onApplied,
      );
      if (connection.userVersion != 1) {
        journal._transaction(() {
          if (connection.userVersion != 0 ||
              connection.select('SELECT name FROM sqlite_schema').isNotEmpty) {
            throw _storage;
          }
          connection.execute(schema);
          connection.userVersion = 1;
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

  Future<OpencodeTurnFileMutation> begin({
    required String sessionId,
    required String turnId,
    required Iterable<String> paths,
  }) async {
    if (sessionId.isEmpty || turnId.isEmpty) throw _invalid;
    final canonical = <String, String>{};
    for (final path in paths) {
      if (!DocumentStore.validRelativePath(path)) throw _invalid;
      _checkAuthority(path);
      canonical.putIfAbsent(_key(path), () => path);
    }
    final versions = <String, _FileImage>{};
    await Future.wait([
      for (final path in canonical.values)
        _capture(path).then((image) => versions[path] = image),
    ]);
    final id = _operationId();
    _transaction(() {
      for (final path in canonical.values) {
        final image = versions[path]!;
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
        if (previous != image.version) throw _conflict;
        _write(
          'UPDATE turn_file_backup SET attempt_version = ?, attempt_id = ? '
          'WHERE session_id = ? AND turn_id = ? AND path_key = ?',
          [image.version, id, sessionId, turnId, _key(path)],
        );
      }
    });
    return OpencodeTurnFileMutation._(this, sessionId, turnId, id, canonical);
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
    _FileImage? desired;
    Object? latest;
    for (var i = 0; i < turns.length; i++) {
      final row = turns[i];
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
    _FileImage current,
    _FileImage desired,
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

    Future<void> record() async {
      final actual = await _capture(desiredPath, checkAuthority: false);
      if (actual.digest != desired.digest ||
          actual.mode != desired.mode ||
          actual.name != desired.name) {
        throw _conflict;
      }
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
          applied: recase
              ? () async {
                  // The bytes are already restored even if the separate
                  // same-file rename fails. Keep that exact intermediate
                  // version and retain the unsettled stage/clear intent.
                  final actual = await _capture(
                    actualPath,
                    checkAuthority: false,
                  );
                  if (actual.digest != desired.digest ||
                      actual.mode != desired.mode ||
                      actual.name != current.name) {
                    throw _conflict;
                  }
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

  Future<_FileImage> _capture(String path, {bool checkAuthority = true}) async {
    if (!DocumentStore.validRelativePath(path)) throw _invalid;
    if (checkAuthority) _checkAuthority(path);
    final type = await _workspace.inspectWorkspacePath(path);
    if (type == FileSystemEntityType.notFound) {
      if (checkAuthority) _checkAuthority(path);
      return const _FileImage.missing();
    }
    final directory = type == FileSystemEntityType.directory;
    if (!directory && type != FileSystemEntityType.file) throw _invalid;
    Future<FileSystemEntity> resolve() => directory
        ? _workspace.resolveDirectory(path)
        : _workspace.resolve(path, markdownOnly: false);
    final file = await resolve();
    final identity = opencodeTurnFileIdentity(file.path, directory: directory);
    if (identity == null) throw _conflict;
    final name = Platform.isWindows ? await _windowsBasename(file) : null;
    final bytes = directory ? Uint8List(0) : await (file as File).readAsBytes();
    // Read permissions inside the same native identity/version bracket as
    // the original bytes; a later chmod must not be folded into this image.
    final mode = Platform.isWindows ? null : (await file.stat()).mode & 0x1ff;
    final checked = await resolve();
    if (identity !=
            opencodeTurnFileIdentity(checked.path, directory: directory) ||
        (name != null && await _windowsBasename(checked) != name)) {
      throw _conflict;
    }
    if (checkAuthority) {
      _checkAuthority(path);
      if (name != null) _checkAuthority(_withName(path, name));
    }
    return _FileImage.existing(identity, bytes, mode, name, directory);
  }

  /// Windows lookups by alias keep the spelling provided by the caller.
  /// Read the actual leaf spelling from its parent and verify it is the same
  /// regular file. Ambiguous names on a case-sensitive Windows directory are
  /// not coalesced in the journal.
  static Future<String> _windowsBasename(FileSystemEntity file) async {
    final requested = p.basename(file.path);
    String? found;
    await for (final entry in file.parent.list(followLinks: false)) {
      final candidate = p.basename(entry.path);
      if (!p.equals(candidate, requested)) continue;
      if (found != null ||
          (file is Directory ? entry is! Directory : entry is! File) ||
          !DocumentStore.validRelativePath(candidate) ||
          !await FileSystemEntity.identical(file.path, entry.path)) {
        throw _conflict;
      }
      found = candidate;
    }
    return found ?? (throw _conflict);
  }

  Row? _row(String session, String turn, String path) => _db.select(
    'SELECT * FROM turn_file_backup WHERE session_id = ? AND turn_id = ? AND path_key = ?',
    [session, turn, _key(path)],
  ).singleOrNull;

  ResultSet _rows(String session, String turn) => _db.select(
    'SELECT * FROM turn_file_backup WHERE session_id = ? AND turn_id = ? ORDER BY path_key',
    [session, turn],
  );

  Map<String, Row> _staged(String session) => {
    for (final row in _rows(session, '')) row['path_key'] as String: row,
  };

  static _FileImage _before(Row row) {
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
            : !version.endsWith(_versionContent(mode, digest, name)))) {
      throw _storage;
    }
    return _FileImage(version, bytes, digest, mode, name);
  }

  void _write(String sql, List<Object?> args) {
    try {
      _db.execute(sql, args);
    } on SqliteException {
      throw _storage;
    }
  }

  void _transaction(void Function() action) {
    _write('BEGIN IMMEDIATE', []);
    try {
      action();
      _write('COMMIT', []);
    } catch (_) {
      _write('ROLLBACK', []);
      rethrow;
    }
  }
}

final class _FileImage {
  const _FileImage(this.version, this.bytes, this.digest, this.mode, this.name);

  const _FileImage.missing() : this(_missing, null, null, null, null);

  factory _FileImage.existing(
    String identity,
    Uint8List bytes,
    int? mode,
    String? name,
    bool directory,
  ) {
    final digest = directory ? _directory : sha256.convert(bytes).toString();
    return _FileImage(
      (directory ? _directoryPrefix : '') +
          identity +
          _versionContent(mode, digest, name),
      bytes,
      digest,
      mode,
      name,
    );
  }

  final String version;
  final Uint8List? bytes;
  final String? digest, name;
  final int? mode;
  bool get directory => digest == _directory;
}

String _versionContent(int? mode, String? digest, String? name) {
  final encoded = name == null ? '' : base64Url.encode(utf8.encode(name));
  return '|$mode|$digest|$encoded';
}

String _withName(String path, String? name) =>
    name == null ? path : path.substring(0, path.lastIndexOf('/') + 1) + name;

String _key(String path) => Platform.isWindows ? path.toLowerCase() : path;

String _operationId() {
  final random = Random.secure();
  return base64Url.encode(List.generate(16, (_) => random.nextInt(256)));
}

const _missing = 'missing';
// v1 stores an empty blob for an existing directory. The explicit kind in
// its version distinguishes it from the SHA-256 digest of an empty file.
const _directory = 'directory';
const _directoryPrefix = 'directory:';
const _conflict = AppError(AppErrorCode.fileChangedExternally);
const _invalid = AppError(AppErrorCode.invalidPath);
const _storage = AppError(AppErrorCode.draftStorageFailed);
