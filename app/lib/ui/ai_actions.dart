part of '../main.dart';

extension _AiActions on _HomeState {
  Future<LiveDocumentController> aiDocument(String path) async {
    if (!sessions.containsKey(path)) {
      final workspace = activeStore, navigation = navigationRevision;
      final pending = recoverable.where((d) => d.path == path).firstOrNull;
      if (pending != null) {
        throw const AppError(AppErrorCode.aiDraftRecoveryRequired);
      }
      final session = await workspace.open(path);
      await installSession(session, workspace, navigation);
    }
    final controller = liveControllers[path];
    if (controller == null) {
      throw const AppError(AppErrorCode.editorInsertFailed);
    }
    return controller;
  }

  Future<void> reviewAiPatch(AiEditProposal proposal, String workspace) async {
    if (busy || proposal.applied) return;
    final applied = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AiPatchReviewDialog(
        proposal: proposal,
        apply: () => aiService.apply(proposal, workspace),
      ),
    );
    if (applied == true && mounted) {
      rebuild(() {
        selected = proposal.snapshot.path;
        tab = 0;
        detail = null;
      });
    }
  }

  void referenceSelection(DocumentSession session) {
    final source = controllers[session.path];
    if (source is! SourceTextController ||
        !source.selection.isValid ||
        source.selection.isCollapsed ||
        (source.value.composing.isValid &&
            !source.value.composing.isCollapsed)) {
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
