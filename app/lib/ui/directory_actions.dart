part of '../main.dart';

extension _DirectoryActions on _HomeState {
  bool directoryLocked(String absolute) => directoryTasks.any(
    (path) => p.equals(path, absolute) || p.isWithin(path, absolute),
  );

  bool directoryOverlaps(String absolute) =>
      directoryLocked(absolute) ||
      directoryTasks.any((path) => p.isWithin(absolute, path));

  bool documentLocked(String key) {
    final root = activeStore.root.absolute.path;
    final link = linkedDocuments[key];
    return directoryLocked(root) ||
        (link == null
            ? directoryLocked(p.join(root, key))
            : !link.isContentUri && directoryLocked(link.source));
  }

  bool get repositoryLocked =>
      directoryOverlaps(activeStore.root.absolute.path);

  void guardRepository() {
    if (repositoryLocked) throw const AppError(AppErrorCode.repositoryBusy);
  }

  Future<void> backgroundDirectoryAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stack) {
      widget.diagnostics?.record(DiagnosticStage.background, error, stack);
      if (mounted) {
        showMessage(
          s.error(error is AppError ? error.code : AppErrorCode.storageFailed),
        );
      }
    }
  }

  Future<void> createInDirectory(
    String id,
    String relative,
    String action, {
    bool allowPath = false,
  }) async {
    final folder = action == 'newDirectory';
    final prefix = relative.isEmpty ? '' : '$relative/';
    final values = await form(
      [folder ? 'directoryName' : 'filename'],
      initial: allowPath && !folder ? [prefix] : null,
      validate: (values) =>
          DocumentStore.validRelativePath(values.single) &&
              (allowPath || !values.single.contains('/'))
          ? null
          : s.error(AppErrorCode.invalidPath),
    );
    if (values == null || !mounted) return;
    final store = workspaces.store(id);
    var target = allowPath && !folder
        ? values.single
        : '$prefix${values.single}';
    if (directoryLocked(p.join(store.root.path, target))) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    if (workspaces.isHidden(p.join(store.root.path, target))) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (folder) {
      await store.createDirectory(target);
    } else {
      target = await store.createDocument(target);
    }
    if (!mounted) return;
    if (id == workspaces.activeId) {
      workspaceRootExpanded = true;
      if (folder) showEmptyFolders = true;
      revealParents(target);
    }
    if (id == workspaces.activeId) {
      await refreshChanged([target], waitForIndex: folder);
    }
    if (mounted &&
        (id != workspaces.activeId ||
            (!folder &&
                !DocumentStore.validRelativePath(
                  target,
                  markdownOnly: true,
                )))) {
      showMessage(s.get('createdEntry').replaceAll('{path}', target));
    }
  }

  Future<void> renameTreeDirectory(
    String id,
    String relative,
    String label,
  ) async {
    final values = await form(
      ['directoryName'],
      initial: [label],
      validate: (values) =>
          DocumentStore.validRelativePath(values.single) &&
              !values.single.contains('/')
          ? null
          : s.error(AppErrorCode.invalidPath),
    );
    if (values == null || !mounted || values.single == label) return;
    final name = values.single;
    if (relative.isEmpty) {
      await workspaces.renameLabel(id, name);
      if (mounted) await refreshChanged([]);
      return;
    }
    final next = relative.substring(0, relative.lastIndexOf('/') + 1) + name;
    await relocateTreeDirectory(id, relative, next);
  }

  void Function() workspaceToolGuard(
    ChatRequest request,
    void Function() checkCurrent,
  ) {
    final store = activeStore;
    final id = workspaces.activeId;
    final chat = activeChat;
    void check() {
      checkCurrent();
      if (!mounted ||
          !identical(chat, activeChat) ||
          !chat.ownsRequest(request) ||
          id != workspaces.activeId ||
          !identical(store, activeStore)) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    }

    check();
    return check;
  }

  Future<bool> runDirectoryTool(
    ChatRequest request,
    DirectoryCommand command,
    void Function() checkCurrent,
  ) async {
    final check = workspaceToolGuard(request, checkCurrent);
    final store = activeStore;
    final id = workspaces.activeId;
    final chat = activeChat;
    final path = command.path;
    final absolute = p.join(store.root.absolute.path, path);
    if (workspaces.isHidden(absolute)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (busy || directoryOverlaps(absolute)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    switch (command.operation) {
      case DirectoryOperation.create:
        rebuild(() => directoryTasks.add(absolute));
        try {
          await store.createDirectory(path, beforeWrite: check);
          if (mounted && identical(store, activeStore)) {
            workspaceRootExpanded = true;
            showEmptyFolders = true;
            revealParents(path);
            await backgroundDirectoryAction(
              () => refreshChanged([path], waitForIndex: true),
            );
          }
        } finally {
          if (mounted) rebuild(() => directoryTasks.remove(absolute));
        }
      case DirectoryOperation.move:
      case DirectoryOperation.rename:
        await relocateTreeDirectory(
          id,
          path,
          command.destination!,
          beforeWrite: check,
          owner: request,
        );
      case DirectoryOperation.delete:
        final target = await store.resolveDirectory(path);
        if (!await target.exists()) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        check();
        return hideTreeDirectory(
          id,
          path,
          p.posix.basename(path),
          recycle: true,
          beforeWrite: check,
          cancelled: chat.cancellationOf(request),
          onHidden: () => chat.retireDeletedDirectory(request, path),
        );
    }
    return true;
  }

  Future<void> relocateTreeDirectory(
    String id,
    String relative,
    String next, {
    void Function()? beforeWrite,
    ChatRequest? owner,
  }) async {
    final store = workspaces.store(id);
    final root = store.root.absolute.path;
    final from = p.join(root, relative);
    final to = p.join(root, next);
    if (directoryOverlaps(from) || directoryOverlaps(to)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    workspaces.checkDirectoryRename(store, relative, next);
    final affected = <String, DocumentSession>{};
    if (id == workspaces.activeId) {
      for (final entry in sessions.entries) {
        if (linkedDocuments.containsKey(entry.key)) continue;
        final file = p.join(root, entry.key);
        if (p.isWithin(from, file)) {
          affected[entry.key] = entry.value;
        } else if (p.isWithin(to, file)) {
          throw const AppError(AppErrorCode.pathAlreadyExists);
        }
      }
    }
    rebuild(() => directoryTasks.addAll([from, to]));
    try {
      await draftBackup.flush();
      final previous = <DocumentDraft>[];
      for (final draft in await draftStore.list(store)) {
        final file = draft.localPath;
        if (file == null || !(p.isWithin(from, file) || p.isWithin(to, file))) {
          continue;
        }
        final session = affected[draft.path];
        if (session == null || !session.dirty || session.text != draft.text) {
          throw const AppError(AppErrorCode.unsavedDocuments);
        }
        previous.add(draft);
      }
      await store.moveDirectory(
        relative,
        next,
        affected.values,
        beforeWrite: () {
          beforeWrite?.call();
          workspaces.checkDirectoryRename(store, relative, next);
        },
      );
      if (!mounted || id != workspaces.activeId) return;
      for (final entry in affected.entries) {
        final oldPath = entry.key, newPath = entry.value.path;
        rekeyOpenDocument(oldPath, newPath);
        if (selected == oldPath) selected = newPath;
      }
      final moved = expanded
          .where((path) => path.startsWith('$relative/'))
          .toList();
      expanded.removeAll(moved);
      expanded.addAll(
        moved.map((path) => '$next${path.substring(relative.length)}'),
      );
      workspaceRootExpanded = true;
      if (browser?.hasMarkdown(relative) != true) showEmptyFolders = true;
      revealParents(next);
      for (final chat in rootChats) {
        chat.renameDirectory(relative, next, owner: owner);
      }
      // The path-change notification backs up the unchanged dirty buffers at
      // their new paths. Keep old backups until the new copies are durable.
      if (previous.isNotEmpty) {
        await backgroundDirectoryAction(() async {
          await draftBackup.flush();
          for (final draft in previous) {
            if (!draft.identifies(store, affected[draft.path]!.path)) {
              await draftStore.discard(draft);
            }
          }
        });
      }
      await backgroundDirectoryAction(
        () => refreshChanged([relative, next], waitForIndex: true),
      );
    } finally {
      if (mounted) rebuild(() => directoryTasks.removeAll([from, to]));
    }
  }

  void hideDirectoryChats(String path, String? trashId) {
    final chats = {...conversations.values, ...inactiveChats};
    for (final chat in chats.where((c) => c.belongsToDirectory(path))) {
      chat.hideWithDirectory(trashId: trashId);
      if (identical(conversations[chat.workspace], chat)) {
        conversations.remove(chat.workspace);
        inactiveChats.insert(0, chat);
      }
    }
  }

  void discardDirectoryChats(String id) {
    inactiveChats.removeWhere((chat) {
      if (chat.trashId != id) return false;
      chat.dispose();
      return true;
    });
    scheduleHistorySave(immediate: true);
  }

  void scheduleTrashCleanup({bool retry = false}) {
    trashTimer?.cancel();
    if (!mounted || workspaces.trash.isEmpty) return;
    final deadline = workspaces.trash
        .map((t) => t.expiresAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final delay = deadline.difference(DateTime.now());
    trashTimer = Timer(retry ? const Duration(minutes: 1) : delay, () {
      unawaited(backgroundDirectoryAction(expireDirectories));
    });
  }

  Future<void> expireDirectories() async {
    try {
      final now = DateTime.now();
      await purgeItems(
        workspaces.trash.where((t) => t.purging || !t.expiresAt.isAfter(now)),
      );
    } finally {
      scheduleTrashCleanup(
        retry: workspaces.trash.any(
          (t) => !t.expiresAt.isAfter(DateTime.now()),
        ),
      );
    }
  }

  Future<void> purgeItems(Iterable<TrashDirectory> candidates) async {
    final items = candidates.where((t) => !trashTasks.contains(t.id)).toList();
    if (items.isEmpty || !mounted) return;
    rebuild(() => trashTasks.addAll(items.map((t) => t.id)));
    Object? failure;
    final removed = <String>[];
    try {
      for (final item in items) {
        try {
          await workspaces.purgeDirectory(item.id);
          removed.add(item.original);
          if (mounted) discardDirectoryChats(item.id);
        } catch (error) {
          failure = error;
        }
      }
      if (mounted && removed.isNotEmpty) {
        final root = activeStore.root.absolute.path;
        await refreshChanged([
          for (final path in removed)
            if (p.isWithin(root, path))
              p.split(p.relative(path, from: root)).join('/'),
        ]);
      }
      if (failure != null) throw failure;
    } finally {
      if (mounted) rebuild(() => trashTasks.removeAll(items.map((t) => t.id)));
    }
  }

  Widget directoryActions(
    String id,
    String relative,
    String label,
    Widget child,
  ) {
    if (directoryLocked(
      p.join(workspaces.store(id).root.absolute.path, relative),
    )) {
      return child;
    }
    return entryContextMenu(
      child,
      [
        'newDirectory',
        'new',
        relative.isEmpty ? 'renameWorkspace' : 'rename',
        if (relative.isNotEmpty && id == workspaces.activeId) 'moveFile',
        openLocationAction,
        'removeDirectory',
        'delete',
      ],
      (action) async {
        if (action == 'newDirectory' || action == 'new') {
          await createInDirectory(id, relative, action);
          return;
        }
        if (action == 'rename' || action == 'renameWorkspace') {
          await renameTreeDirectory(id, relative, label);
          return;
        }
        if (action == 'moveFile') {
          final parent = await chooseTargetDirectory(exclude: relative);
          if (parent == null || !mounted) return;
          final next = p.posix.join(parent, p.posix.basename(relative));
          if (relative != next) await relocateTreeDirectory(id, relative, next);
          return;
        }
        if (action == openLocationAction) {
          final directory = await workspaces
              .store(id)
              .resolveDirectory(relative);
          await openInFileManager(directory);
          return;
        }
        await hideTreeDirectory(
          id,
          relative,
          label,
          recycle: action == 'delete',
        );
      },
      background: const {'delete', 'removeDirectory'},
    );
  }

  Future<bool> hideTreeDirectory(
    String id,
    String relative,
    String label, {
    required bool recycle,
    void Function()? beforeWrite,
    void Function()? onHidden,
    Future<void>? cancelled,
  }) async {
    final store = workspaces.store(id);
    final path = p.normalize(p.join(store.root.absolute.path, relative));
    if (recycle &&
        !await confirm(
          s.get('recyclePrompt').replaceAll('{path}', path),
          cancelled: cancelled,
        )) {
      return false;
    }
    beforeWrite?.call();
    if (!mounted || busy || directoryOverlaps(path)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    bool includes(String absolute) =>
        p.equals(path, absolute) || p.isWithin(path, absolute);
    bool affected(String key) {
      final link = linkedDocuments[key];
      return link == null
          ? includes(p.join(activeStore.root.absolute.path, key))
          : !link.isContentUri && includes(link.source);
    }

    rebuild(() => directoryTasks.add(path));
    try {
      final canonical = await store.resolveDirectory(relative);
      if (!p.equals(canonical.absolute.path, path)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      await draftBackup.flush();
      // A linked document in another project can refer into this subtree.
      final drafts = await draftStore.listAll();
      if (drafts.any(
        (draft) =>
            includes(draft.root) ||
            (draft.localPath != null && includes(draft.localPath!)),
      )) {
        throw const AppError(AppErrorCode.unsavedDocuments);
      }
      if (!mounted) return false;
      if (sessions.entries.any(
        (entry) =>
            entry.value.dirty &&
            (includes(activeStore.root.absolute.path) || affected(entry.key)),
      )) {
        throw const AppError(AppErrorCode.unsavedDocuments);
      }
      await workspaces.hideDirectory(
        id,
        relative,
        recycle: recycle,
        label: label,
        beforeWrite: beforeWrite,
      );
      onHidden?.call();
      if (!mounted) return true;
      final trashId = workspaces.trash
          .where((t) => p.equals(t.original, path))
          .firstOrNull
          ?.id;
      hideDirectoryChats(path, trashId);
      for (final chat in {...conversations.values, ...inactiveChats}) {
        if (chat.available && p.isWithin(chat.workspace, path)) {
          chat.detachDirectory(
            p.split(p.relative(path, from: chat.workspace)).join('/'),
          );
        }
      }
      final root = activeStore.root.absolute.path;
      if (includes(root)) {
        releaseSessions();
        activateStore(workspaces.store(workspaces.activeId));
        await refresh();
      } else {
        rebuild(() {
          if (!activeChat.available) activeChat = chatForRoot(root);
          for (final key in sessions.keys.where(affected).toList()) {
            releaseDocument(key);
          }
        });
        await backgroundDirectoryAction(
          () => refreshChanged([
            if (p.isWithin(root, path))
              p.split(p.relative(path, from: root)).join('/'),
          ], waitForIndex: true),
        );
      }
      scheduleTrashCleanup();
      return true;
    } finally {
      if (mounted) rebuild(() => directoryTasks.remove(path));
    }
  }

  Widget trashPage() {
    final items = workspaces.trash.reversed.toList();
    return page(
      ListView(
        children: [
          if (items.isEmpty)
            ListTile(title: Text(s.get('trashEmpty')))
          else
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                icon: const Icon(Icons.delete_sweep_outlined),
                label: Text(s.get('emptyTrash')),
                onPressed: busy || items.every((t) => trashTasks.contains(t.id))
                    ? null
                    : () => backgroundDirectoryAction(() async {
                        if (!await confirm(s.get('emptyTrashPrompt'))) return;
                        await purgeItems(items);
                        scheduleTrashCleanup();
                      }),
              ),
            ),
          for (final t in items)
            ListTile(
              key: ValueKey(t.id),
              title: Text(t.label),
              subtitle: Text(
                "${t.original}\n${s.get('keptUntil').replaceAll('{date}', MaterialLocalizations.of(context).formatMediumDate(t.expiresAt.toLocal()))}",
              ),
              trailing: PopupMenuButton<String>(
                key: ValueKey('trash-actions:${t.original}'),
                enabled: !busy && !trashTasks.contains(t.id),
                onSelected: (action) => backgroundDirectoryAction(() async {
                  if (!trashTasks.add(t.id)) return;
                  rebuild(() {});
                  try {
                    if (action == 'restoreDirectory') {
                      await workspaces.restoreDirectory(t.id);
                      if (!mounted) return;
                      for (final chat in inactiveChats) {
                        chat.restoreWithDirectory(t.id);
                      }
                    } else {
                      if (!await confirm(
                        s.get('purgePrompt').replaceAll('{path}', t.original),
                      )) {
                        return;
                      }
                      await workspaces.purgeDirectory(t.id);
                      if (mounted) discardDirectoryChats(t.id);
                    }
                    scheduleTrashCleanup();
                    final root = activeStore.root.absolute.path;
                    await refreshChanged([
                      if (p.isWithin(root, t.original))
                        p.split(p.relative(t.original, from: root)).join('/'),
                    ]);
                  } finally {
                    if (mounted) rebuild(() => trashTasks.remove(t.id));
                  }
                }),
                itemBuilder: (_) => [
                  if (!t.purging && DateTime.now().isBefore(t.expiresAt))
                    PopupMenuItem(
                      value: 'restoreDirectory',
                      child: Text(s.get('restoreDirectory')),
                    ),
                  PopupMenuItem(
                    value: 'purgeDirectory',
                    child: Text(s.get('purgeDirectory')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
