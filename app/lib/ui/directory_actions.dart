part of '../main.dart';

extension _DirectoryActions on _HomeState {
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
      revealParents(target);
    }
    await refresh();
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
    } else {
      final store = workspaces.store(id);
      final next = relative.substring(0, relative.lastIndexOf('/') + 1) + name;
      workspaces.checkDirectoryRename(store, relative, next);
      if (sessions.keys.any((path) => path.startsWith('$next/'))) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      final affected = Map.of(sessions)
        ..removeWhere((path, _) => !path.startsWith('$relative/'));
      final dirty = affected.values.where((session) => session.dirty);
      if (dirty.isNotEmpty) {
        if (!await confirm(s.get('saveBeforeFileAction'))) return;
        for (final session in dirty.toList()) {
          await store.save(session);
        }
      }
      await draftBackup.flush();
      final from = p.join(store.root.absolute.path, relative);
      final to = p.join(store.root.absolute.path, next);
      if ((await draftStore.list(store)).any((draft) {
        final file = draft.localPath;
        return file != null && (p.isWithin(from, file) || p.isWithin(to, file));
      })) {
        throw const AppError(AppErrorCode.unsavedDocuments);
      }
      await store.renameDirectory(relative, name, affected.values);
      if (!mounted) return;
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
      for (final chat in rootChats) {
        chat.renameDirectory(relative, next);
      }
    }
    if (mounted) await refresh();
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
      if (busy) {
        scheduleTrashCleanup(retry: true);
      } else {
        run(expireDirectories);
      }
    });
  }

  Future<void> expireDirectories() async {
    final before = workspaces.trash;
    try {
      final count = before.length;
      if (count == 0) return;
      await workspaces.cleanExpired();
      if (mounted && count != workspaces.trash.length) await refresh();
    } finally {
      if (mounted) {
        final remaining = workspaces.trash.map((t) => t.id).toSet();
        for (final item in before.where((t) => !remaining.contains(t.id))) {
          discardDirectoryChats(item.id);
        }
      }
      scheduleTrashCleanup(
        retry: workspaces.trash.any(
          (t) => !t.expiresAt.isAfter(DateTime.now()),
        ),
      );
    }
  }

  Widget directoryActions(
    String id,
    String relative,
    String label,
    Widget child,
  ) {
    return entryContextMenu(
      child,
      [
        'newDirectory',
        'new',
        relative.isEmpty ? 'renameWorkspace' : 'rename',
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
        if (action == openLocationAction) {
          final directory = await workspaces
              .store(id)
              .resolveDirectory(relative);
          await openInFileManager(directory);
          return;
        }
        final recycle = action == 'delete';
        final path = (await workspaces.store(id).resolveDirectory(relative))
            .path;
        if (!mounted ||
            (recycle &&
                !await confirm(
                  s.get('recyclePrompt').replaceAll('{path}', path),
                ))) {
          return;
        }
        bool includes(String absolute) =>
            p.equals(path, absolute) || p.isWithin(path, absolute);
        final switching = includes(activeStore.root.absolute.path);
        bool affected(String key) {
          final link = linkedDocuments[key];
          if (link != null) return !link.isContentUri && includes(link.source);
          return includes(p.join(activeStore.root.absolute.path, key));
        }

        await draftBackup.flush();
        final affectedKeys = sessions.keys.where(affected).toList();
        if (switching) {
          await requireSavedDocuments();
        } else if (affectedKeys.any((k) => sessions[k]!.dirty)) {
          throw const AppError(AppErrorCode.unsavedDocuments);
        }
        for (final entry in workspaces.entries) {
          final store = workspaces.store(entry.id);
          final root = store.root.absolute.path;
          if (!includes(root) && !p.isWithin(root, path)) continue;
          final drafts = await draftStore.list(store);
          if (drafts.any(
            (d) => d.localPath != null && includes(d.localPath!),
          )) {
            throw const AppError(AppErrorCode.unsavedDocuments);
          }
        }
        final oldId = workspaces.activeId;
        await workspaces.hideDirectory(
          id,
          relative,
          recycle: recycle,
          label: label,
        );
        if (!mounted) return;
        final trashId = recycle
            ? workspaces.trash.firstWhere((t) => p.equals(t.original, path)).id
            : null;
        hideDirectoryChats(path, trashId);
        if (oldId != workspaces.activeId) {
          releaseSessions();
          activateStore(workspaces.store(workspaces.activeId));
        } else {
          if (!activeChat.available) {
            activeChat = chatForRoot(activeStore.root.absolute.path);
          }
          rebuild(() {
            for (final key in affectedKeys) {
              releaseDocument(key);
            }
            navigationRevision++;
          });
        }
        scheduleTrashCleanup();
        await refresh();
      },
    );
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
                onPressed: busy
                    ? null
                    : () => run(() async {
                        if (!await confirm(s.get('emptyTrashPrompt'))) return;
                        Object? failure;
                        for (final item in items) {
                          try {
                            await workspaces.purgeDirectory(item.id);
                            if (mounted) discardDirectoryChats(item.id);
                          } on Object catch (e) {
                            failure = e;
                          }
                        }
                        scheduleTrashCleanup();
                        if (failure != null) throw failure;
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
                enabled: !busy,
                onSelected: (action) => run(() async {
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
                  await refresh();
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
