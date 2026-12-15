part of '../main.dart';

extension _FileActions on _HomeState {
  String entryLabel(WorkspaceEntry entry) =>
      entry.id == 'local' && entry.label.isEmpty
      ? s.get('localWorkspace')
      : entry.label;

  String get workspaceLabel => entryLabel(
    workspaces.entries.firstWhere((e) => e.id == workspaces.activeId),
  );

  String get workspaceTitle => repository == null
      ? workspaceLabel
      : '$workspaceLabel · ${repository!.branch}';

  Widget workspaceHeading() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      workspaceTitle,
      style: TextStyle(color: context.secondaryText, fontSize: 13),
    ),
  );

  Future<String?> chooseTargetDirectory({String? exclude}) async {
    if (directories.isEmpty) return '';
    return showActionPanel<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('targetDirectory')),
        children: [
          for (final path in ['', ...directories])
            if (exclude == null ||
                (path != exclude && !path.startsWith('$exclude/')))
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, path),
                child: Text(path.isEmpty ? s.get('workspaceRoot') : path),
              ),
        ],
      ),
    );
  }

  Future<void> protectFileEdits(String path, [String? destination]) async {
    await editingBackup.flush();
    final root = activeStore.root.absolute.path;
    final from = p.join(root, path);
    final to = destination == null ? null : p.join(root, destination);
    bool affected(String? file) =>
        file != null &&
        (p.equals(file, from) || (to != null && p.equals(file, to)));
    if (sessions.values.any(
      (session) =>
          session.dirty &&
          affected(
            linkedDocuments[session.path]?.source ?? p.join(root, session.path),
          ),
    )) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
  }

  Future<bool> runFileTool(
    ChatRequest request,
    DirectoryCommand command,
    void Function() checkCurrent,
  ) async {
    final check = workspaceToolGuard(request, checkCurrent);
    final store = activeStore;
    final chat = activeChat;
    final path = command.path;
    final next = command.destination;
    final changed = [path, ?next];
    final locked = changed
        .map((item) => p.join(store.root.absolute.path, item))
        .toSet();
    if (locked.any(workspaces.isHidden)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (busy || locked.any(directoryOverlaps)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    final key = sessionPath(path);
    final cached = sessions[key];
    if (linkedDocuments.containsKey(key)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    void beforeWrite() {
      check();
      if (busy || !identical(cached, sessions[key])) {
        throw const AppError(AppErrorCode.repositoryBusy);
      }
      if (cached?.dirty == true) {
        throw const AppError(AppErrorCode.unsavedDocuments);
      }
      if (next != null) {
        final target = sessionPath(next);
        if (target != key && sessions.containsKey(target)) {
          throw const AppError(AppErrorCode.pathAlreadyExists);
        }
      }
    }

    rebuild(() => directoryTasks.addAll(locked));
    DocumentSession? temporary;
    try {
      await protectFileEdits(path, next);
      beforeWrite();
      if (command.operation == DirectoryOperation.create) {
        if (cached != null) {
          throw const AppError(AppErrorCode.pathAlreadyExists);
        }
        await store.createEmptyMarkdown(path, beforeWrite: beforeWrite);
      } else {
        final session = cached ?? (temporary = await store.open(path));
        beforeWrite();
        if (next != null) {
          await store.rename(
            session,
            next,
            allowCaseOnly: true,
            beforeWrite: beforeWrite,
          );
          if (!mounted || !identical(store, activeStore)) return true;
          if (cached != null && key != next) rekeyOpenDocument(key, next);
          if (selected == key) selected = next;
          for (final owner in rootChats) {
            owner.renameFile(path, next, owner: request);
          }
        } else {
          if (!await confirm(
            s.fileDeletePrompt(path),
            cancelled: chat.cancellationOf(request),
          )) {
            return false;
          }
          beforeWrite();
          await store.delete(session, beforeWrite: beforeWrite);
          if (!mounted || !identical(store, activeStore)) return true;
          chat.retireDeletedPaths(request, (file) => file == path);
          for (final owner in rootChats) {
            if (owner.references.contains(path)) owner.detach(path);
          }
          releaseDocument(key);
          navigationRevision++;
        }
      }
      if (mounted && identical(store, activeStore)) {
        if (command.operation != DirectoryOperation.delete) {
          workspaceRootExpanded = true;
          revealParents(next ?? path);
        }
        await backgroundDirectoryAction(
          () => refreshChanged(changed, waitForIndex: true),
        );
      }
      return true;
    } finally {
      temporary?.dispose();
      if (mounted) rebuild(() => directoryTasks.removeAll(locked));
    }
  }

  Future<void> fileAction(String path, String action) async {
    if (documentLocked(path)) throw const AppError(AppErrorCode.repositoryBusy);
    if (action == openLocationAction) {
      final link = linkedDocuments[path];
      if (link != null && link.isContentUri) {
        await showLinkedDocumentLocation(link.source);
      } else {
        final file = link == null
            ? await activeStore.resolve(path)
            : File(link.source);
        await openInFileManager(file);
      }
      return;
    }
    final changedPaths = [path];
    String? destination;
    if (action == 'moveFile') {
      final directory = await chooseTargetDirectory();
      if (directory == null || !mounted) return;
      final name = path.split('/').last;
      destination = directory.isEmpty ? name : '$directory/$name';
      if (destination == path) return;
    }
    final session = sessions[path] ?? await activeStore.open(path);
    final cached = sessions.containsKey(path);
    try {
      if (session.dirty) {
        if (!await confirm(s.get('saveBeforeFileAction'))) return;
        final result = await backups.save(activeStore, session);
        if (mounted && result.cleanupFailed) {
          showMessage(s.get('saveCleanupWarning'));
        }
        if (session.dirty) throw const AppError(AppErrorCode.editorChanged);
      }
      if (!mounted) return;
      if (action == 'rename' || action == 'moveFile') {
        final next =
            destination ?? (await form(['filename'], initial: [path]))?.single;
        if (next == null || !mounted) return;
        if (documentLocked(next)) {
          throw const AppError(AppErrorCode.repositoryBusy);
        }
        changedPaths.add(next);
        await protectFileEdits(path, next);
        if (!mounted) return;
        if (next != path && sessions.containsKey(next)) {
          throw const AppError(AppErrorCode.pathAlreadyExists);
        }
        await activeStore.rename(session, next);
        if (!mounted) return;
        if (cached && next != path) {
          rekeyOpenDocument(path, next);
        }
        if (selected == path) selected = next;
        for (final chat in rootChats) {
          chat.rename(path, next);
        }
        revealParents(next);
      } else if (action == 'deleteFile') {
        if (!await confirm(s.fileDeletePrompt(path)) || !mounted) return;
        await protectFileEdits(path);
        if (!mounted) return;
        await activeStore.delete(session);
        if (!mounted) return;
        rebuild(() {
          releaseDocument(path);
          navigationRevision++;
        });
      }
      await refreshChanged(changedPaths);
    } finally {
      if (!cached) session.dispose();
    }
  }

  void rekeyOpenDocument(String previous, String next) {
    sessions[next] = sessions.remove(previous)!;
    final source = controllers.remove(previous);
    if (source != null) controllers[next] = source;
    final live = liveControllers.remove(previous);
    if (live != null) liveControllers[next] = live;
  }

  void revealParents(String path) {
    var slash = path.indexOf('/');
    while (slash >= 0) {
      expanded.add(path.substring(0, slash + 1));
      slash = path.indexOf('/', slash + 1);
    }
  }

  String get openLocationAction =>
      Platform.isWindows ? 'openInExplorer' : 'openInFileManager';

  List<String> fileActionKeys(String path) => [
    openLocationAction,
    if (!path.startsWith(LinkedDocument.keyPrefix)) ...[
      'rename',
      if (directories.isNotEmpty) 'moveFile',
      'deleteFile',
    ],
  ];

  List<PopupMenuEntry<String>> entryMenuItems(List<String> actions) => [
    for (final action in actions)
      PopupMenuItem(value: action, child: Text(s.get(action))),
  ];

  Widget entryContextMenu(
    Widget child,
    List<String> actions,
    Future<void> Function(String) onSelected, {
    Set<String> background = const {},
  }) {
    Future<void> menu(Offset position) async {
      if (busy) return;
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      final action = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          overlay.globalToLocal(position) & Size.zero,
          Offset.zero & overlay.size,
        ),
        items: entryMenuItems(actions),
      );
      if (!mounted || action == null) return;
      if (background.contains(action)) {
        await backgroundDirectoryAction(() => onSelected(action));
      } else {
        await run(() => onSelected(action));
      }
    }

    return GestureDetector(
      onSecondaryTapUp: (event) => menu(event.globalPosition),
      onLongPressStart: (event) => menu(event.globalPosition),
      child: child,
    );
  }

  Widget fileContextMenu(String path, Widget child) => documentLocked(path)
      ? child
      : entryContextMenu(
          child,
          fileActionKeys(path),
          (action) => fileAction(path, action),
        );

  Widget fileMenu(String path) => PopupMenuButton<String>(
    key: ValueKey('file-menu:$path'),
    tooltip: s.get('fileActions'),
    enabled: !busy && !documentLocked(path),
    icon: const Icon(Icons.more_vert, size: 18),
    onSelected: (action) => run(() => fileAction(path, action)),
    itemBuilder: (_) => entryMenuItems(fileActionKeys(path)),
  );
}
