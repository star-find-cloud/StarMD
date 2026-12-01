part of '../main.dart';

extension _FileActions on _HomeState {
  String get workspaceLabel => workspaces.activeId == 'local'
      ? s.get('localWorkspace')
      : workspaces.entries.firstWhere((e) => e.id == workspaces.activeId).label;

  Widget workspaceHeading() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      repository == null
          ? workspaceLabel
          : '$workspaceLabel · ${repository!.branch}',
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
    final session = sessions[path] ?? await activeStore.open(path);
    final cached = sessions.containsKey(path);
    try {
      if (session.dirty) {
        if (!await confirm(s.get('saveBeforeFileAction'))) return;
        await activeStore.save(session);
      }
      await draftBackup.flush();
      if (!mounted) return;
      if (action == 'rename') {
        final values = await form(['filename'], initial: [path]);
        if (values == null || !mounted) return;
        final next = values.single;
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
        if (chatDocument == path) chatDocument = next;
        final pieces = next.split('/')..removeLast();
        var prefix = '';
        for (final part in pieces) {
          prefix += '$part/';
          expanded.add(prefix);
        }
      } else if (action == 'deleteFile') {
        if (!await confirm(s.fileDeletePrompt(path)) || !mounted) return;
        await activeStore.delete(session);
        if (!mounted) return;
        draftBackup.unbind(session);
        liveControllers.remove(path)?.dispose();
        controllers.remove(path)?.dispose();
        sessions.remove(path)?.dispose();
        if (selected == path) selected = null;
        if (chatDocument == path) chatDocument = null;
        navigationRevision++;
      }
      await refresh();
    } finally {
      if (!cached) session.dispose();
    }
  }

  Widget fileMenu(String path) => PopupMenuButton<String>(
    key: ValueKey('file-menu:$path'),
    tooltip: s.get('fileActions'),
    enabled: !busy,
    icon: const Icon(Icons.more_vert, size: 18),
    onSelected: (action) => run(() => fileAction(path, action)),
    itemBuilder: (_) => [
      for (final action in ['rename', 'deleteFile'])
        PopupMenuItem(value: action, child: Text(s.get(action))),
    ],
  );
}
