import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../git/remote_access.dart';
import '../git/remote_cancellation.dart';
import '../git/remote_repository_service.dart';
import 'document_store.dart';

part 'workspace_trash.dart';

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
  String _localLabel = '';
  List<WorkspaceEntry> get entries =>
      List.unmodifiable(_registered.where((e) => !isHidden(_path(e))));
  Iterable<WorkspaceEntry> get _registered => [
    WorkspaceEntry('local', _localLabel),
    ..._entries,
  ];

  /// Absolute roots of all registered worktrees, including hidden entries.
  Iterable<String> get workspaceRoots => _registered.map(_path);

  /// Check a local path before granting access to a selected file.
  /// File resolution separately rejects symbolic links.
  bool isPrivateBackup(String absolutePath) =>
      _contains(p.join(managed.absolute.path, 'backups'), absolutePath);

  WorkspaceEntry? entryForRoot(String root) =>
      _registered.where((entry) => p.equals(_path(entry), root)).firstOrNull;

  String _path(WorkspaceEntry e) => e.id == 'local'
      ? local.root.absolute.path
      : e.externalPath ?? p.join(managed.absolute.path, e.id);
  _DirectoryCatalog _catalog = const _DirectoryCatalog();
  List<TrashDirectory> get trash => List.unmodifiable(_catalog.trash);
  bool isHidden(String path) =>
      _catalog.hidden.any((h) => _contains(h, path)) ||
      trash.any((t) => _contains(t.original, path));

  /// Managed clones are projects. A registered external folder can also be
  /// a Git checkout, including a linked worktree with a .git file.
  Future<Set<String>> projectIds() async {
    final projects = <String>{};
    for (final entry in entries) {
      final external = entry.id == 'local'
          ? local.root.path
          : entry.externalPath;
      if (external == null && !entry.id.startsWith('repo-inbox-')) {
        projects.add(entry.id);
      } else {
        final type = await FileSystemEntity.type(
          p.join(external ?? _path(entry), '.git'),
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

  final _purges = <String, Future<void>>{};
  String? _manifestBaseline;

  Future<T> _transaction<T>(
    Future<T> Function() action, {
    bool loading = false,
  }) => local.queue.run(() async {
    RandomAccessFile? lock;
    try {
      await managed.create(recursive: true);
      if (!p.equals(
        await managed.resolveSymbolicLinks(),
        managed.absolute.path,
      )) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final lockFile = File('${metadata.path}.lock');
      for (final file in [metadata, lockFile]) {
        if (await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.link) {
          throw const AppError(AppErrorCode.invalidPath);
        }
      }
      lock = await lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      final raw = await metadata.exists()
          ? await metadata.readAsString()
          : null;
      if (raw != null &&
          !const [1, 2, 3].contains(jsonDecode(raw)['version'])) {
        throw const AppError(AppErrorCode.invalidInput);
      }
      if (!loading && _manifestBaseline != raw) {
        throw const AppError(AppErrorCode.workspaceCatalogChanged);
      }
      return await action();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    } on FormatException {
      throw const AppError(AppErrorCode.invalidInput);
    } finally {
      await lock?.close();
    }
  });

  Future<DocumentStore> load() => _transaction(() async {
    if (await metadata.exists()) {
      try {
        final raw = await metadata.readAsString();
        final data = jsonDecode(raw) as Map<String, dynamic>;
        if (data['version'] != 1 &&
            data['version'] != 2 &&
            data['version'] != 3) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        final loaded = <WorkspaceEntry>[];
        _localLabel = data['localLabel'] as String? ?? '';
        for (final row in data['repositories'] as List) {
          final id = row['id'] as String;
          if (!RegExp(r'^repo-[a-zA-Z0-9_-]+$').hasMatch(id)) {
            throw const AppError(AppErrorCode.invalidPath);
          }
          final externalPath = data['version'] != 1
              ? row['externalPath'] as String?
              : null;
          if (loaded.any((e) => e.id == id) ||
              (externalPath != null &&
                  (!p.isAbsolute(externalPath) ||
                      _contains(externalPath, managed.absolute.path) ||
                      isPrivateBackup(externalPath)))) {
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
        _catalog = data['version'] == 3
            ? _DirectoryCatalog.read(data, this)
            : const _DirectoryCatalog();
        _manifestBaseline = raw;
        await _recoverTrash(selected);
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
  }, loading: true);

  Future<void> _validateSelection(DocumentStore selected) async {
    final root = selected.root.absolute.path;
    if (p.isWithin(root, managed.absolute.path) ||
        p.equals(root, managed.absolute.path) ||
        p.split(root).any(_reservedRootComponent)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    await selected.resolveDirectory('');
  }

  static bool _reservedRootComponent(String name) =>
      name.toLowerCase() == '.git' ||
      DocumentStore.isInternalDirectoryName(name);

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

  Future<void> _write(
    String selected,
    List<WorkspaceEntry> entries, {
    _DirectoryCatalog? catalog,
    String? localLabel,
    bool publishCatalog = true,
  }) async {
    final next = catalog ?? _catalog;
    await managed.create(recursive: true);
    final temporary = File('${metadata.path}.tmp');
    try {
      final raw = jsonEncode({
        'version': next.isEmpty ? 2 : 3,
        if (!next.isEmpty) ...next.toJson(),
        'active': selected,
        if ((localLabel ?? _localLabel).isNotEmpty)
          'localLabel': localLabel ?? _localLabel,
        'repositories': [
          for (final e in entries)
            {
              'id': e.id,
              'label': e.label,
              if (e.externalPath != null) 'externalPath': e.externalPath,
            },
        ],
      });
      await temporary.writeAsString(raw, flush: true);
      await temporary.rename(metadata.path);
      _manifestBaseline = raw;
      if (publishCatalog) _catalog = next;
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<DocumentStore> select(String id) => _transaction(() async {
    final selected = store(id);
    await _validateSelection(selected);
    await _write(id, _entries);
    activeId = id;
    return selected;
  });

  Future<void> renameLabel(String id, String name) => _transaction(() async {
    store(id);
    if (!DocumentStore.validRelativePath(name) || name.contains('/')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final updated = [
      for (final entry in _entries)
        if (entry.id == id)
          WorkspaceEntry(id, name, externalPath: entry.externalPath)
        else
          entry,
    ];
    await _write(
      activeId,
      updated,
      localLabel: id == 'local' ? name : _localLabel,
    );
    if (id == 'local') _localLabel = name;
    _entries
      ..clear()
      ..addAll(updated);
  });

  void checkDirectoryRename(DocumentStore store, String relative, String next) {
    final from = p.join(store.root.path, relative);
    final to = p.join(store.root.path, next);
    if (trash.any(
      (item) => _contains(from, item.original) || _contains(to, item.original),
    )) {
      throw const AppError(AppErrorCode.directoryContainsTrash);
    }
    if (isHidden(to) ||
        _catalog.hidden.any((h) => _contains(from, h) || _contains(to, h)) ||
        _registered.any(
          (entry) =>
              _contains(from, _path(entry)) || _contains(to, _path(entry)),
        )) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }

  /// Registers an existing directory without copying or owning its contents.
  Future<DocumentStore> openDirectory(
    String path, {
    bool activate = true,
  }) => _transaction(() async {
    if (!p.isAbsolute(path)) throw const AppError(AppErrorCode.invalidPath);
    final directory = Directory(p.normalize(path));
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final canonical = await directory.resolveSymbolicLinks();
    if (p
            .split(canonical)
            .any((part) => part.toLowerCase().startsWith('.starmd-trash-')) ||
        trash.any((t) => _contains(t.original, canonical)) ||
        _catalog.hidden.any((h) => p.isWithin(h, canonical))) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final revealed = _DirectoryCatalog(
      _catalog.hidden.where((h) => !p.equals(h, canonical)).toList(),
      trash,
    );
    final clone = _entries
        .where(
          (entry) =>
              entry.externalPath == null &&
              p.equals(p.join(managed.path, entry.id), canonical),
        )
        .firstOrNull;
    if (clone != null && p.equals(directory.path, canonical)) {
      await _validateSelection(DocumentStore(directory, local.queue));
      await _write(activate ? clone.id : activeId, _entries, catalog: revealed);
      if (activate) activeId = clone.id;
      return store(clone.id);
    }
    if (!p.equals(canonical, directory.path) ||
        p.split(canonical).any(_reservedRootComponent) ||
        p.isWithin(managed.path, canonical) ||
        p.isWithin(canonical, managed.absolute.path) ||
        p.equals(managed.path, canonical)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (p.equals(local.root.absolute.path, canonical)) {
      await _write(activate ? 'local' : activeId, _entries, catalog: revealed);
      if (activate) activeId = 'local';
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
    await _write(activate ? entry.id : activeId, next, catalog: revealed);
    _entries
      ..clear()
      ..addAll(next);
    if (activate) activeId = entry.id;
    return store(entry.id);
  });
  Future<DocumentStore> importRepository(
    String url,
    RemoteAccess access, {
    RemoteCancellation? cancellation,
    String? projectName,
  }) async {
    RemoteAddress.parse(url);
    if (projectName != null &&
        (!DocumentStore.validRelativePath(projectName) ||
            projectName.contains('/'))) {
      throw const AppError(AppErrorCode.invalidInput);
    }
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
    final entry = WorkspaceEntry(id, projectName ?? label);
    await _transaction(() async {
      await _write(id, [..._entries, entry]);
      _entries.add(entry);
      activeId = id;
    });
    return imported;
  }
}
