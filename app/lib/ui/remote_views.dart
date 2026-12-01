part of '../main.dart';

extension _RemoteViews on _HomeState {
  Future<void> requireSavedDocuments() async {
    await draftBackup.flush();
    if (sessions.values.any((session) => session.dirty)) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
    if ((await draftStore.list(activeStore)).isNotEmpty) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
  }

  void releaseSessions() {
    for (final c in liveControllers.values) {
      c.dispose();
    }
    liveControllers.clear();
    for (final c in controllers.values) {
      c.dispose();
    }
    controllers.clear();
    for (final session in sessions.values) {
      draftBackup.unbind(session);
      session.dispose();
    }
    sessions.clear();
    expanded.clear();
    previews.clear();
    paths = [];
    directories = [];
    search = '';
    selected = null;
    chatDocument = null;
    repository = null;
    recoverable = [];
    navigationRevision++;
  }

  Future<void> importGit() async {
    await requireSavedDocuments();
    if (!mounted) return;
    final request = await showDialog<RemoteRequest>(
      context: context,
      builder: (_) => const RemoteAccessDialog(),
    );
    if (request == null || !mounted) return;
    final imported = await workspaces.importRepository(
      request.url,
      request.access,
    );
    if (!mounted) return;
    releaseSessions();
    activeStore = imported;
    await refresh();
  }

  Future<void> pullGit() async {
    await requireSavedDocuments();
    final remote = RemoteRepositoryService(activeStore);
    final url = await remote.upstreamUrl();
    if (!mounted) return;
    final request = await showDialog<RemoteRequest>(
      context: context,
      builder: (_) => RemoteAccessDialog(url: url),
    );
    if (request == null || !mounted) return;
    final outcome = await remote.pull(request.access);
    if (!mounted) return;
    releaseSessions();
    await refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            s.get(switch (outcome) {
              PullOutcome.upToDate => 'pullUpToDate',
              PullOutcome.localAhead => 'pullLocalAhead',
              PullOutcome.fastForwarded => 'pullFastForwarded',
            }),
          ),
        ),
      );
    }
  }

  Future<void> chooseWorkspace() async {
    await requireSavedDocuments();
    if (!mounted) return;
    final id = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('workspace')),
        children: [
          if (Platform.isWindows)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'openDirectory'),
              child: Text(s.get('openWorkspace')),
            ),
          for (final entry in workspaces.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.id),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.id == 'local'
                          ? s.get('localWorkspace')
                          : entry.label,
                    ),
                  ),
                  if (entry.id == workspaces.activeId) const Icon(Icons.check),
                ],
              ),
            ),
        ],
      ),
    );
    if (id == null || !mounted) return;
    if (id == 'openDirectory') {
      final path = await pickWorkspaceDirectory();
      if (path == null || !mounted) return;
      final opened = await workspaces.openDirectory(path);
      if (!mounted) return;
      releaseSessions();
      activeStore = opened;
      await refresh();
      return;
    }
    final selected = await workspaces.select(id);
    if (!mounted) return;
    releaseSessions();
    activeStore = selected;
    await refresh();
  }
}
