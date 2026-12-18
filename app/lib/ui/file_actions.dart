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

  Future<void> openWorkspaceResource(
    String path,
    WorkspaceBrowser collection, {
    String? markdownSource,
  }) async {
    if (!identical(browser, collection) || documentLocked(path)) return;
    final owner = activeStore;
    final homeRoute = ModalRoute.of(context);
    final document = sessions[selected];
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkspaceResourcePage(
          references: WorkspaceReferences(collection),
          path: path,
          markdownSource: markdownSource,
          displayPath: displayPath(path),
          onInsertHtml: !canReferenceHtml(document)
              ? null
              : (target) async {
                  if (!mounted || !identical(browser, collection)) return;
                  final applied = await changeHtmlReference(
                    document!,
                    collection,
                    sourceFile: target,
                  );
                  if (mounted && applied && homeRoute != null) {
                    Navigator.of(context)
                        .popUntil((route) => route == homeRoute);
                  }
                },
          onMarkdown: (document) {
            if (!mounted || !identical(browser, collection)) return;
            if (homeRoute == null) return;
            Navigator.of(context).popUntil((route) => route == homeRoute);
            run(() => open(document));
          },
          current: () =>
              mounted &&
              identical(browser, collection) &&
              identical(activeStore, owner),
        ),
      ),
    );
  }

  Future<void> fileAction(String path, String action) async {
    if (action == 'projectHtmlReferences') {
      // Viewing references is a route, not a pending workspace mutation.
      if (busy || documentLocked(path)) return;
      final session = sessions[sessionPath(path)];
      final collection = browser;
      if (session != null && collection != null) {
        await openWorkspaceResource(
          session.path,
          collection,
          markdownSource: session.text,
        );
      }
      return;
    }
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
    if (sessions.containsKey(sessionPath(path)) && browser != null)
      'projectHtmlReferences',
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
    Set<String> routeActions = const {},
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
      if (routeActions.contains(action)) {
        await onSelected(action);
      } else if (background.contains(action)) {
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
          routeActions: const {'projectHtmlReferences'},
        );

  Widget fileMenu(String path) => PopupMenuButton<String>(
    key: ValueKey('file-menu:$path'),
    tooltip: s.get('fileActions'),
    enabled: !busy && !documentLocked(path),
    icon: const Icon(Icons.more_vert, size: 18),
    iconColor: Theme.of(context).colorScheme.onSurfaceVariant,
    onSelected: (action) => action == 'projectHtmlReferences'
        ? fileAction(path, action)
        : run(() => fileAction(path, action)),
    itemBuilder: (_) => entryMenuItems(fileActionKeys(path)),
  );
}
