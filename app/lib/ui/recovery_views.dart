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
    final workspace = activeStore;
    // A whole parent directory can disappear together with a draft's file.
    await workspace.validateRepositoryPath(path);
    if (!await File(p.join(workspace.root.path, path)).exists()) return null;
    return workspace.open(path);
  }

  Future<DocumentSession?> reviewRecovery(DocumentDraft draft) async {
    final workspace = activeStore;
    final navigation = navigationRevision;
    bool current() =>
        mounted && workspace == activeStore && navigation == navigationRevision;
    final disk = await diskVersion(draft.path);
    if (!mounted || !current()) {
      disk?.dispose();
      return null;
    }
    if (disk != null && draft.text == disk.text) {
      try {
        await draftStore.discard(draft);
        if (current()) recoverable.remove(draft);
        return disk;
      } catch (_) {
        disk.dispose();
        rethrow;
      }
    }
    if (draft.matches(disk)) {
      disk!.dispose();
      return draft.restore();
    }
    final choice = await showPanelDialog<DocumentReviewChoice>(
      context: context,
      builder: (_) => DocumentReviewDialog(
        path: displayPath(draft.path),
        draft: draft.text,
        disk: disk?.text,
        stale: true,
        recovering: true,
      ),
    );
    if (!current()) {
      disk?.dispose();
      return null;
    }
    if (choice == DocumentReviewChoice.keepDraft) {
      disk?.dispose();
      return draft.restore();
    }
    if (choice == DocumentReviewChoice.discardMissing &&
        disk == null &&
        await confirm(s.get('discardMissingPrompt')) &&
        current()) {
      await draftStore.discard(draft);
      if (current()) rebuild(() => recoverable.remove(draft));
      return null;
    }
    if (choice == DocumentReviewChoice.useDisk && disk != null) {
      try {
        if (!await confirm(s.get('reloadPrompt')) || !current()) {
          disk.dispose();
          return null;
        }
        final latest = await diskVersion(draft.path);
        final unchanged = latest != null && disk.sameBaseline(latest);
        latest?.dispose();
        if (current() && unchanged) {
          await draftStore.discard(draft);
          if (current()) recoverable.remove(draft);
          return disk;
        }
      } catch (_) {
        disk.dispose();
        rethrow;
      }
      disk.dispose();
      return current() ? reviewRecovery(draft) : null;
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
    bool alreadyBackedUp = false,
    bool Function()? stillCurrent,
    bool verifyDisk = false,
  }) async {
    final source = sourceController(session);
    LiveDocumentController? live;
    try {
      live = await LiveDocumentController.create(source);
    } catch (_) {
      // Keep the same source/session available when live parsing cannot load.
    }
    if (verifyDisk && mounted && activeStore == workspace) {
      try {
        final latest = await diskVersion(session.path);
        final matches = latest != null && session.sameBaseline(latest);
        latest?.dispose();
        if (!matches) throw const AppError(AppErrorCode.fileChangedExternally);
      } catch (_) {
        live?.dispose();
        source.dispose();
        session.dispose();
        rethrow;
      }
    }
    if (!mounted ||
        !identical(workspace, activeStore) ||
        navigation != navigationRevision ||
        (stillCurrent != null && !stillCurrent()) ||
        (expected != null &&
            (!identical(sessions[expected.path], expected) ||
                (expected.path != session.path &&
                    sessions.containsKey(session.path)) ||
                expected.revision != expectedRevision))) {
      live?.dispose();
      source.dispose();
      session.dispose();
      throw const AppError(AppErrorCode.editorChanged);
    }
    final path = session.path;
    final oldPath = expected?.path ?? path;
    final previous = sessions[oldPath];
    final previousSource = controllers[oldPath];
    final previousLive = liveControllers[oldPath];
    if (previous != null) {
      if (previous.text != session.text || previous.path != session.path) {
        for (final chat in rootChats) {
          chat.expireSelection(oldPath);
        }
      }
      if (previousSource != null) {
        transferExternalPosition(previousSource, previousLive, source, live);
      }
      draftBackup.unbind(previous);
      detachSaving(previous);
      externalStates.remove(previous);
    }
    rebuild(() {
      if (oldPath != path) {
        sessions.remove(oldPath);
        controllers.remove(oldPath);
        liveControllers.remove(oldPath);
        if (selected == oldPath) selected = path;
      }
      sessions[path] = session;
      controllers[path] = source;
      if (live == null) {
        liveControllers.remove(path);
      } else {
        liveControllers[path] = live;
      }
    });
    draftBackup.bind(workspace, session, alreadyBackedUp: alreadyBackedUp);
    attachSaving(workspace, session);
    // The old editor first removes its subscriptions during this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousLive?.dispose();
      previousSource?.dispose();
      previous?.dispose();
    });
  }

  Future<void> compareDocument(DocumentSession session) =>
      withManualAction(session, () => reviewVersions(session));

  Future<void> reviewVersions(DocumentSession session) async {
    final workspace = activeStore;
    final navigation = navigationRevision;
    final revision = session.revision;
    bool current() =>
        mounted &&
        activeStore == workspace &&
        navigation == navigationRevision &&
        sessions[session.path] == session &&
        revision == session.revision &&
        !composing(session);
    while (current()) {
      final disk = await diskVersion(session.path);
      var transferred = false;
      try {
        if (!mounted || !current()) return;
        final stale = disk == null || !session.sameBaseline(disk);
        if (disk == null) {
          markExternal(session, _ExternalState.missing);
        } else if (stale && session.acceptMatchingDisk(disk)) {
          markExternal(session, null);
          return;
        } else if (stale && session.dirty) {
          markExternal(session, _ExternalState.conflict);
        }
        final choice = await showPanelDialog<DocumentReviewChoice>(
          context: context,
          builder: (_) => DocumentReviewDialog(
            path: displayPath(session.path),
            draft: session.text,
            disk: disk?.text,
            stale: stale,
            recovering: false,
          ),
        );
        if (!current()) return;
        if (choice == DocumentReviewChoice.saveCopy) {
          await saveDraftCopy(session);
          return;
        }
        final overwrite = choice == DocumentReviewChoice.overwrite;
        if (disk == null ||
            (!overwrite && choice != DocumentReviewChoice.useDisk)) {
          return;
        }
        if (stale &&
            !await confirm(
              s.get(overwrite ? 'externalOverwritePrompt' : 'reloadPrompt'),
            )) {
          return;
        }
        if (!current()) return;
        if (overwrite) {
          await writeDocument(session, reviewedDisk: disk);
        } else {
          await draftBackup.flush();
          if (!current()) return;
          final snapshot = DocumentDraft.capture(workspace, session);
          transferred = true;
          await installSession(
            disk,
            workspace,
            navigation,
            expected: session,
            expectedRevision: revision,
            stillCurrent: current,
            verifyDisk: true,
          );
          await draftStore.discard(snapshot);
          await refreshChanged([session.path]);
        }
        return;
      } on AppError catch (error) {
        if (error.code != AppErrorCode.fileChangedExternally) rethrow;
        // A reviewed version expired. Repeat the comparison with a fresh read.
      } finally {
        if (!transferred) disk?.dispose();
        monitor?.recheck();
      }
    }
  }

  Future<void> writeDocument(
    DocumentSession session, {
    DocumentSession? reviewedDisk,
  }) async {
    rebuild(() => manualWrites.add(session));
    try {
      await persistDocument(session, reviewedDisk: reviewedDisk);
    } catch (error) {
      final code = error is AppError ? error.code : AppErrorCode.storageFailed;
      if (code == AppErrorCode.fileChangedExternally ||
          code == AppErrorCode.operationCancelled) {
        rethrow;
      }
      if (mounted && sessions[session.path] == session && session.dirty) {
        saveFailures[session] = code;
        monitor?.recheck();
      } else {
        rethrow;
      }
    } finally {
      if (mounted) rebuild(() => manualWrites.remove(session));
    }
  }

  Future<void> persistDocument(
    DocumentSession session, {
    DocumentSession? reviewedDisk,
  }) async {
    final workspace = activeStore;
    if (documentLocked(session.path)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    final link = linkedDocuments[session.path];
    if (session.path.startsWith(LinkedDocument.keyPrefix) && link == null) {
      throw const AppError(AppErrorCode.linkAccessLost);
    }
    final outcome =
        await (link?.save(
              session,
              workspace.queue,
              reviewedDisk: reviewedDisk,
            ) ??
            workspace.save(session, reviewedDisk: reviewedDisk));
    if (!mounted ||
        workspace != activeStore ||
        sessions[session.path] != session) {
      return;
    }
    markExternal(session, null);
    saveFailures.remove(session);
    await draftBackup.flush();
    await refreshChanged([session.path]);
    if (outcome.cleanupFailed && mounted) {
      showMessage(s.get('saveCleanupWarning'));
    } else if (mounted && selected == session.path && !session.dirty) {
      transientNotice(s.get('saved'));
    }
  }

  Future<void> saveDocument(DocumentSession session) =>
      withManualAction(session, () => saveManually(session));

  Future<void> saveManually(DocumentSession session) async {
    if (composing(session)) return;
    if (!session.dirty && monitor != null) {
      monitor!.recheck();
      return;
    }
    final state = externalStates[session];
    if (state != null) {
      await reviewVersions(session);
      return;
    }
    try {
      await writeDocument(session);
    } on AppError catch (e) {
      monitor?.recheck();
      if (e.code == AppErrorCode.fileChangedExternally && mounted) {
        await reviewVersions(session);
      } else {
        rethrow;
      }
    }
  }

  Future<void> saveDraftCopy(
    DocumentSession session, {
    String? detachedName,
  }) async {
    final workspace = activeStore;
    final name = detachedName ?? p.basename(displayPath(session.path));
    final values = await form(
      ['filename'],
      prompt: detachedName == null
          ? null
          : s
                .get('draftCopyLocation')
                .replaceAll('{workspace}', workspaceLabel),
      initial: ['${p.basenameWithoutExtension(name)} (1)${p.extension(name)}'],
    );
    if (values == null ||
        !mounted ||
        activeStore != workspace ||
        (detachedName == null && sessions[session.path] != session)) {
      return;
    }
    if (documentLocked(values.single)) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    final path = await workspace.import(values.single, [
      if (session.hasBom) ...[239, 187, 191],
      ...utf8.encode(session.text),
    ]);
    await refreshChanged([path]);
    if (mounted) {
      showMessage(s.get('draftCopySaved').replaceAll('{path}', path));
    }
  }
}
