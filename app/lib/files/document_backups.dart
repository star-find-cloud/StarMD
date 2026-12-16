import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_drafts.dart' show DocumentDraft;
import 'document_store.dart';

const _incompatible = AppError(AppErrorCode.draftIncompatible);
const _storageFailed = AppError(AppErrorCode.draftStorageFailed);

enum BackupKind {
  /// Temporary protection for a live editor.
  editing('editing'),

  /// Unfinished edits retained at session end or migrated from the v1 journal.
  recovery('recovery'),

  /// Exact disk bytes captured before replacement.
  previous('previous');

  const BackupKind(this._wire);
  final String _wire;

  static BackupKind _parse(Object? value) => values.firstWhere(
    (kind) => kind._wire == value,
    orElse: () => throw _incompatible,
  );
}

/// Immutable catalog snapshot. Only [DocumentBackups.read] opens the Markdown.
class DocumentBackup {
  const DocumentBackup._(
    this.id,
    this.root,
    this.path,
    this.name,
    this.editedAt,
    this.kind,
    this._digest, {
    this._migrated = false,
  });

  final String id;
  final String root;

  /// Workspace-relative path or the original linked-document key.
  final String path;
  final String name;

  /// UTC backup time. Migration preserves the edit time when known.
  final DateTime editedAt;
  final BackupKind kind;
  final String _digest;
  final bool _migrated;

  bool _matches(String owner, String relative) =>
      p.equals(root, owner) &&
      (path.startsWith(LinkedDocument.keyPrefix)
          ? path == relative
          : p.equals(path, relative));

  DocumentBackup _retained() => DocumentBackup._(
    id,
    root,
    path,
    name,
    editedAt,
    BackupKind.recovery,
    _digest,
  );

  Map<String, Object> _json() => {
    'id': id,
    'root': root,
    'path': path,
    'name': name,
    'editedAt': editedAt.toIso8601String(),
    'kind': kind._wire,
    'sha256': _digest,
    if (_migrated) 'migrated': true,
  };

  factory DocumentBackup._parse(Map<String, dynamic> row) {
    final entry = DocumentBackup._(
      row['id'] as String,
      row['root'] as String,
      row['path'] as String,
      row['name'] as String,
      DateTime.parse(row['editedAt'] as String).toUtc(),
      BackupKind._parse(row['kind']),
      row['sha256'] as String,
      migrated: row['migrated'] as bool? ?? false,
    );
    if (!RegExp(r'^v-[A-Za-z0-9_-]+$').hasMatch(entry.id) ||
        (entry._migrated && entry.kind != BackupKind.recovery) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(entry._digest)) {
      throw _incompatible;
    }
    _validate(entry.root, entry.path, entry.name);
    return entry;
  }

  static void _validate(String root, String path, String name) {
    if (!p.isAbsolute(root) ||
        name.contains('/') ||
        !DocumentStore.validRelativePath(name, markdownOnly: true) ||
        (!path.startsWith(LinkedDocument.keyPrefix) &&
            (!DocumentStore.validRelativePath(
                  path,
                  markdownOnly: true,
                  legacyDraft: true,
                ) ||
                p.basename(path) != name))) {
      throw _incompatible;
    }
  }
}

/// One instance per application session. Protects files outside the workspace
/// save queue, so a save can wait for its own pre-write backup without deadlock.
class DocumentBackups {
  DocumentBackups(
    Directory managed, {
    this._workspaceRoots,
    this.replace = _replace,
  }) : _managed = managed.absolute;

  final Directory _managed;
  final Iterable<String> Function()? _workspaceRoots;
  final _queue = WorkspaceQueue();
  // An older window may finish saving after another instance started editing
  // the same document. Only the instance that captured a version can clear it.
  final _ownedEdits = <String>{};
  bool _started = false;

  /// Atomic catalog replacement, injectable for interrupted-write tests.
  final Future<void> Function(File, File) replace;
  static Future<void> _replace(File temp, File target) =>
      temp.rename(target.path);

  late final _folder = Directory(p.join(_managed.path, 'backups'));
  late final _index = File(p.join(_folder.path, 'index.json'));
  late final _legacy = File(p.join(_managed.path, 'document-drafts.json'));

  /// Lists metadata newest first without reading originals or backup bodies.
  Future<List<DocumentBackup>> list() => _run(
    (entries) async => List.unmodifiable(
      entries..sort((a, b) => b.editedAt.compareTo(a.editedAt)),
    ),
  );

