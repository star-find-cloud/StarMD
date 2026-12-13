part of '../main.dart';

extension _AiActions on _HomeState {
  Future<LiveDocumentController> aiDocument(String path) async {
    final owner = activeStore;
    await waitForDrafts(owner);
    if (!mounted ||
        activeStore != owner ||
        documentLocked(path) ||
        workspaces.isHidden(p.join(owner.root.absolute.path, path))) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    path = sessionPath(path);
    if (!sessions.containsKey(path)) {
      final workspace = activeStore, navigation = navigationRevision;
      final pending = recoverable
          .where((d) => d.identifies(workspace, path))
          .firstOrNull;
      if (pending != null) {
        throw const AppError(AppErrorCode.aiDraftRecoveryRequired);
      }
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

  Future<void> reviewAiPatch(AiEditProposal proposal, String workspace) async {
    if (busy || !proposal.pending) return;
    final owner = activeChat;
    final turn = owner.turns
        .where((t) => t.reviewableProposals.contains(proposal))
        .firstOrNull;
    bool authorized() =>
        !documentLocked(proposal.snapshot.path) &&
        identical(owner, activeChat) &&
        turn != null &&
        turn.reviewableProposals.contains(proposal) &&
        owner.allowsReview(turn, aiService);
    if (!authorized()) throw const AppError(AppErrorCode.aiContextChanged);
    final applied = await showPanelDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AiPatchReviewDialog(
        proposal: proposal,
        reject: () {
          if (!authorized() || !proposal.reject()) {
            throw const AppError(AppErrorCode.aiContextChanged);
          }
          owner.proposalStateChanged();
          unawaited(savePendingProposals(owner));
          scheduleHistorySave(immediate: true);
        },
        apply: () async {
          final path = sessionPath(proposal.snapshot.path);
          final previous = sessions[path];
          if (previous != null) manualActions.add(previous);
          try {
            await aiService.apply(proposal, workspace, authorized: authorized);
            owner.proposalStateChanged();
            unawaited(savePendingProposals(owner));
            scheduleHistorySave(immediate: true);
            if (mounted && workspace == activeStore.root.absolute.path) {
              final session = sessions[path];
              if (session != null) {
                _holdReview(session, proposal.snapshot.raw);
              }
            }
          } finally {
            if (previous != null) manualActions.remove(previous);
          }
        },
      ),
    );
    if (!mounted) return;
    if (applied == true) {
      if (turn?.reviewableProposals.any((p) => p.pending) != true) {
        rebuild(() {
          selected = sessionPath(proposal.snapshot.path);
          tab = 0;
          detail = null;
        });
      }
      transientNotice(s.get('aiDraftApplied'));
    }
  }

  Future<void> reviewAiBatchPatches(ChatTurn turn, String workspace) async {
    if (busy) return;
    final owner = activeChat;
    final pending = [
      for (final proposal in turn.reviewableProposals)
        if (proposal.pending) proposal,
    ];
    if (pending.length < 2) return;
    bool authorizedFor(AiEditProposal proposal) =>
        !documentLocked(proposal.snapshot.path) &&
        identical(owner, activeChat) &&
        turn.reviewableProposals.contains(proposal) &&
        owner.allowsReview(turn, aiService);
    if (!identical(owner, activeChat) || !owner.allowsReview(turn, aiService)) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    AiEditProposal? lastApplied;
    final applied = await showPanelDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AiBatchPatchReviewDialog(
        proposals: pending,
        reject: (proposal) {
          if (!authorizedFor(proposal) || !proposal.reject()) {
            throw const AppError(AppErrorCode.aiContextChanged);
          }
          owner.proposalStateChanged();
          unawaited(savePendingProposals(owner));
          scheduleHistorySave(immediate: true);
        },
        apply: (proposal) async {
          final path = sessionPath(proposal.snapshot.path);
          final previous = sessions[path];
          if (previous != null) manualActions.add(previous);
          try {
            await aiService.apply(
              proposal,
              workspace,
              authorized: () => authorizedFor(proposal),
            );
            lastApplied = proposal;
            owner.proposalStateChanged();
            unawaited(savePendingProposals(owner));
            scheduleHistorySave(immediate: true);
            if (mounted && workspace == activeStore.root.absolute.path) {
              final session = sessions[path];
              if (session != null) {
                _holdReview(session, proposal.snapshot.raw);
              }
            }
          } finally {
            if (previous != null) manualActions.remove(previous);
          }
        },
      ),
    );
    if (!mounted) return;
    if (applied == true && lastApplied != null) {
      if (turn.reviewableProposals.any((p) => p.pending) != true) {
        rebuild(() {
          selected = sessionPath(lastApplied!.snapshot.path);
          tab = 0;
          detail = null;
        });
      }
      transientNotice(s.get('aiDraftApplied'));
    }
  }

