part of 'workspace_manager.dart';

bool _contains(String parent, String path) =>
    p.equals(parent, path) || p.isWithin(parent, path);

class TrashDirectory {
  const TrashDirectory._(
    this.id,
    this.workspaceId,
    this._quarantineParent,
    this.original,
    this.label,
    this.deletedAt,
    this.purging,
  );
  final String id;
  final String workspaceId;
  final String _quarantineParent;
  final String original;
  final String label;
  final DateTime deletedAt;
  final bool purging;
  DateTime get expiresAt => deletedAt.add(const Duration(days: 30));
  Directory get _payload =>
      Directory(p.join(_quarantineParent, '.starmd-trash-$id'));
  Map<String, Object> toJson() => {
    'id': id,
    'original': original,
    'workspace': workspaceId,
    'label': label,
    'deletedAt': deletedAt.toUtc().toIso8601String(),
    'purging': purging,
  };
}

class _DirectoryCatalog {
  const _DirectoryCatalog([this.hidden = const [], this.trash = const []]);
  final List<String> hidden;
  final List<TrashDirectory> trash;
  bool get isEmpty => hidden.isEmpty && trash.isEmpty;
  Map<String, Object> toJson() => {
    'hidden': hidden,
    'trash': trash.map((t) => t.toJson()).toList(),
  };

  factory _DirectoryCatalog.read(
    Map<String, dynamic> data,
    WorkspaceManager manager,
  ) {
    final hidden = List<String>.from(data['hidden'] as List);
    final trash = <TrashDirectory>[];
    for (final row in data['trash'] as List) {
      final owner = manager._registered.firstWhere(
        (e) => e.id == row['workspace'],
      );
      final root = manager._path(owner);
      if (!_contains(root, row['original'] as String)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final t = TrashDirectory._(
        row['id'] as String,
        owner.id,
        manager._quarantineParent(root),
        row['original'] as String,
        row['label'] as String,
        DateTime.parse(row['deletedAt'] as String).toUtc(),
        row['purging'] as bool,
      );
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(t.id) ||
          trash.any((other) => other.id == t.id)) {
        throw const AppError(AppErrorCode.invalidInput);
      }
      trash.add(t);
    }
    for (final path in [...hidden, ...trash.map((t) => t.original)]) {
      if (!p.isAbsolute(path) ||
          !p.equals(path, p.normalize(path)) ||
          !manager._registered.any((e) {
            final root = manager._path(e);
            return p.equals(root, path) ||
                (p.isWithin(root, path) &&
                    DocumentStore.validRelativePath(
                      p.split(p.relative(path, from: root)).join('/'),
                    ));
          }) ||
          _contains(path, manager.managed.absolute.path)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
    }
    return _DirectoryCatalog(hidden, trash);
  }
}

extension WorkspaceDirectories on WorkspaceManager {
  // Keep recoverable files outside the working tree so Git cannot stage them.
  String _quarantineParent(String root) =>
      p.equals(p.rootPrefix(root), p.rootPrefix(managed.absolute.path))
      ? managed.absolute.path
      : p.dirname(root);

