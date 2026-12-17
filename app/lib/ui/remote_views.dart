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

  String projectLabel(String id) {
    final entry = workspaces.entries.where((e) => e.id == id).firstOrNull;
    return entry == null ? id : entryLabel(entry);
  }

  GitRemoteSession get gitSession => GitRemoteSession(
    project: workspaces.activeId,
    projectLabel: projectLabel,
    remote: RemoteRepositoryService(activeStore),
    accounts: gitAccounts,
  );

  Future<GitRemoteSettings?> readRemoteSettings(DocumentStore store) async {
    try {
      return await RemoteRepositoryService(store).settings();
    } on AppError catch (error, stack) {
      widget.diagnostics?.record(DiagnosticStage.background, error, stack);
      return null;
    }
  }

  Future<void> manageGitAccounts() async {
    await gitAccounts.load();
    if (mounted) await gitSession.manage(context);
  }

  Future<void> editRemote() async {
    guardRepository();
    final store = activeStore;
    final saved = await gitSession.configure(context);
    if (!mounted || activeStore != store) return;
    await refresh();
    if (mounted && saved) showMessage(s.get('gitRemoteSaved'));
  }

  Future<void> pushGit() async {
    guardRepository();
    final workspace = activeStore;
    final label = workspaceLabel;
    final session = gitSession;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => GitPushPage(
          workspace: label,
          session: session,
          onTheme: (dark) => models.setDisplay(dark: dark),
        ),
      ),
    );
    if (mounted && activeStore == workspace) await refresh();
  }

  Future<void> requireSavedDocuments() async {
    await editingBackup.flush();
    if (sessions.values.any((session) => session.dirty)) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
  }

  void releaseDocument(String path) {
    final session = sessions.remove(path);
    if (session == null) return;
    detachSaving(session);
    externalStates.remove(session);
    editingBackup.unbind(session);
    final live = liveControllers.remove(path);
    final source = controllers.remove(path);
    // Let the old editor detach its listeners before disposing their owners.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      live?.dispose();
      source?.dispose();
      session.dispose();
    });
    if (selected == path) selected = null;
  }

  void releaseSessions() {
    browser?.dispose();
    browser = null;
    metadataRead = null;
    backupFailure = null;
    metadataRevision++;
    gitRevision++;
    remoteSettings = null;
    for (final path in sessions.keys.toList()) {
      releaseDocument(path);
    }
    linkedDocuments.clear();
    expanded.clear();
    paths = [];
    directories = [];
    workspaceRootExpanded = true;
    search = '';
    selected = null;
    // The manifest may already refer to the new workspace. Include hidden
    // chats belonging to the outgoing root, even if they are later restored.
    final outgoing = {
      activeChat,
      ...inactiveChats.where(
        (chat) => p.equals(chat.workspace, activeChat.workspace),
      ),
    };
    for (final chat in outgoing) {
      chat.releaseWorkspace();
    }
    repository = null;
    repositoryReadError = null;
    canInitializeRepository = false;
    enclosingRepository = null;
    navigationRevision++;
  }

  Future<bool> changeWorkspace(
    Future<DocumentStore> Function() select, {
    bool authorizeRoot = false,
    RepositorySnapshot? inspected,
  }) async {
    final previous = workspaces.activeId;
    await flushAutoSaves();
    await editingBackup.flush();
    if (!mounted) return false;
    final next = await select();
    if (!mounted) return false;
    // The manifest write (or clone) can overlap another edit. Never detach
    // the old editor until even that revision has reached private storage.
    try {
      await flushAutoSaves();
      await editingBackup.flush();
      for (final session in sessions.values.where((s) => s.dirty).toList()) {
        await backups.retainEditing(
          activeStore.root.absolute.path,
          session.path,
        );
      }
      await editingBackup.flush();
    } catch (_) {
      if (previous != workspaces.activeId) await workspaces.select(previous);
      rethrow;
    }
    if (!mounted) return false;
    releaseSessions();
    activateStore(next, authorizeRoot: authorizeRoot);
    await refresh(inspected: inspected);
    return true;
  }

  Future<void> importGit() async {
    final original = activeStore;
    final session = gitSession;
    GitCloneRequest? previous;
    AppErrorCode? failure;
    while (original == activeStore) {
      if (!mounted) return;
      final request = await session.clone(
        context,
        workspaces.entries.map(entryLabel).toSet(),
        previous: previous,
        error: failure,
      );
      if (!mounted || request == null || original != activeStore) return;
      try {
        final access = await gitAccounts.selectedAccess(
          request.url,
          request.accountId,
        );
        if (!mounted || original != activeStore) return;
        final changed = await changeWorkspace(
          () => withRemoteCancellation(
            (token) => workspaces.importRepository(
              request.url,
              access,
              projectName: request.name,
              cancellation: token,
            ),
          ),
        );
        if (!changed) return;
      } on AppError catch (error) {
        if (error.code == AppErrorCode.operationCancelled ||
            original != activeStore) {
          rethrow;
        }
        previous = request;
        failure = error.code;
        continue;
      }
      try {
        await gitAccounts.bind(
          workspaces.activeId,
          'origin',
          request.url,
          request.accountId,
        );
      } on AppError catch (error, stack) {
        widget.diagnostics?.record(DiagnosticStage.action, error, stack);
        if (mounted) showMessage(s.get('gitCloneUnbound'));
      }
      return;
    }
  }

  Future<void> createGitBranch() async {
    guardRepository();
    final workspace = activeStore;
    final snapshot = repository;
    if (snapshot?.headOid == null) {
      throw const AppError(AppErrorCode.branchNeedsCommit);
    }
    final values = await form(
      ['branchName'],
      prompt: s
          .get('branchCreatePrompt')
          .replaceAll('{branch}', snapshot!.branch),
      validate: (v) => v.single.trim().isEmpty
          ? s.error(AppErrorCode.invalidBranchName)
          : null,
    );
    if (values == null || !mounted || activeStore != workspace) return;
    await completeBranchSwitch(
      () => git.createAndSwitchBranch(values.single, snapshot),
    );
  }

  Future<void> chooseBranch({bool currentProjectOnly = false}) async {
    final original = activeStore;
    final initialId = workspaces.activeId;
    final ids = {if (!currentProjectOnly) ...projectIds, initialId};
    final projects = <_BranchProject>[];
    for (final entry in workspaces.entries.where((e) => ids.contains(e.id))) {
      final service = RepositoryService(workspaces.store(entry.id));
      BranchCatalog? catalog;
      try {
        catalog = await service.branchCatalog();
      } on AppError {
        // An unavailable registered checkout must not hide the other projects.
      }
      if (!mounted || activeStore != original) return;
      projects.add((
        id: entry.id,
        path: service.store.root.path,
        label: entryLabel(entry),
        catalog: catalog,
      ));
    }
    if (!mounted || activeStore != original) return;
    final choice = await showActionPanel<_BranchAction>(
      context: context,
      builder: (_) =>
          _BranchPicker(projects: projects, initialId: initialId, strings: s),
    );
    if (choice == null || !mounted || activeStore != original) return;
    if (choice.project.id != initialId) {
      await selectWorkspace(choice.project.id);
      if (!mounted) return;
    }
    final catalog = choice.project.catalog!;
    final target = choice.branch;
    if (target == null) {
      final latest = await git.branchCatalog();
      if (catalog.branch != latest.branch ||
          catalog.headOid != latest.headOid) {
        await refresh();
        throw const AppError(AppErrorCode.branchSelectionChanged);
      }
      await pullGit();
      return;
    }
    await completeBranchSwitch(() => git.switchBranch(target, catalog));
  }

  Future<void> withWorktreeMutation(
    DocumentStore workspace,
    Future<void> Function() action,
  ) async {
    if (!mounted || !identical(workspace, activeStore)) return;
    guardRepository();
    final pausedSaves = autoSaves.values.toList();
    rebuild(() => _mutatingWorktree = workspace);
    for (final save in pausedSaves) {
      save.setWorktreePaused(true);
    }
    try {
      // Apply the editor's focus and pointer exclusion before checking that
      // the buffers are clean. Keep autosave and new edits paused until the
      // worktree has been refreshed and the old sessions detached.
      if (selected != null) await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !identical(workspace, activeStore)) return;
      await requireSavedDocuments();
      if (!mounted || !identical(workspace, activeStore)) return;
      await action();
    } finally {
      if (mounted && identical(_mutatingWorktree, workspace)) {
        rebuild(() => _mutatingWorktree = null);
      }
      for (final save in pausedSaves) {
        save.setWorktreePaused(false);
      }
    }
  }

  Future<bool> reloadWorktreeSessions(DocumentStore workspace) async {
    if (!mounted || !identical(workspace, activeStore)) return false;
    await editingBackup.flush();
    if (!mounted || !identical(workspace, activeStore)) return false;
    rebuild(releaseSessions);
    await refresh();
    return mounted && identical(workspace, activeStore);
  }

  Future<void> completeBranchSwitch(Future<void> Function() action) async {
    final workspace = activeStore;
    BranchStashRecovery? recovery;
    await withWorktreeMutation(workspace, () async {
      try {
        await action();
      } on BranchStashRecovery catch (error) {
        recovery = error;
      } catch (_) {
        if (mounted && identical(workspace, activeStore)) await refresh();
        rethrow;
      }
      if (await reloadWorktreeSessions(workspace)) await gitRead;
    });
    if (recovery case final result? when mounted && workspace == activeStore) {
      await showBranchStashRecovery(result);
    }
  }

  Future<void> showBranchStashRecovery(BranchStashRecovery recovery) =>
      showPanelDialog<void>(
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
    guardRepository();
    final store = activeStore;
    await requireSavedDocuments();
    if (!mounted || store != activeStore) return;
    final session = gitSession;
    final settings = await session.remote.settings();
    if (!mounted || store != activeStore) return;
    final info = settings.selected;
    final branch = repository?.branch;
    if (branch != settings.branch) {
      throw const AppError(AppErrorCode.remoteSettingsChanged);
    }
    Future<void> configure() async {
      final saved = await session.configure(context, resume: true);
      if (!mounted || store != activeStore) return;
      await refresh();
      await gitRead;
      if (saved && mounted && store == activeStore) await pullGit();
    }

    if (!settings.hasUpstream || info == null || info.url.isEmpty) {
      return configure();
    }
    final link = session.binding(info.name, info.url);
    void record(String resultKey) {
      if (branch != null &&
          store == activeStore &&
          repository?.branch == branch) {
        lastPull[(store.root.absolute.path, branch)] = (
          time: DateTime.now(),
          resultKey: resultKey,
        );
      }
    }

    PullOutcome? outcome;
    BranchStashRecovery? recovery;
    try {
      final access = await session.access(info.url, link);
      if (!mounted || store != activeStore) return;
      if (access == null) return await configure();
      await withWorktreeMutation(store, () async {
        try {
          outcome = await withRemoteCancellation(
            (token) => session.remote.pull(
              access,
              cancellation: token,
              expected: settings,
            ),
          );
        } on BranchStashRecovery catch (error) {
          recovery = error;
        }
        await reloadWorktreeSessions(store);
      });
    } on AppError catch (e) {
      if (!mounted || store != activeStore) return;
      if (session.canRecover(e.code, link)) {
        final retry = await session.recover(context, link!, e.code);
        if (!mounted || store != activeStore) return;
        await refresh();
        await gitRead;
        if (retry && mounted && store == activeStore) await pullGit();
        return;
      }
      if (e.code != AppErrorCode.branchesDiverged) rethrow;
      await refresh();
      if (!mounted || store != activeStore) return;
      rebuild(() => record('pullDiverged'));
      await mergeGit();
      return;
    }
    if (!mounted || store != activeStore) return;
    if (recovery case final error?) {
      await showBranchStashRecovery(error);
      return;
    }
    if (outcome case final result?) {
      final resultKey = switch (result) {
        PullOutcome.upToDate => 'pullUpToDate',
        PullOutcome.localAhead => 'pullLocalAhead',
        PullOutcome.fastForwarded => 'pullFastForwarded',
      };
      rebuild(() => record(resultKey));
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s.get(resultKey))));
    }
  }

  Future<void> mergeGit() async {
    guardRepository();
    final workspace = activeStore;
    await requireSavedDocuments();
    if (!mounted || workspace != activeStore) return;
    final merge = MergeRepository(
      workspace,
      MergeDraftStore(File('${workspaces.managed.path}/merges.json')),
    );
    MergePlan? plan;
    if (!await merge.inProgress()) {
      plan = await merge.plan();
      if (!mounted ||
          workspace != activeStore ||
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
    }
    var ready = false;
    await withWorktreeMutation(workspace, () async {
      if (plan case final reviewed?) await merge.start(reviewed);
      if (!mounted || workspace != activeStore) return;
      await editingBackup.flush();
      if (!mounted || workspace != activeStore) return;
      rebuild(releaseSessions);
      ready = true;
    });
    if (!ready || !mounted || workspace != activeStore) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => MergePage(repository: merge)),
    );
    if (mounted) await refresh();
  }

  Future<void> chooseWorkspace() async {
    final id = await pickWorkspace();
    if (id == null || !mounted) return;
    if (id == 'openDirectory') {
      await openWorkspaceDirectory();
      return;
    }
    await selectWorkspace(id);
  }

  Future<String?> pickWorkspace({bool browse = true}) =>
      showActionPanel<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(s.get('workspace')),
          children: [
            if (browse && Platform.isWindows)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, 'openDirectory'),
                child: Text(s.get('openWorkspace')),
              ),
            for (final (group, entries) in workspaceGroups)
              if (entries.isNotEmpty) ...[
                sectionLabel(group),
                for (final entry in entries)
                  ListTile(
                    selected: entry.id == workspaces.activeId,
                    title: Text(entryLabel(entry)),
                    trailing: entry.id == workspaces.activeId
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(context, entry.id),
                  ),
              ],
          ],
        ),
      );

  Future<void> selectWorkspace(String id) async {
    if (id == workspaces.activeId) return;
    if (directoryLocked(workspaces.store(id).root.absolute.path)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    await changeWorkspace(() => workspaces.select(id));
  }

  Future<bool> openWorkspaceDirectory({bool authorizeRoot = false}) async {
    final path = await pickWorkspaceDirectory();
    if (path == null || !mounted) return false;
    return activateDirectory(path, authorizeRoot: authorizeRoot);
  }

  Future<bool> openEnclosingRepository(String root) async {
    if (!await confirm(
          s.get('openEnclosingPrompt').replaceAll('{path}', root),
        ) ||
        !mounted) {
      return false;
    }
    return activateDirectory(root, inspectRepository: true);
  }

  Future<bool> activateDirectory(
    String path, {
    bool inspectRepository = false,
    bool authorizeRoot = false,
  }) async {
    if (directoryLocked(path)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    if (workspaces.isPrivateBackup(path) ||
        p.equals(path, workspaces.managed.absolute.path) ||
        p.isWithin(path, workspaces.managed.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    // Read the selected checkout before changing the active workspace manifest.
    final snapshot = inspectRepository
        ? await RepositoryService(
            DocumentStore(Directory(path), activeStore.queue),
          ).execute(RepositoryCommand.status)
        : null;
    if (!mounted) return false;
    return changeWorkspace(
      () => workspaces.openDirectory(path),
      authorizeRoot: authorizeRoot,
      inspected: snapshot,
    );
  }
}
