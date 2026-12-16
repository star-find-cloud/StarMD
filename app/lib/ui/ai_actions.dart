part of '../main.dart';

extension _AiActions on _HomeState {
  Future<LiveDocumentController> aiDocument(String path) async =>
      (await _resolveAiDocument(path, open: true))!;

  Future<LiveDocumentController?> _resolveAiDocument(
    String path, {
    bool open = false,
  }) async {
    final owner = activeStore;
    await waitForMetadata(owner);
    if (!mounted ||
        activeStore != owner ||
        documentLocked(path) ||
        workspaces.isHidden(p.join(owner.root.absolute.path, path))) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    path = sessionPath(path);
    if (!sessions.containsKey(path)) {
      final workspace = activeStore, navigation = navigationRevision;
      if (!open) return null;
      final session = await workspace.open(path);
      await installSession(
        session,
        workspace,
        navigation,
        stillCurrent: () => !documentLocked(path),
      );
    }
    final controller = liveControllers[path];
    if (controller == null) {
      throw const AppError(AppErrorCode.editorInsertFailed);
    }
    return controller;
  }

  bool canAccessAiPath(String path) =>
      mounted &&
      (path.isEmpty || DocumentStore.validRelativePath(path)) &&
      !documentLocked(path) &&
      !workspaces.isHidden(p.join(activeStore.root.absolute.path, path));

  Future<bool> restoreAiTurn(ChatSession chat, ChatTurn turn) async {
    try {
      final report = await aiService.recall(chat, turn);
      if (!mounted || report.complete) return report.complete;
      showMessage(
        s
            .get(
              report.restored.isEmpty
                  ? 'chatRestoreFailed'
                  : 'chatRestorePartial',
            )
            .replaceAll('{done}', report.restored.join('\n'))
            .replaceAll(
              '{paths}',
              [
                for (final entry in report.failures.entries)
                  '${entry.key}: ${s.error(entry.value)}',
              ].join('\n'),
            ),
      );
      return false;
    } on AppError catch (error) {
      if (mounted) showMessage(s.error(error.code));
      return false;
    }
  }

  Future<void> refreshAiPathChange(
    ChatRequest request,
    ChatPathChange change,
    bool restoring,
  ) async {
    final workspace = activeStore;
    if (!mounted || request.workspace != workspace.root.absolute.path) return;
    for (final chat in rootChats) {
      chat.applyAgentPathChange(request, change, restoring: restoring);
    }
    bool affected(String path) =>
        path == sessionPath(change.source) ||
        (change.directory && path.startsWith('${change.source}/'));
    final open = sessions.entries
        .where(
          (entry) =>
              !linkedDocuments.containsKey(entry.key) && affected(entry.key),
        )
        .toList();
    final navigation = navigationRevision;
    for (final entry in open) {
      final previous = entry.value;
      final revision = previous.revision;
      bool current() =>
          mounted &&
          identical(activeStore, workspace) &&
          identical(sessions[entry.key], previous) &&
          previous.revision == revision &&
          !previous.dirty &&
          !composing(previous);
      if (!current()) continue;
      final target = change.destination;
      if (target == null) {
        rebuild(() => releaseDocument(entry.key));
        continue;
      }
      final next = '$target${entry.key.substring(change.source.length)}';
      if (sessions.containsKey(next) && next != entry.key) continue;
      final disk = await diskVersion(next);
      if (disk == null || !current()) {
        disk?.dispose();
        continue;
      }
      try {
        await installSession(
          disk,
          workspace,
          navigation,
          expected: previous,
          expectedRevision: revision,
          stillCurrent: current,
          verifyDisk: true,
        );
      } on AppError catch (error) {
        if (error.code != AppErrorCode.editorChanged &&
            error.code != AppErrorCode.fileChangedExternally)
          rethrow;
      }
    }
  }

  Future<void> refreshAiChanges(Set<String> paths) async {
    final workspace = activeStore;
    final navigation = navigationRevision;
    for (final path in paths) {
      if (!mounted || !identical(workspace, activeStore)) return;
      final session = sessions[sessionPath(path)];
      if (session == null) continue;
      final revision = session.revision;
      final disk = await diskVersion(path);
      if (!mounted ||
          !identical(workspace, activeStore) ||
          !identical(sessions[sessionPath(path)], session)) {
        disk?.dispose();
        continue;
      }
      if (disk == null) {
        for (final chat in rootChats) {
          chat.expireSelection(path);
        }
        markExternal(session, _ExternalState.missing);
      } else if (session.dirty ||
          composing(session) ||
          session.revision != revision ||
          session.sameBaseline(disk)) {
        if (!session.sameBaseline(disk)) {
          markExternal(session, _ExternalState.conflict);
        }
        disk.dispose();
      } else {
        try {
          await installSession(
            disk,
            workspace,
            navigation,
            expected: session,
            expectedRevision: revision,
            verifyDisk: true,
          );
        } on AppError catch (error) {
          if (error.code != AppErrorCode.editorChanged &&
              error.code != AppErrorCode.fileChangedExternally)
            rethrow;
          if (mounted && identical(sessions[sessionPath(path)], session)) {
            markExternal(session, _ExternalState.conflict);
          }
        }
      }
    }
    if (mounted && identical(workspace, activeStore)) {
      await refreshChanged(paths);
    }
  }

  Future<void> checkoutAiBranch(Future<void> Function() checkout) async {
    final workspace = activeStore;
    await requireSavedDocuments();
    if (!mounted || !identical(workspace, activeStore)) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    try {
      await checkout();
    } finally {
      if (mounted && identical(workspace, activeStore)) {
        await refreshAiChanges(sessions.keys.toSet());
      }
    }
  }

  void referenceSelection(DocumentSession session) {
    final source = controllers[session.path];
    if (source == null ||
        !source.selection.isValid ||
        source.selection.isCollapsed ||
        (source.value.composing.isValid &&
            !source.value.composing.isCollapsed)) {
      return;
    }
    if (!ChatSession.inside(session.path, activeChat.folder)) {
      showMessage(s.get('chatOutsideFolder'));
      return;
    }
    activeChat.attachSelection(
      session.path,
      AiSelection(
        source.rawOffsetForLogical(source.selection.start),
        source.rawOffsetForLogical(source.selection.end),
        session.revision,
        session.text,
      ),
    );
    rebuild(() {
      selected = null;
      detail = null;
      tab = 2;
    });
  }
}
