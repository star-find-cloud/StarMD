part of '../main.dart';

extension _DirectoryActions on _HomeState {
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
    Future<void> menu(Offset position) async {
      if (busy) return;
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      final anchor = overlay.globalToLocal(position);
      final openAction = Platform.isWindows
          ? 'openInExplorer'
          : 'openInFileManager';
      final action = await showMenu<String>(
        context: context,
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        position: RelativeRect.fromRect(
          anchor & Size.zero,
          Offset.zero & overlay.size,
        ),
        items: [
          for (final key in [openAction, 'removeDirectory', 'delete'])
            PopupMenuItem(value: key, child: Text(s.get(key))),
        ],
      );
      if (!mounted || action == null) return;
      await run(() async {
        if (action == openAction) {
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
          if (drafts.any((d) => includes(p.join(root, d.path)))) {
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
          for (final key in affectedKeys) {
            final session = sessions.remove(key)!;
            draftBackup.unbind(session);
            liveControllers.remove(key)?.dispose();
            controllers.remove(key)?.dispose();
            session.dispose();
            if (selected == key) selected = null;
          }
          navigationRevision++;
        }
        scheduleTrashCleanup();
        await refresh();
      });
    }

    return GestureDetector(
      onSecondaryTapUp: (e) => menu(e.globalPosition),
      onLongPressStart: (e) => menu(e.globalPosition),
      child: child,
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