  /// Rechecks the selected version and digest. The caller owns the result.
  Future<Uint8List> read(DocumentBackup entry) => _run((entries) async {
    final current = entries.where((e) => e.id == entry.id).firstOrNull;
    if (current == null || !mapEquals(current._json(), entry._json())) {
      throw _storageFailed;
    }
    return _verifiedBytes(current);
  });

  /// Publish the disk version before writing, but retire older versions only
  /// after a successful replacement. Failed attempts can have different
  /// baselines, even when the editor text hasn't changed.
  Future<SaveOutcome> save(
    DocumentStore workspace,
    DocumentSession session, {
    LinkedDocument? link,
    DocumentSession? reviewedDisk,
    bool Function()? stillCurrent,
    String? preserveId,
  }) async {
    final path = session.path;
    final root = workspace.root.absolute.path;
    var expired = const <String>{};
    Future<void> capture(Uint8List bytes) async {
      expired = await _capture(
        root,
        path,
        bytes,
        previous: true,
        name: link?.name,
        preserveId: preserveId,
      );
    }

    final result =
        await (link?.save(
              session,
              workspace.queue,
              beforeReplace: capture,
              reviewedDisk: reviewedDisk,
              stillCurrent: stillCurrent,
            ) ??
            workspace.save(
              session,
              beforeReplace: capture,
              reviewedDisk: reviewedDisk,
              stillCurrent: stillCurrent,
            ));
    if (expired.isNotEmpty) {
      try {
        await _prune(expired);
      } on AppError {
        // The original has already been written. Do not offer a write retry.
        return const SaveOutcome(cleanupFailed: true);
      }
    }
    return result;
  }

  Future<void> _prune(Set<String> expired) => _run((entries) async {
    final next = entries.where((e) => !expired.contains(e.id)).toList();
    if (next.length != entries.length) await _publish(entries, next);
  });

  /// Capture an independent snapshot. Use [save] for pending replacements.
  Future<void> protect(
    String root,
    String path,
    List<int> bytes, {
    bool previous = false,
    String? name,
    String? preserveId,
  }) async {
    final expired = await _capture(
      root,
      path,
      bytes,
      previous: previous,
      name: name,
      preserveId: preserveId,
    );
    if (expired.isNotEmpty) await _prune(expired);
  }

  Future<Set<String>> _capture(
    String root,
    String path,
    List<int> bytes, {
    required bool previous,
    String? name,
    String? preserveId,
  }) {
    final snapshot = Uint8List.fromList(bytes);
    final filename = name ?? p.basename(path);
    final kind = previous ? BackupKind.previous : BackupKind.editing;
    return _run((entries) async {
      DocumentBackup._validate(root, path, filename);
      if (preserveId != null) {
        final source = entries.where((e) => e.id == preserveId).firstOrNull;
        if (source == null || !source._matches(root, path)) {
          throw _storageFailed;
        }
        await _verifiedBytes(source);
      }
      final versions = entries
          .where((e) => e.kind == kind && e._matches(root, path))
          .toList();
      final digest = sha256.convert(snapshot).toString();
      final latest = versions.lastOrNull;
      final keep = previous
          ? versions.where((e) => e._digest != digest).lastOrNull
          : null;
      final expired = <String>{
        if (previous)
          for (final e in versions)
            if (e != keep && e.id != preserveId) e.id,
      };
      if (latest != null &&
          (previous || _ownedEdits.contains(latest.id)) &&
          latest._digest == digest &&
          latest.root == root &&
          latest.path == path &&
          latest.name == filename) {
        await _verifiedBytes(latest);
        expired.remove(latest.id);
        return expired;
      }
      final next = previous
          ? entries.toList()
          : entries.where((e) => !versions.contains(e)).toList();
      if (!previous && latest != null && !_ownedEdits.contains(latest.id)) {
        await _retain(next, latest);
      }
      final version = await _writeVersion(
        root,
        path,
        filename,
        DateTime.now().toUtc(),
        kind,
        snapshot,
        digest,
      );
      next.add(version);
      await _publish(entries, next);
      if (!previous) _ownedEdits.add(version.id);
      return expired;
    }, root: root);
  }

  /// Remove only this session's temporary protection after a successful save.
  Future<void> clearEditing(String root, String path) =>
      _finish(root, path, retain: false);

  /// Retain unfinished edits when leaving the owning workspace.
  Future<void> retainEditing(String root, String path) =>
      _finish(root, path, retain: true);

  Future<void> _finish(String root, String path, {required bool retain}) =>
      _run((entries) async {
        final current = entries
            .where(
              (e) => e.kind == BackupKind.editing && e._matches(root, path),
            )
            .firstOrNull;
        if (current == null || !_ownedEdits.contains(current.id)) return;
        final next = entries.toList()..remove(current);
        if (retain) await _retain(next, current);
        await _publish(entries, next);
      }, root: root);

