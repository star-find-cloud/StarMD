import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../git/remote_access.dart';
import '../git/remote_cancellation.dart';
import '../git/remote_repository_service.dart';
import 'document_store.dart';

class WorkspaceEntry {
  const WorkspaceEntry(this.id, this.label, {this.externalPath});
  final String id;
  final String label;

  /// User-selected desktop directory; null denotes an app-managed clone.
  final String? externalPath;
}

/// App-private metadata is outside every worktree. Existing local files remain
/// at their original path when selecting a separately cloned repository.
class WorkspaceManager {
  WorkspaceManager(this.local);
  final DocumentStore local;
  Directory get managed => Directory(
    p.join(local.root.parent.path, '.${p.basename(local.root.path)}-managed'),
  );
  File get metadata => File(p.join(managed.path, 'workspaces.json'));
  final _entries = <WorkspaceEntry>[];
  String activeId = 'local';
  List<WorkspaceEntry> get entries =>
      List.unmodifiable([const WorkspaceEntry('local', ''), ..._entries]);

  /// Managed clones are projects. A registered external folder can also be
  /// a Git checkout, including a linked worktree with a .git file.
  Future<Set<String>> projectIds() async {
    final projects = <String>{};
    for (final entry in entries) {
      final external = entry.id == 'local'
          ? local.root.path
          : entry.externalPath;
      if (external == null) {
        projects.add(entry.id);
      } else {
        final type = await FileSystemEntity.type(
          p.join(external, '.git'),
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory ||
            type == FileSystemEntityType.file) {
          projects.add(entry.id);
        }
      }
    }
    return projects;
  }

  Future<DocumentStore> load() async {
    if (await metadata.exists()) {
      try {
        final data =
            jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
        if (data['version'] != 1 && data['version'] != 2) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        final loaded = <WorkspaceEntry>[];
        for (final row in data['repositories'] as List) {
          final id = row['id'] as String;
          if (!RegExp(r'^repo-[a-zA-Z0-9_-]+$').hasMatch(id)) {
            throw const AppError(AppErrorCode.invalidPath);
          }
          final externalPath = data['version'] == 2
              ? row['externalPath'] as String?
              : null;
          if (loaded.any((e) => e.id == id) ||
              (externalPath != null && !p.isAbsolute(externalPath))) {
            throw const AppError(AppErrorCode.invalidPath);
          }
          loaded.add(
            WorkspaceEntry(
              id,
              row['label'] as String,
              externalPath: externalPath,
            ),
          );
        }
        final selected = data['active'] as String;
        if (selected != 'local' && !loaded.any((e) => e.id == selected)) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        _entries
          ..clear()
          ..addAll(loaded);
        // Keep the current valid workspace on failed restoration. The recent
        // entries remain available so the user can explicitly select another.
        await _validateSelection(store(selected));
        activeId = selected;
      } on AppError {
        rethrow;
      } catch (_) {
        throw const AppError(AppErrorCode.storageFailed);
      }
    }
    final selected = store(activeId);
    await _validateSelection(selected);
    return selected;
  }

