part of '../main.dart';

extension _DraftHub on _HomeState {
  Widget recoveryNotice() {
    final count = draftStore.entries.length;
    final failure = draftLoadFailure ?? draftBackup.failure;
    if (count == 0 && failure == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (failure != null) ...[
          Text(
            s.error(failure),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          if (Platform.isWindows && failure == AppErrorCode.draftIncompatible)
            TextButton(
              onPressed: busy
                  ? null
                  : () => run(() => openInFileManager(draftStore.file)),
              child: Text(s.get('openInExplorer')),
            ),
        ],
        if (count != 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Material(
              color: context.panelColor,
              borderRadius: BorderRadius.circular(11),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('draft-hub'),
                onTap: busy ? null : showDraftHub,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.history,
                        size: 20,
                        color: context.secondaryText,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          s.draftCount(
                            count,
                            MaterialLocalizations.of(context)
                                .formatDecimal(count),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        s.get('draftView'),
                        style: TextStyle(color: context.secondaryText),
                      ),
                      const Icon(Icons.chevron_right, size: 18),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  WorkspaceEntry? draftWorkspace(DocumentDraft draft) {
    final path = draft.localPath;
    if (path != null && workspaces.isHidden(path)) return null;
    final exact = workspaces.entryForRoot(draft.root);
    if (exact != null && !workspaces.isHidden(draft.root)) return exact;
    if (path == null) return null;
    return workspaces.entries
        .where(
          (entry) =>
              p.isWithin(workspaces.store(entry.id).root.absolute.path, path),
        )
        .firstOrNull;
  }

  Future<void> showDraftHub() async {
    List<DocumentDraft>? snapshot;
    await run(() async {
      snapshot = await draftStore.listAll();
    });
    if (!mounted || snapshot == null || snapshot!.isEmpty) return;
    final drafts = List.of(snapshot!)
      ..sort(
        (a, b) => (b.editedAt?.millisecondsSinceEpoch ?? 0).compareTo(
          a.editedAt?.millisecondsSinceEpoch ?? 0,
        ),
      );
    final choice = await Navigator.of(context).push<DocumentDraft>(
      MaterialPageRoute(
        builder: (_) => DraftListPage(
          drafts: drafts,
          workspaceLabel: (draft) {
            final entry = draftWorkspace(draft);
            return entry == null ? draft.root : entryLabel(entry);
          },
          canOpen: (draft) => draftWorkspace(draft) != null,
        ),
      ),
    );
    if (!mounted || choice == null) return;
    await run(() => openListedDraft(choice));
  }

  Future<void> openListedDraft(DocumentDraft choice) async {
    // The list is a snapshot. Never restore it over a newer edit or save.
    final latest = (await draftStore.listAll())
        .where((d) => d.key == choice.key)
        .firstOrNull;
    if (!mounted) return;
    if (latest == null) {
      showMessage(s.get('draftNoLongerPending'));
      return;
    }
    final entry = draftWorkspace(latest);
    if (entry == null) {
      await previewDetached(latest);
      return;
    }
    final local = latest.inWorkspace(activeStore);
    if (local != null && sessions.containsKey(sessionPath(local.path))) {
      await open(local.path);
      return;
    }
    if (await latest.inspect() == DraftAccess.unavailable) {
      if (mounted) await previewDetached(latest);
      return;
    }
    if (!mounted) return;
    if (entry.id != workspaces.activeId) {
      try {
        await selectWorkspace(entry.id);
      } on AppError {
        if (draftBackup.failure != null) rethrow;
        if (mounted) await previewDetached(latest);
        return;
      }
    }
    if (!mounted) return;
    recoverable = await draftStore.list(activeStore);
    if (!mounted) return;
    final target = recoverable.where((d) => d.key == latest.key).firstOrNull;
    if (target == null) {
      showMessage(s.get('draftNoLongerPending'));
      return;
    }
    revealParents(target.path);
    await open(target.path);
  }

  Future<void> previewDetached(DocumentDraft draft) async {
    final name = p.basename(draft.localPath ?? draft.path);
    final copy = await showPanelDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 580,
          child: SingleChildScrollView(child: SelectableText(draft.text)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.get('externalClose')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.get('saveDraftCopy')),
          ),
        ],
      ),
    );
    if (!mounted || copy != true) return;
    final session = draft.restore();
    try {
      await saveDraftCopy(session, detachedName: name);
    } finally {
      session.dispose();
    }
  }
}