  Future<void> _retain(
    List<DocumentBackup> entries,
    DocumentBackup current,
  ) async {
    // Independent unfinished edits may have started from the same disk file.
    // Coalesce only duplicate content, never replace an unreviewed version.
    bool duplicate(DocumentBackup e) =>
        e.kind == BackupKind.recovery &&
        !e._migrated &&
        e._digest == current._digest &&
        e._matches(current.root, current.path);
    if (entries.any(duplicate)) {
      // The catalog alone cannot prove that the new body survived a crash.
      // If it cannot be checked, retain both files for independent recovery.
      try {
        await _verifiedBytes(current);
        entries.removeWhere(duplicate);
      } on AppError {
        // Missing, redirected or damaged copy.
      } on FileSystemException {
        // Temporarily inaccessible copy.
      }
    }
    entries.add(current._retained());
  }

  void _outsideWorkspace(String root) {
    if (p.equals(root, _folder.path) ||
        p.isWithin(root, _folder.path) ||
        p.isWithin(_folder.path, root)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }

  /// Private restore data for agent turns, separate from the manually rotated
  /// Markdown catalog. Only the selected workspace's journal is returned.
  Future<Directory> turnRecoveryDirectory(String workspaceRoot) async {
    final root = p.normalize(p.absolute(workspaceRoot));
    _outsideWorkspace(root);
    await _privateFolder();
    final key = sha256.convert(
      utf8.encode(Platform.isWindows ? root.toLowerCase() : root),
    );
    final turns = Directory(p.join(_folder.path, 'agent-turns'));
    final location = Directory(p.join(turns.path, key.toString()));
    for (final directory in [turns, location]) {
      if (await FileSystemEntity.type(directory.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        await directory.create();
      }
      await _directory(directory);
    }
    return location;
  }

  Future<void> _privateFolder() async {
    for (final root in _workspaceRoots?.call() ?? const <String>[]) {
      _outsideWorkspace(root);
    }
    // A checkout may enclose the app's data folder without being selected.
    for (var dir = _folder; ; dir = dir.parent) {
      if (await FileSystemEntity.type(
            p.join(dir.path, '.git'),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      if (p.equals(dir.path, dir.parent.path)) break;
    }
    if (!p.equals(
      await _managed.parent.resolveSymbolicLinks(),
      _managed.parent.path,
    )) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    for (final dir in [_managed, _folder]) {
      if (await FileSystemEntity.type(dir.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        await dir.create();
      }
      await _directory(dir);
    }
  }

  Future<void> _directory(Directory dir) async {
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(await dir.resolveSymbolicLinks(), dir.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }

  Future<bool> _exists(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.file) throw _storageFailed;
    return true;
  }

  Future<T> _run<T>(
    Future<T> Function(List<DocumentBackup>) action, {
    String? root,
  }) => _queue.run(() async {
    try {
      if (root != null) _outsideWorkspace(root);
      await _privateFolder();
      final lockFile = File(p.join(_folder.path, 'index.lock'));
      await _exists(lockFile);
      final lock = await lockFile.open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        final entries = await _load();
        if (!_started) {
          await _start(entries);
          _started = true;
        }
        _ownedEdits.retainAll(
          entries.where((e) => e.kind == BackupKind.editing).map((e) => e.id),
        );
        return await action(entries);
      } finally {
        await lock.close();
      }
    } on FileSystemException {
      throw _storageFailed;
    }
  });

  List<T> _parse<T>(String raw, T Function(Map<String, dynamic>) decode) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['version'] != 1) throw _incompatible;
      return [
        for (final row in data['documents'] as List)
          decode(row as Map<String, dynamic>),
      ];
    } on FormatException {
      throw _incompatible;
    } on TypeError {
      throw _incompatible;
    }
  }

  Future<List<DocumentBackup>> _load() async {
    if (!await _exists(_index)) return [];
    final entries = _parse(await _index.readAsString(), DocumentBackup._parse);
    final ids = <String>{};
    for (final entry in entries) {
      if (!ids.add(entry.id.toLowerCase())) throw _incompatible;
      _outsideWorkspace(entry.root);
    }
    return entries;
  }

  /// Publish migration and interrupted edits together. A crash after publishing
  /// but before deleting the journal reuses verified versions on next launch.
  Future<void> _start(List<DocumentBackup> entries) async {
    final raw = await _exists(_legacy) ? await _legacy.readAsString() : null;
    final editing = entries.where((e) => e.kind == BackupKind.editing);
    if (raw == null && editing.isEmpty) return;
    final next = entries.toList();
    for (final e in editing) {
      next.remove(e);
      await _retain(next, e);
    }
    final migrated = <DocumentBackup>[];
    if (raw != null) {
      final drafts = _parse(raw, DocumentDraft.fromJson);
      try {
        if (drafts.map((d) => d.key).toSet().length != drafts.length) {
          throw _incompatible;
        }
        for (final draft in drafts) {
          _outsideWorkspace(draft.root);
          final name = p.basename(draft.localPath ?? 'document.md');
          DocumentBackup._validate(draft.root, draft.path, name);
          final bytes = utf8.encode(switch (draft.baseline) {
            [239, 187, 191, ...] => '\uFEFF${draft.text}',
            _ => draft.text,
          });
          final digest = sha256.convert(bytes).toString();
          var entry = next
              .where(
                (e) =>
                    e._migrated &&
                    e._digest == digest &&
                    e._matches(draft.root, draft.path),
              )
              .firstOrNull;
          if (entry == null) {
            entry = await _writeVersion(
              draft.root,
              draft.path,
              name,
              draft.editedAt ?? DateTime.now().toUtc(),
              BackupKind.recovery,
              bytes,
              digest,
              migrated: true,
            );
            next.add(entry);
          }
          migrated.add(entry);
        }
      } catch (error) {
        for (final entry in migrated.where((e) => !entries.contains(e))) {
          await _remove(entry);
        }
        if (error is FormatException) throw _incompatible;
        rethrow;
      }
    }
    await _publish(entries, next);
    entries
      ..clear()
      ..addAll(next);
    if (raw != null) {
      final committed = {for (final entry in await _load()) entry.id: entry};
      for (final entry in migrated) {
        if (!mapEquals(committed[entry.id]?._json(), entry._json())) {
          throw _storageFailed;
        }
        await _verifiedBytes(entry);
      }
      if (!await _exists(_legacy) || await _legacy.readAsString() != raw) {
        throw _storageFailed;
      }
      await _legacy.delete();
    }
  }

  File _body(DocumentBackup entry) => File(
    p.join(
      _folder.path,
      entry.id,
      '${p.basenameWithoutExtension(entry.name)}.bak.md',
    ),
  );

  Future<Uint8List> _verifiedBytes(DocumentBackup entry) async {
    final file = _body(entry);
    await _directory(file.parent);
    if (!await _exists(file)) throw _storageFailed;
    final bytes = await file.readAsBytes();
    if (sha256.convert(bytes).toString() != entry._digest) throw _storageFailed;
    return bytes;
  }

  Future<DocumentBackup> _writeVersion(
    String root,
    String path,
    String name,
    DateTime editedAt,
    BackupKind kind,
    List<int> bytes,
    String digest, {
    bool migrated = false,
  }) async {
    final directory = await _folder.createTemp('v-');
    final entry = DocumentBackup._(
      p.basename(directory.path),
      root,
      path,
      name,
      editedAt,
      kind,
      digest,
      migrated: migrated,
    );
    final file = _body(entry);
    try {
      await _directory(directory);
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes, flush: true);
      return entry;
    } on FileSystemException {
      await _remove(entry);
      rethrow;
    }
  }

