part of '../main.dart';

extension _RecoveryViews on _HomeState {
  void showMessage(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<DocumentSession?> diskVersion(String path) async {
    final link = linkedDocuments[path];
    if (link != null) {
      try {
        return await link.open(activeStore.queue);
      } on AppError catch (e) {
        if (e.code == AppErrorCode.linkAccessLost) return null;
        rethrow;
      }
    }
    if (path.startsWith(LinkedDocument.keyPrefix)) return null;
    final file = await activeStore.resolve(path);
    return await file.exists() ? activeStore.open(path) : null;
  }

  Future<DocumentSession?> reviewRecovery(DocumentDraft draft) async {
    final disk = await diskVersion(draft.path);
    if (!mounted) {
      disk?.dispose();
      return null;
    }
    final choice = await showPanelDialog<DocumentReviewChoice>(
      context: context,
      builder: (_) => DocumentReviewDialog(
        path: displayPath(draft.path),
        draft: draft.text,
        disk: disk?.text,
        stale: !draft.matches(disk),
        recovering: true,
      ),
    );
    if (choice == DocumentReviewChoice.keepDraft) {
      disk?.dispose();
      return draft.restore();
    }
    if (choice == DocumentReviewChoice.useDisk && disk != null) {
      try {
        await draftStore.discard(draft);
        return disk;
      } catch (_) {
        disk.dispose();
        rethrow;
      }
    }
    disk?.dispose();
    return null;
  }

  Future<void> installSession(
    DocumentSession session,
    DocumentStore workspace,
    int navigation, {
    DocumentSession? expected,
    int? expectedRevision,
  }) async {
    final source = sourceController(session);
    LiveDocumentController? live;
    try {
      live = await LiveDocumentController.create(source);
    } catch (_) {
      // Keep the same source/session available when live parsing cannot load.
    }
    if (!mounted ||
        !identical(workspace, activeStore) ||
        navigation != navigationRevision ||
        (expected != null &&
            (!identical(sessions[session.path], expected) ||
                expected.revision != expectedRevision))) {
      live?.dispose();
      source.dispose();
      session.dispose();
      throw const AppError(AppErrorCode.editorChanged);
    }
    final path = session.path;
    final previous = sessions[path];
    final previousSource = controllers[path];
    final previousLive = liveControllers[path];
    if (previous != null) draftBackup.unbind(previous);
    rebuild(() {
      sessions[path] = session;
      controllers[path] = source;
      if (live == null) {
        liveControllers.remove(path);
      } else {
        liveControllers[path] = live;
      }
    });
    draftBackup.bind(workspace, session);
    // The old editor first removes its subscriptions during this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousLive?.dispose();
      previousSource?.dispose();
      previous?.dispose();
    });
  }

  Future<void> compareDocument(DocumentSession session) async {
    final workspace = activeStore;
    final revision = session.revision;
    final navigation = navigationRevision;
    final disk = await diskVersion(session.path);
    if (!mounted) {
      disk?.dispose();
      return;
    }
    final snapshot = DocumentDraft.capture(workspace, session);
    final choice = await showPanelDialog<DocumentReviewChoice>(
      context: context,
      builder: (_) => DocumentReviewDialog(
        path: displayPath(session.path),
        draft: session.text,
        disk: disk?.text,
        stale: !snapshot.matches(disk),
        recovering: false,
      ),
    );
    if (!mounted ||
        !identical(workspace, activeStore) ||
        session.revision != revision ||
        navigation != navigationRevision) {
      disk?.dispose();
      throw const AppError(AppErrorCode.editorChanged);
    }
    if (choice != DocumentReviewChoice.useDisk || disk == null) {
      disk?.dispose();
      return;
    }
    try {
      await draftBackup.flush();
    } catch (_) {
      disk.dispose();
      rethrow;
    }
    await installSession(
      disk,
      workspace,
      navigation,
      expected: session,
      expectedRevision: revision,
    );
    await draftStore.discard(snapshot);
    await refresh();
  }

  Future<void> saveDocument(DocumentSession session) async {
    try {
      if (session.path.startsWith(LinkedDocument.keyPrefix) &&
          !linkedDocuments.containsKey(session.path)) {
        throw const AppError(AppErrorCode.linkAccessLost);
      }
      final outcome =
          await (linkedDocuments[session.path]?.save(
                session,
                activeStore.queue,
              ) ??
              activeStore.save(session));
      await draftBackup.flush();
      await refresh();
      if (outcome.cleanupFailed && mounted) {
        showMessage(s.get('saveCleanupWarning'));
      }
    } on AppError catch (e) {
      if (e.code == AppErrorCode.fileChangedExternally && mounted) {
        await compareDocument(session);
      } else {
        rethrow;
      }
    }
  }

  Future<void> saveDraftCopy(DocumentSession session) async {
    final values = await form(
      ['filename'],
      initial: [displayPath(session.path)],
    );
    if (values == null || !mounted) return;
    final path = await activeStore.import(values.single, [
      if (session.hasBom) ...[239, 187, 191],
      ...utf8.encode(session.text),
    ]);
    await refresh();
    if (mounted) {
      showMessage(s.get('draftCopySaved').replaceAll('{path}', path));
    }
  }

  Widget recoveryNotice() {
    final pending = recoverable.where((d) => !sessions.containsKey(d.path));
    final failure = draftLoadFailure ?? draftBackup.failure;
    if (pending.isEmpty && failure == null) return const SizedBox();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 150),
      child: ListView(
        shrinkWrap: true,
        children: [
          if (failure != null) Text(s.error(failure)),
          if (pending.isNotEmpty) Text(s.get('recoverableDrafts')),
          for (final draft in pending)
            TextButton(
              onPressed: busy ? null : () => run(() => open(draft.path)),
              child: Text(displayPath(draft.path)),
            ),
        ],
      ),
    );
  }
}
