part of '../main.dart';

enum _ExternalState { conflict, deferred, missing, unreadable }

extension _ExternalChanges on _HomeState {
  void watchVisibleDocument() {
    monitor?.dispose();
    monitor = null;
    checkAfterAction = false;
    final path = selected;
    if (path == null || !Platform.isWindows) return;
    final link = linkedDocuments[path];
    if (link?.isContentUri == true ||
        (link == null && path.startsWith(LinkedDocument.keyPrefix))) {
      return;
    }
    late final ExternalMonitor watcher;
    monitor = watcher = ExternalMonitor(
      file: File(link?.source ?? p.join(activeStore.root.path, path)),
      onStable: () => checkExternal(watcher, path),
    );
  }

  bool composing(DocumentSession session) {
    final source = controllers[session.path];
    return source != null &&
        isDocumentComposing(source, liveControllers[session.path]);
  }

  void markExternal(DocumentSession session, _ExternalState? state) {
    if (!mounted ||
        sessions[session.path] != session ||
        externalStates[session] == state) {
      return;
    }
    rebuild(() {
      if (state == null) {
        externalStates.remove(session);
      } else {
        externalStates[session] = state;
      }
    });
  }

  Future<void> checkExternal(ExternalMonitor watcher, String path) async {
    final session = sessions[path];
    if (!mounted || session == null || monitor != watcher) return;
    final generation = watcher.generation;
    final revision = session.revision;
    final workspace = activeStore;
    final navigation = navigationRevision;
    bool current() {
      if (!mounted ||
          watcher != monitor ||
          watcher.generation != generation ||
          sessions[path] != session ||
          navigation != navigationRevision ||
          activeStore != workspace) {
        return false;
      }
      if (busy) {
        checkAfterAction = true;
        return false;
      }
      if (revision != session.revision ||
          composing(session) ||
          automaticWrites.contains(session)) {
        watcher.recheck();
        return false;
      }
      return true;
    }

    if (!current()) return;
    DocumentSession? disk;
    try {
      disk = await diskVersion(path);
      if (!current()) return;
      if (disk == null) {
        markExternal(session, _ExternalState.missing);
        final moved = watcher.movedTo;
        if (moved != null &&
            !session.dirty &&
            !linkedDocuments.containsKey(path)) {
          await followRename(session, moved, current);
        }
        return;
      }
      if (session.acceptMatchingDisk(disk) || session.sameBaseline(disk)) {
        markExternal(session, null);
        return;
      }
      if (session.dirty) {
        if (externalStates[session] != _ExternalState.deferred) {
          markExternal(session, _ExternalState.conflict);
        }
        return;
      }
      final replacement = disk;
      disk = null; // installSession takes ownership, including stale results.
      await installSession(
        replacement,
        workspace,
        navigation,
        expected: session,
        expectedRevision: revision,
        stillCurrent: current,
      );
      if (mounted && monitor == watcher && sessions[path] == replacement) {
        previews[path] = replacement.text.substring(
          0,
          replacement.text.length.clamp(0, 512),
        );
        transientNotice(s.get('externalSynced'));
      }
    } on Exception catch (error) {
      if (!current()) return;
      if (error is AppError && error.code == AppErrorCode.editorChanged) return;
      markExternal(session, _ExternalState.unreadable);
      rethrow; // The monitor retries transient sharing violations with backoff.
    } finally {
      disk?.dispose();
    }
  }

  Future<void> followRename(
    DocumentSession session,
    String moved,
    bool Function() current,
  ) async {
    final store = activeStore;
    if (!p.isWithin(store.root.path, moved) || workspaces.isHidden(moved)) {
      return;
    }
    final target = p
        .relative(moved, from: store.root.path)
        .replaceAll('\\', '/');
    if (!DocumentStore.validRelativePath(target, markdownOnly: true) ||
        sessions.containsKey(sessionPath(target))) {
      return;
    }
    try {
      if ((await draftStore.list(store))
          .any((d) => d.identifies(store, target))) {
        return;
      }
      final disk = await store.open(target);
      if (!current() || !session.sameBaseline(disk)) {
        disk.dispose();
        return;
      }
      await installSession(
        disk,
        store,
        navigationRevision,
        expected: session,
        expectedRevision: session.revision,
        stillCurrent: current,
        verifyDisk: true,
      );
      if (!mounted || sessions[target] != disk) return;
      rebuild(() {
        paths = [
          ...paths.where((p) => p != session.path && p != target),
          target,
        ]..sort();
        previews[target] = previews.remove(session.path) ?? '';
        for (final chat in rootChats) {
          chat.rename(session.path, target);
        }
      });
    } on AppError {
      // Never guess a destination from similar file names or text alone.
    }
  }

  Widget externalIndicator(DocumentSession session) => IconButton(
    key: const ValueKey('external-indicator'),
    tooltip: s.get(switch (externalStates[session]) {
      _ExternalState.missing || _ExternalState.unreadable => 'externalRetry',
      _ => 'externalReview',
    }),
    icon: Icon(
      Icons.warning_amber_rounded,
      color: Theme.of(context).colorScheme.error,
    ),
    onPressed: busy
        ? null
        : () {
            final state = externalStates[session];
            if (state == _ExternalState.deferred ||
                state == _ExternalState.conflict) {
              run(() => compareDocument(session));
            } else {
              monitor?.recheck();
            }
          },
  );

  Widget externalBanner(DocumentSession session) {
    final state = externalStates[session];
    if (state == null || state == _ExternalState.deferred) {
      return const SizedBox.shrink();
    }
    final conflict = state == _ExternalState.conflict;
    return Material(
      key: const ValueKey('external-banner'),
      color: context.panelColor,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              s.get(
                conflict
                    ? 'externalConflict'
                    : state == _ExternalState.missing
                    ? 'externalMissing'
                    : 'externalUnreadable',
              ),
            ),
            if (conflict) ...[
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() => compareDocument(session)),
                child: Text(s.get('externalReview')),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => markExternal(session, _ExternalState.deferred),
                child: Text(s.get('externalLater')),
              ),
            ] else ...[
              TextButton(
                onPressed: busy ? null : () => monitor?.recheck(),
                child: Text(s.get('externalRetry')),
              ),
              if (state == _ExternalState.missing)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => addDocumentEntry('localImport'),
                  child: Text(s.get('externalLocate')),
                ),
              if (!session.dirty)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run(() => saveDraftCopy(session)),
                  child: Text(s.get('saveDraftCopy')),
                ),
              TextButton(
                onPressed: busy ? null : back,
                child: Text(s.get('externalClose')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
