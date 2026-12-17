part of '../main.dart';

extension _WorkspaceLoading on _HomeState {
  /// Release the global action as soon as the root is browsable. Consumers of
  /// backups and Git wait for their own data, independently of path discovery.
  Future<void> refresh({RepositorySnapshot? inspected}) async {
    final workspace = activeStore;
    final listing = WorkspaceBrowser(
      workspace,
      excludeDirectory: workspaces.isHidden,
    );
    browser?.dispose();
    browser = listing;
    publishedIndexRevision = -1;
    activeChat = chatForRoot(workspace.root.absolute.path);
    listing.addListener(() => publishBrowser(listing));
    startWorkspaceMetadata(inspected: inspected);
    try {
      await listing.load('');
    } on AppError {
      if (mounted && identical(browser, listing)) {
        for (final chat in rootChats) {
          chat.useWorkspaceIndex(const [], partial: true);
        }
        paths = [];
        directories = [];
      }
      rethrow;
    } finally {
      if (mounted && identical(browser, listing)) rebuild(() {});
    }
    if (mounted && identical(browser, listing)) {
      unawaited(discoverPaths(listing));
    }
  }

  Future<void> discoverPaths(WorkspaceBrowser listing) async {
    try {
      await listing.discover();
      if (mounted && identical(browser, listing)) publishBrowser(listing);
    } on AppError catch (e, stack) {
      widget.diagnostics?.record(DiagnosticStage.background, e, stack);
      if (mounted && identical(browser, listing)) showMessage(s.error(e.code));
    }
  }

  void publishBrowser(WorkspaceBrowser listing) {
    if (!mounted || !identical(browser, listing)) return;
    if (listing.discovered &&
        publishedIndexRevision != listing.authorizationRevision) {
      publishedIndexRevision = listing.authorizationRevision;
      paths = List.unmodifiable(listing.files.toList()..sort());
      directories = listing.directories.toList()..sort();
      for (final chat in rootChats) {
        chat.useWorkspaceIndex(
          paths,
          partial: listing.indexIncomplete,
          unreadableDirectories: listing.unreadableDirectories,
        );
      }
      if (historyLoaded) {
        unawaited(
          aiService.recover(rootChats).catchError((
            Object error,
            StackTrace stack,
          ) {
            widget.diagnostics?.record(
              DiagnosticStage.background,
              error,
              stack,
            );
          }),
        );
      }
    }
    rebuild(() {});
  }

  /// A known mutation invalidates just its old/new entries and parents.
  Future<void> refreshChanged(
    Iterable<String> changed, {
    bool waitForIndex = false,
  }) async {
    final listing = browser;
    if (listing == null) return refresh();
    await listing.refreshPaths(changed);
    if (!mounted || listing != browser) return;
    startWorkspaceMetadata();
    if (waitForIndex) {
      await discoverPaths(listing);
    } else {
      unawaited(discoverPaths(listing));
    }
  }

  Future<void> waitForMetadata(DocumentStore owner) async {
    while (mounted && identical(owner, activeStore)) {
      final read = metadataRead;
      await read;
      if (identical(metadataRead, read)) break;
    }
  }

  void startWorkspaceMetadata({RepositorySnapshot? inspected}) {
    final revision = ++metadataRevision;
    final store = activeStore;
    final id = workspaces.activeId;
    bool current() =>
        mounted &&
        revision == metadataRevision &&
        identical(store, activeStore);
    Future<void> loadBackups() async {
      try {
        await backups.list();
        if (!current()) return;
        rebuild(() {
          backupFailure = null;
        });
      } catch (error, stack) {
        if (!current()) return;
        widget.diagnostics?.record(DiagnosticStage.background, error, stack);
        rebuild(() {
          backupFailure = error is AppError
              ? error.code
              : AppErrorCode.draftStorageFailed;
        });
      }
    }

    Future<void> linksForWorkspace() async {
      try {
        final links = await linkedIndex.list(id);
        if (!current()) return;
        rebuild(() {
          linkedDocuments
            ..clear()
            ..addEntries(
              links
                  .where(
                    (l) => l.isContentUri || !workspaces.isHidden(l.source),
                  )
                  .map((l) => MapEntry(l.key, l)),
            );
        });
      } catch (error, stack) {
        if (!current()) return;
        widget.diagnostics?.record(DiagnosticStage.background, error, stack);
        showMessage(
          s.error(error is AppError ? error.code : AppErrorCode.storageFailed),
        );
      }
    }

    Future<void> catalog() async {
      try {
        final projects = await workspaces.projectIds();
        if (current()) rebuild(() => projectIds = projects);
      } on FileSystemException catch (error, stack) {
        if (!current()) return;
        widget.diagnostics?.record(DiagnosticStage.background, error, stack);
        showMessage(s.error(AppErrorCode.storageFailed));
      }
    }

    Future<void> inspectGit() async {
      final request = ++gitRevision;
      try {
        final external = workspaces.entries.any(
          (e) => e.id == id && e.externalPath != null,
        );
        final root = await WorkspaceManager.gitRootForDirectory(
          store.root.path,
          searchParents: external,
        );
        final here = root != null && p.equals(root, store.root.path);
        final snapshot = here
            ? inspected ??
                  await RepositoryService(store)
                      .execute(RepositoryCommand.status)
            : null;
        if (!current() || request != gitRevision) return;
        final settings = snapshot == null
            ? null
            : await readRemoteSettings(store);
        if (!current() || request != gitRevision) return;
        rebuild(() {
          remoteSettings = settings;
          repository = snapshot;
          repositoryReadError = null;
          canInitializeRepository = root == null;
          enclosingRepository = here ? null : root;
        });
      } catch (error, stack) {
        if (!current() || request != gitRevision) return;
        widget.diagnostics?.record(DiagnosticStage.background, error, stack);
        rebuild(() {
          repository = null;
          repositoryReadError = error is AppError
              ? error.code
              : AppErrorCode.gitRepositoryUnavailable;
          canInitializeRepository = false;
          enclosingRepository = null;
        });
      }
    }

    // Git controls depend on a snapshot of this exact generation.
    remoteSettings = null;
    repository = null;
    canInitializeRepository = false;
    enclosingRepository = null;
    metadataRead = Future.wait([loadBackups(), linksForWorkspace()])
        .then((_) {});
    unawaited(catalog());
    gitRead = inspectGit();
  }
}