  /// A manifest intent precedes the same-volume rename. Only the generated
  /// payload name may be erased, even if the original path has been reused.
  Future<void> hideDirectory(
    String workspaceId,
    String relative, {
    required bool recycle,
    required String label,
    void Function()? beforeWrite,
    DateTime? now,
  }) => _transaction(() async {
    final owner = store(workspaceId);
    await _validateSelection(owner);
    final target = await owner.resolveDirectory(relative);
    final path = target.absolute.path;
    if (!await target.exists() ||
        isHidden(path) ||
        _contains(path, managed.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (trash.any((t) => _contains(path, t.original))) {
      throw const AppError(AppErrorCode.directoryContainsTrash);
    }
    final nextEntries = [..._entries];
    var selected = activeId;
    if (_contains(path, store(activeId).root.absolute.path)) {
      final other = entries
          .where((e) => !_contains(path, _path(e)) && e.id == 'local')
          .firstOrNull;
      if (other != null) {
        selected = other.id;
      } else {
        await managed.create(recursive: true);
        final inbox = await managed.createTemp('repo-inbox-');
        selected = p.basename(inbox.path);
        nextEntries.add(WorkspaceEntry(selected, p.basename(local.root.path)));
      }
    }
    final oldCatalog = _catalog;
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final item = TrashDirectory._(
      id,
      workspaceId,
      _quarantineParent(owner.root.absolute.path),
      path,
      label,
      (now ?? DateTime.now()).toUtc(),
      false,
    );
    if (recycle &&
        await FileSystemEntity.type(item._payload.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw const AppError(AppErrorCode.pathAlreadyExists);
    }
    final next = recycle
        ? _DirectoryCatalog(_catalog.hidden, [...trash, item])
        : _DirectoryCatalog([..._catalog.hidden, path], trash);
    // Publish visibility together with the fallback selection after the move.
    beforeWrite?.call();
    await _write(selected, nextEntries, catalog: next, publishCatalog: false);
    if (recycle) {
      try {
        await target.rename(item._payload.path);
      } on FileSystemException {
        await _write(activeId, _entries, catalog: oldCatalog);
        throw const AppError(AppErrorCode.storageFailed);
      }
    }
    _entries
      ..clear()
      ..addAll(nextEntries);
    _catalog = next;
    activeId = selected;
  });

  Future<FileSystemEntityType> _payloadType(TrashDirectory t) async {
    final parent = t._payload.parent;
    if (!p.equals(await parent.resolveSymbolicLinks(), parent.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final type = await FileSystemEntity.type(
      t._payload.path,
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound &&
        (type != FileSystemEntityType.directory ||
            !p.equals(
              await t._payload.resolveSymbolicLinks(),
              t._payload.absolute.path,
            ))) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return type;
  }

  Future<void> restoreDirectory(String id, {DateTime? now}) =>
      _transaction(() async {
        final t = trash.firstWhere((t) => t.id == id);
        if (t.purging || !(now ?? DateTime.now()).isBefore(t.expiresAt)) {
          throw const AppError(AppErrorCode.trashExpired);
        }
        if (await _payloadType(t) != FileSystemEntityType.directory) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        if (await FileSystemEntity.type(t.original, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const AppError(AppErrorCode.pathAlreadyExists);
        }
        final parent = Directory(p.dirname(t.original));
        if (!p.equals(await parent.resolveSymbolicLinks(), parent.path)) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        await t._payload.rename(t.original);
        await _forget(t, activeId);
      });

  Future<void> purgeDirectory(String id) => _purges.putIfAbsent(
    id,
    () => _purge(id).whenComplete(() {
      _purges.remove(id);
    }),
  );

  Future<void> _purge(String id) async {
    final item = await _transaction(() async {
      final existing = trash.firstWhere((t) => t.id == id);
      if (existing.purging) return existing;
      await _payloadType(existing);
      final marked = TrashDirectory._(
        existing.id,
        existing.workspaceId,
        existing._quarantineParent,
        existing.original,
        existing.label,
        existing.deletedAt,
        true,
      );
      await _write(
        activeId,
        _entries,
        catalog: _DirectoryCatalog(_catalog.hidden, [
          for (final t in trash) t.id == id ? marked : t,
        ]),
      );
      return marked;
    });
    // The durable intent prevents restoration. Only the generated payload
    // is erased here, outside the workspace/manifest write queue.
    try {
      if (await _payloadType(item) == FileSystemEntityType.directory) {
        await item._payload.delete(recursive: true);
      }
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
    await _transaction(() => _forget(item, activeId));
  }

  Future<void> _forget(TrashDirectory item, String selected) async {
    final next = [..._entries];
    final hidden = [..._catalog.hidden];
    if (item.purging) {
      next.removeWhere((e) => _contains(item.original, _path(e)));
      hidden.removeWhere((h) => _contains(item.original, h));
      if (p.equals(item.original, local.root.absolute.path)) {
        hidden.add(item.original);
      }
    }
    await _write(
      selected,
      next,
      catalog: _DirectoryCatalog(
        hidden,
        trash.where((t) => t.id != item.id).toList(),
      ),
    );
    _entries
      ..clear()
      ..addAll(next);
  }

  Future<void> cleanExpired({DateTime? now}) async {
    Object? failure;
    for (final item in trash) {
      if (item.purging || !(now ?? DateTime.now()).isBefore(item.expiresAt)) {
        try {
          await purgeDirectory(item.id);
        } on Object catch (e) {
          failure = e;
        }
      }
    }
    if (failure != null) throw failure;
  }

  Future<void> _recoverTrash(String selected) async {
    for (final t in trash) {
      // An interrupted move or completed restore has no quarantined payload.
      // An offline external volume must keep its recovery record.
      if (!t.purging &&
          await Directory(t.original).exists() &&
          await _payloadType(t) == FileSystemEntityType.notFound) {
        await _forget(t, selected);
      }
    }
  }
}
