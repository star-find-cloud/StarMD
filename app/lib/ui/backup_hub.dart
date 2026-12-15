part of '../main.dart';

extension _BackupHub on _HomeState {
  Widget backupEntry() {
    final error = backupFailure ?? editingBackup.failure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('backup-hub'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: const Icon(Icons.restore),
          title: Text(s.get('backupTitle')),
          trailing: const Icon(Icons.chevron_right),
          onTap: busy ? null : () => run(showBackups),
        ),
        if (error != null)
          Text(
            s.error(error),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }

  Future<void> showBackups() async {
    final workspace = activeStore;
    final root = workspace.root.absolute.path;
    final project = workspaceLabel;
    await waitForMetadata(workspace);
    await editingBackup.flush();
    if (!mounted || workspace != activeStore) return;
    final navigator = Navigator.of(context);
    while (mounted && workspace == activeStore) {
      final copies = (await backups.list())
          .where((e) => p.equals(e.root, root))
          .toList();
      if (!mounted || workspace != activeStore) return;
      if (backupFailure != null) rebuild(() => backupFailure = null);
      final entry = await navigator.push<DocumentBackup>(
        MaterialPageRoute(
          builder: (_) => BackupListPage(
            entries: copies,
            project: project,
            links: linkedDocuments,
          ),
        ),
      );
      if (!mounted || entry == null || workspace != activeStore) return;
      if (await previewBackup(entry, project, workspace)) return;
    }
  }

  Future<bool> previewBackup(
    DocumentBackup entry,
    String project,
    DocumentStore workspace,
  ) async {
    final bytes = await backups.read(entry);
    if (!mounted || workspace != activeStore) return true;
    final path = entry.path;
    final navigation = navigationRevision;
    final link = linkedDocuments[path];
    bool hidden() => link == null
        ? workspaces.isHidden(p.join(entry.root, path))
        : !link.isContentUri && workspaces.isHidden(link.source);
    DocumentSession? disk;
    var canRecreate = false;
    if (!hidden()) {
      try {
        disk = await diskVersion(path);
        if (disk == null && !path.startsWith(LinkedDocument.keyPrefix)) {
          // resolve checks every parent, including links and the workspace root.
          final target = await workspace.resolve(path);
          canRecreate =
              await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.notFound;
        }
      } on AppError {
        // A revoked link or inaccessible target must not hide the private copy.
      } on FileSystemException {
        // Keep the preview available even when the original volume is offline.
      }
    }
    try {
      if (!mounted || workspace != activeStore) return true;
      final existing = sessions[sessionPath(path)];
      final revision = existing?.revision;
      bool occupied() =>
          existing != null &&
          (existing.dirty ||
              composing(existing) ||
              manualWrites.contains(existing) ||
              automaticWrites.contains(existing) ||
              manualActions.contains(existing));
      bool current() =>
          mounted &&
          workspace == activeStore &&
          navigationRevision == navigation &&
          sessions[sessionPath(path)] == existing &&
          existing?.revision == revision &&
          !occupied() &&
          !hidden() &&
          !documentLocked(path) &&
          linkedDocuments[path] == link;
      final blocked =
          (disk == null && !canRecreate) ||
              (existing != null && existing.path != path)
          ? s.get('backupUnavailable')
          : occupied()
          ? s.get('backupUnsaved')
          : documentLocked(path)
          ? s.error(AppErrorCode.repositoryBusy)
          : null;
      final target = backupPath(entry, link);
      final restore = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => BackupPreviewPage(
            entry: entry,
            target: target,
            project: project,
            body: utf8.decode(bytes),
            current: disk?.text,
            blocked: blocked,
          ),
        ),
      );
      if (!mounted || restore != true || blocked != null) {
        return false;
      }
      final confirmRestore = await showPanelDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.get('backupConfirmTitle')),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(project),
              Text(target, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Text(s.get(canRecreate ? 'backupRecreate' : 'backupConfirmBody')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(s.get('cancel')),
            ),
            FilledButton(
              key: const ValueKey('backup-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.get('backupConfirm')),
            ),
          ],
        ),
      );
      if (confirmRestore != true) return false;
      if (!current()) throw const AppError(AppErrorCode.editorChanged);
      if (canRecreate && !listEquals(await backups.read(entry), bytes)) {
        throw const AppError(AppErrorCode.draftStorageFailed);
      }
      final restored = DocumentSession.fromBytes(path, bytes);
      var transferred = false;
      try {
        var cleanupFailed = false;
        if (canRecreate) {
          await workspace.restoreMissing(path, bytes, stillCurrent: current);
        } else {
          final result = await backups.save(
            workspace,
            restored,
            link: link,
            reviewedDisk: disk,
            stillCurrent: current,
            preserveId: entry.id,
          );
          cleanupFailed = result.cleanupFailed;
        }
        transferred = true;
        await installSession(
          restored,
          workspace,
          navigation,
          expected: existing,
          expectedRevision: revision,
          stillCurrent: current,
          verifyDisk: true,
        );
        if (!mounted || workspace != activeStore) return true;
        rebuild(() {
          selected = path;
          if (link == null) revealParents(path);
        });
        transientNotice(
          s.get(cleanupFailed ? 'saveCleanupWarning' : 'backupRestored'),
        );
        await backgroundDirectoryAction(() => refreshChanged([path]));
        return true;
      } finally {
        if (!transferred) restored.dispose();
      }
    } finally {
      disk?.dispose();
    }
  }
}
