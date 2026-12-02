part of '../main.dart';

extension _RemoteViews on _HomeState {
  Future<T> withRemoteCancellation<T>(
    Future<T> Function(RemoteCancellation) action,
  ) async {
    final token = await RemoteCancellation.create();
    if (!mounted) {
      await token.dispose();
      throw const AppError(AppErrorCode.operationCancelled);
    }
    rebuild(() {
      remoteCancellation = token;
      cancellingRemote = false;
    });
    try {
      return await action(token);
    } finally {
      if (mounted) {
        rebuild(() {
          remoteCancellation = null;
          cancellingRemote = false;
        });
      }
      await token.dispose();
    }
  }

  Future<void> cancelRemote() async {
    final token = remoteCancellation;
    if (token == null || cancellingRemote) return;
    rebuild(() => cancellingRemote = true);
    try {
      await token.request();
    } catch (_) {
      if (mounted) {
        rebuild(() => cancellingRemote = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.error(AppErrorCode.storageFailed))),
        );
      }
    }
  }

  Future<void> pushGit() async {
    final remote = RemoteRepositoryService(activeStore);
    final plan = await remote.preparePush();
    if (!mounted ||
        !await confirm(
          s
              .get('pushConfirm')
              .replaceAll('{remote}', plan.remote)
              .replaceAll('{url}', plan.url)
              .replaceAll('{source}', plan.sourceRef)
              .replaceAll('{target}', plan.targetRef)
              .replaceAll('{commit}', plan.commit),
        )) {
      return;
    }
    if (!mounted) return;
    final request = await showDialog<RemoteRequest>(
      context: context,
      builder: (_) => RemoteAccessDialog(url: plan.url, pushing: true),
    );
    if (request == null || !mounted) return;
    final result = await remote.push(plan, request.access);
    if (!mounted) return;
    await refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            s.get(
              result == PushOutcome.pushed ? 'pushCompleted' : 'pushUpToDate',
            ),
          ),
        ),
      );
    }
  }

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
    workspaceRootExpanded = true;
    search = '';
    selected = null;
    for (final chat in workspaceChats) {
      chat.cancel();
    }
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
    final imported = await withRemoteCancellation(
      (token) => workspaces.importRepository(
        request.url,
        request.access,
        cancellation: token,
      ),
    );
    if (!mounted) return;
    releaseSessions();
    activeStore = imported;
    await refresh();
  }

  Future<void> chooseBranch(RepositorySnapshot snapshot) async {
    final workspace = activeStore;
    final service = git;
    final branches = await service.listBranches();
    if (!mounted || workspace != activeStore) return;
    final selected = await showDialog<RepositoryBranch>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('switchBranch')),
        children: [
          if (branches.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(s.get('noBranches')),
            ),
          for (final branch in branches)
            SimpleDialogOption(
              onPressed: branch.current
                  ? null
                  : () => Navigator.pop(context, branch),
              child: Row(
                children: [
                  Expanded(child: Text(branch.remoteBranch ?? branch.name)),
                  if (branch.current) const Icon(Icons.check, size: 18),
                ],
              ),
            ),
        ],
      ),
    );
    if (selected == null || !mounted || workspace != activeStore) return;
    // Drafts have their own durable baseline outside the working tree.
    await draftBackup.flush();
    BranchStashRecovery? recovery;
    try {
      await service.switchBranch(selected, snapshot);
    } on BranchStashRecovery catch (error) {
      recovery = error;
    } catch (_) {
      if (mounted && workspace == activeStore) await refresh();
      rethrow;
    }
    if (!mounted || workspace != activeStore) return;
    releaseSessions();
    await refresh();
    if (recovery != null && mounted && workspace == activeStore) {
      await showBranchStashRecovery(recovery);
    }
  }

  Future<void> showBranchStashRecovery(BranchStashRecovery recovery) =>
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s.error(recovery.code)),
          content: SelectableText(
            s.get('branchStashRecovery').replaceAll('{oid}', recovery.oid),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.get('confirm')),
            ),
          ],
        ),
      );

  Future<void> pullGit() async {
    await draftBackup.flush();
    final remote = RemoteRepositoryService(activeStore);
    final url = await remote.upstreamUrl();
    if (!mounted) return;
    final request = await showDialog<RemoteRequest>(
      context: context,
      builder: (_) => RemoteAccessDialog(url: url),
    );
    if (request == null || !mounted) return;
    late PullOutcome outcome;
    try {
      outcome = await withRemoteCancellation(
        (token) => remote.pull(request.access, cancellation: token),
      );
    } on BranchStashRecovery catch (error) {
      if (!mounted) return;
      releaseSessions();
      await refresh();
      if (mounted) await showBranchStashRecovery(error);
      return;
    } on AppError catch (e) {
      if (e.code != AppErrorCode.branchesDiverged) rethrow;
      await mergeGit();
      return;
    }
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

  Future<void> mergeGit() async {
    await draftBackup.flush();
    final merge = MergeRepository(
      activeStore,
      MergeDraftStore(File('${workspaces.managed.path}/merges.json')),
    );
    if (!await merge.inProgress()) {
      final plan = await merge.plan();
      if (!mounted ||
          !await confirm(
            s
                .get('mergeStart')
                .replaceAll('{target}', plan.target)
                .replaceAll('{branch}', plan.branch)
                .replaceAll('{ours}', plan.head)
                .replaceAll('{theirs}', plan.theirs),
          )) {
        return;
      }
      await merge.start(plan);
    }
    if (!mounted) return;
    releaseSessions();
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => MergePage(repository: merge)),
    );
    if (mounted) await refresh();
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
      await openWorkspaceDirectory();
      return;
    }
    await selectWorkspace(id);
  }

  Future<void> selectWorkspace(String id) async {
    final selected = await workspaces.select(id);
    if (!mounted) return;
    releaseSessions();
    activeStore = selected;
    await refresh();
  }

  Future<bool> openWorkspaceDirectory() async {
    final path = await pickWorkspaceDirectory();
    if (path == null || !mounted) return false;
    final opened = await workspaces.openDirectory(path);
    if (!mounted) return false;
    releaseSessions();
    activeStore = opened;
    await refresh();
    return true;
  }
}