  /// Only the atomic index rename switches the visible set of versions.
  Future<void> _publish(
    List<DocumentBackup> old,
    List<DocumentBackup> next,
  ) async {
    final temp = File(p.join(_folder.path, 'index.tmp'));
    final oldIds = old.map((e) => e.id).toSet();
    final newIds = next.map((e) => e.id).toSet();
    var replacing = false;
    try {
      await _directory(_folder);
      if (await _exists(temp)) await temp.delete();
      await temp.create(exclusive: true);
      await temp.writeAsString(
        jsonEncode({
          'version': 1,
          'documents': next.map((e) => e._json()).toList(),
        }),
        flush: true,
      );
      await _exists(_index);
      replacing = true;
      await replace(temp, _index);
    } catch (_) {
      // A failure after the rename can already have published these bytes.
      if (!replacing || await _exists(temp)) {
        for (final entry in next.where((e) => !oldIds.contains(e.id))) {
          await _remove(entry);
        }
      }
      rethrow;
    }
    for (final entry in old.where((e) => !newIds.contains(e.id))) {
      await _remove(entry);
    }
  }

  Future<void> _remove(DocumentBackup entry) async {
    final file = _body(entry);
    try {
      await _directory(file.parent);
      if (await _exists(file)) await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // A locked old version must not turn a committed backup into a failure.
    } on AppError {
      // A replaced path is no longer owned by this store.
    }
  }
}