  Future<void> _validateSelection(DocumentStore selected) async {
    final root = selected.root.absolute.path;
    if (p.isWithin(root, managed.absolute.path) ||
        p.equals(root, managed.absolute.path) ||
        p.split(root).any((s) => s.toLowerCase() == '.git')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    await selected.resolveDirectory('');
  }

  DocumentStore store(String id) {
    if (!entries.any((e) => e.id == id)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return id == 'local'
        ? local
        : DocumentStore(
            Directory(
              entries.firstWhere((e) => e.id == id).externalPath ??
                  p.join(managed.path, id),
            ),
            local.queue,
          );
  }

  /// Finds the nearest working tree, including linked worktrees. The caller
  /// decides whether to expand the selected directory to an enclosing root.
  static Future<String?> gitRootForDirectory(
    String path, {
    bool searchParents = true,
  }) async {
    final selected = Directory(p.normalize(path));
    if (!p.isAbsolute(path) ||
        p.split(selected.path).any((part) => part.toLowerCase() == '.git') ||
        !p.equals(await selected.resolveSymbolicLinks(), selected.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    var directory = selected;
    while (true) {
      final type = await FileSystemEntity.type(
        p.join(directory.path, '.git'),
        followLinks: false,
      );
      if (type == FileSystemEntityType.link) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      if (type == FileSystemEntityType.directory ||
          type == FileSystemEntityType.file) {
        return directory.path;
      }
      if (await File(p.join(directory.path, 'HEAD')).exists() &&
          await Directory(p.join(directory.path, 'objects')).exists() &&
          await Directory(p.join(directory.path, 'refs')).exists()) {
        throw const AppError(AppErrorCode.gitWorkingTreeRequired);
      }
      final parent = directory.parent;
      if (!searchParents || p.equals(parent.path, directory.path)) return null;
      directory = parent;
    }
  }

  Future<void> _write(String selected, List<WorkspaceEntry> entries) async {
    // A newer app's manifest must survive even when initial load was rejected.
    if (await metadata.exists()) {
      try {
        final data = jsonDecode(await metadata.readAsString());
        if (data['version'] != 1 && data['version'] != 2) {
          throw const AppError(AppErrorCode.invalidInput);
        }
      } on AppError {
        rethrow;
      } catch (_) {
        throw const AppError(AppErrorCode.storageFailed);
      }
    }
    await managed.create(recursive: true);
    final temporary = File('${metadata.path}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({
          'version': 2,
          'active': selected,
          'repositories': [
            for (final e in entries)
              {
                'id': e.id,
                'label': e.label,
                if (e.externalPath != null) 'externalPath': e.externalPath,
              },
          ],
        }),
        flush: true,
      );
      await temporary.rename(metadata.path);
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<DocumentStore> select(String id) => local.queue.run(() async {
    final selected = store(id);
    await _validateSelection(selected);
    await _write(id, _entries);
    activeId = id;
    return selected;
  });

  /// Registers an existing directory without copying or owning its contents.
  Future<DocumentStore> openDirectory(String path) => local.queue.run(() async {
    if (!p.isAbsolute(path)) throw const AppError(AppErrorCode.invalidPath);
    final directory = Directory(p.normalize(path));
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final canonical = await directory.resolveSymbolicLinks();
    final clone = _entries
        .where(
          (entry) =>
              entry.externalPath == null &&
              p.equals(p.join(managed.path, entry.id), canonical),
        )
        .firstOrNull;
    if (clone != null && p.equals(directory.path, canonical)) {
      await _validateSelection(store(clone.id));
      await _write(clone.id, _entries);
      activeId = clone.id;
      return store(clone.id);
    }
    if (!p.equals(canonical, directory.path) ||
        p.split(canonical).any((s) => s.toLowerCase() == '.git') ||
        p.isWithin(managed.path, canonical) ||
        p.isWithin(canonical, managed.absolute.path) ||
        p.equals(managed.path, canonical)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (p.equals(local.root.absolute.path, canonical)) {
      await _write('local', _entries);
      activeId = 'local';
      return local;
    }
    final matches = _entries.where(
      (e) => e.externalPath != null && p.equals(e.externalPath!, canonical),
    );
    final entry = matches.isNotEmpty
        ? matches.first
        : WorkspaceEntry(
            'repo-external-${DateTime.now().microsecondsSinceEpoch}-${_entries.length}',
            p.basename(canonical),
            externalPath: canonical,
          );
    final next = matches.isNotEmpty ? _entries.toList() : [..._entries, entry];
    await _write(entry.id, next);
    _entries
      ..clear()
      ..addAll(next);
    activeId = entry.id;
    return store(entry.id);
  });
  Future<DocumentStore> importRepository(
    String url,
    RemoteAccess access, {
    RemoteCancellation? cancellation,
  }) async {
    RemoteAddress.parse(url);
    await managed.create(recursive: true);
    final target = await managed.createTemp('repo-');
    final imported = DocumentStore(target, local.queue);
    // Failed/cancelled clones are removed only from this newly owned directory.
    try {
      await RemoteRepositoryService(imported)
          .clone(url, access, cancellation: cancellation);
      checkRemoteCancellation(cancellation?.path);
    } catch (_) {
      // Only this freshly-created, private clone is owned by this operation.
      if (p.isWithin(managed.absolute.path, target.absolute.path) &&
          p.basename(target.path).startsWith('repo-') &&
          p.equals(await target.resolveSymbolicLinks(), target.absolute.path)) {
        await target.delete(recursive: true);
      }
      rethrow;
    }
    final id = p.basename(target.path);
    final parsed = url.replaceAll(RegExp(r'[/]+$'), '');
    final label = parsed
        .split(RegExp(r'[/ :]'))
        .last
        .replaceFirst(RegExp(r'\.git$'), '');
    final entry = WorkspaceEntry(id, label);
    await local.queue.run(() async {
      await _write(id, [..._entries, entry]);
      _entries.add(entry);
      activeId = id;
    });
    return imported;
  }
}
