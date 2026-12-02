part of '../main.dart';

extension _FileActions on _HomeState {
  String get workspaceLabel => workspaces.activeId == 'local'
      ? s.get('localWorkspace')
      : workspaces.entries.firstWhere((e) => e.id == workspaces.activeId).label;

  String get workspaceTitle => repository == null
      ? workspaceLabel
      : '$workspaceLabel · ${repository!.branch}';

  Widget workspaceHeading() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      workspaceTitle,
      style: const TextStyle(color: muted, fontSize: 13),
    ),
  );

  Future<String?> chooseTargetDirectory() async {
    if (directories.isEmpty) return '';
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('targetDirectory')),
        children: [
          for (final path in ['', ...directories])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, path),
              child: Text(path.isEmpty ? s.get('workspaceRoot') : path),
            ),
        ],
      ),
    );
  }

  Future<void> fileAction(String path, String action) async {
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
        await activeStore.save(session);
      }
      await draftBackup.flush();
      if (!mounted) return;
      if (action == 'rename' || action == 'moveFile') {
        final next =
            destination ?? (await form(['filename'], initial: [path]))?.single;
        if (next == null || !mounted) return;
        await activeStore.rename(session, next);
        if (!mounted) return;
        if (cached && next != path) {
          sessions[next] = sessions.remove(path)!;
          final source = controllers.remove(path);
          if (source != null) controllers[next] = source;
          final live = liveControllers.remove(path);
          if (live != null) liveControllers[next] = live;
        }
        if (selected == path) selected = next;
        for (final chat in workspaceChats) {
          chat.rename(path, next);
        }
        revealParents(next);
      } else if (action == 'deleteFile') {
        if (!await confirm(s.fileDeletePrompt(path)) || !mounted) return;
        await activeStore.delete(session);
        if (!mounted) return;
        draftBackup.unbind(session);
        liveControllers.remove(path)?.dispose();
        controllers.remove(path)?.dispose();
        sessions.remove(path)?.dispose();
        if (selected == path) selected = null;
        navigationRevision++;
      }
      await refresh();
    } finally {
      if (!cached) session.dispose();
    }
  }

  void revealParents(String path) {
    var slash = path.indexOf('/');
    while (slash >= 0) {
      expanded.add(path.substring(0, slash + 1));
      slash = path.indexOf('/', slash + 1);
    }
  }

  Widget fileMenu(String path) => PopupMenuButton<String>(
    key: ValueKey('file-menu:$path'),
    tooltip: s.get('fileActions'),
    enabled: !busy,
    icon: const Icon(Icons.more_vert, size: 18),
    onSelected: (action) => run(() => fileAction(path, action)),
    itemBuilder: (_) => [
      for (final action in [
        'rename',
        if (directories.isNotEmpty) 'moveFile',
        'deleteFile',
      ])
        PopupMenuItem(value: action, child: Text(s.get(action))),
    ],
  );
}