  // Undoing then redoing the exact review is not a new authored change.
  // Stop following this pair after a save or the first unrelated edit.
  void _holdReview(DocumentSession session, String before) {
    final schedule = autoSaves[session];
    if (schedule == null) return;
    final result = session.text;
    schedule.holdDraft();
    void follow() {
      if (session.text == result && session.dirty) {
        schedule.holdDraft();
      } else if (session.text != before) {
        session.removeListener(follow);
      }
    }

    session.addListener(follow);
  }

  Future<void> reviewAiGit(AiGitProposal proposal, String workspace) async {
    guardRepository();
    final store = activeStore;
    final owner = activeChat;
    final turn = owner.turns
        .where((t) => t.reviewableGitProposals.contains(proposal))
        .firstOrNull;
    bool authorized() =>
        !repositoryLocked &&
        identical(owner, activeChat) &&
        turn != null &&
        turn.reviewableGitProposals.contains(proposal) &&
        owner.allowsReview(turn, aiService);
    if (!authorized() ||
        proposal.applied ||
        store.root.absolute.path != workspace) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final service = RepositoryService(store);
    final latest = await service.execute(
      RepositoryCommand.status,
      path: proposal.path,
    );
    if (!mounted || !identical(activeStore, store)) return;
    final path = proposal.path;
    final stage = proposal.kind == AiGitProposalKind.stage;
    String diff;
    if (stage) {
      final file = path!;
      if (sessions[file]?.dirty == true) {
        throw const AppError(AppErrorCode.aiGitSaveFirst);
      }
      if (!latest.unstaged.contains(file)) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
      diff = latest.pathDiff ?? '';
      if (diff.isEmpty) throw const AppError(AppErrorCode.aiContextChanged);
    } else {
      if (latest.staged.isEmpty) {
        throw const AppError(AppErrorCode.nothingStaged);
      }
      if (!latest.staged.every(proposal.allowedPaths.contains)) {
        throw const AppError(AppErrorCode.aiGitUnapprovedIndex);
      }
      diff = latest.stagedDiff;
    }
    if (!mounted || !identical(activeStore, store)) return;
    final confirmed = await showPanelDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(
          s
              .get(stage ? 'aiStageReview' : 'aiCommitReview')
              .replaceAll('{path}', path ?? ''),
        ),
        content: SizedBox(
          width: 680,
          child: SingleChildScrollView(
            child: SelectableText(
              [
                s
                    .get('aiGitReviewBranch')
                    .replaceAll('{branch}', latest.branch),
                if (path != null) path else ...latest.staged,
                if (proposal.message != null) proposal.message!,
                '',
                diff,
              ].join('\n'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.get('confirm')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !identical(activeStore, store)) return;
    List<String>? identity;
    if (!stage) {
      identity = await form(
        ['name', 'email', 'message'],
        initial: ['', '', proposal.message!],
        validate: (values) =>
            RepositoryService.validCommit(values[0], values[1], values[2])
            ? null
            : s.error(AppErrorCode.invalidInput),
      );
      if (identity == null || !mounted || !identical(activeStore, store)) {
        return;
      }
    }
    if (path != null && sessions[path]?.dirty == true) {
      throw const AppError(AppErrorCode.aiGitSaveFirst);
    }
    if (!authorized()) throw const AppError(AppErrorCode.aiContextChanged);
    final updated = await service.execute(
      stage ? RepositoryCommand.stage : RepositoryCommand.commit,
      path: path,
      name: identity?[0],
      email: identity?[1],
      message: identity?[2],
      reviewed: latest,
    );
    if (mounted && identical(activeStore, store)) {
      rebuild(() {
        proposal.applied = true;
        owner.proposalStateChanged();
        repository = updated;
      });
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
