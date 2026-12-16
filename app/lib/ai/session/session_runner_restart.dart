part of 'session_runner.dart';

/// StarMD's private filesystem journal is keyed by a turn, not an individual
/// tool receipt. A restart can report verified effects but must not guess which
/// call wrote them or turn an unsettled tool into a fictitious success.
typedef SessionRestartFileEvidence = ({
  List<String> confirmed,
  List<String> unchanged,
  List<String> ambiguous,
});

/// The app adapter resolves the owning turn and checks journal paths under
/// live authority. Files that are no longer accessible must not be returned.
typedef SessionRestartFileCheck =
    FutureOr<SessionRestartFileEvidence?> Function(
      String sessionId,
      String assistantMessageId,
    );

extension on OpenCodeSessionRunner {
  Future<void> _reportRestartFiles(
    String sessionId,
    SessionRunCancellation cancellation,
  ) async {
    final check = _checkRestartFiles;
    if (check == null) return;
    // A recovered child admission can be delivered before the first resumed
    // drain. It is a new inbox message, not the end of the interrupted run.
    // The assistant ID still resolves to the file journal's original owner.
    final last = _store
        .messages(sessionId)
        .reversed
        .takeWhile((message) => message.kind != SessionMessageKind.idle)
        .where((message) => message.kind == SessionMessageKind.assistant)
        .firstOrNull;
    if (last == null) return;

    String text;
    try {
      final evidence = await check(sessionId, last.id);
      cancellation.check();
      if (evidence == null ||
          (evidence.confirmed.isEmpty &&
              evidence.unchanged.isEmpty &&
              evidence.ambiguous.isEmpty)) {
        return;
      }
      text = [
        'The file journal was checked after the restart. No earlier tool call was run again.',
        if (evidence.confirmed.isNotEmpty)
          'Recorded effects still on disk: ${jsonEncode(evidence.confirmed)}.',
        if (evidence.unchanged.isNotEmpty)
          'Unfinished attempts whose files still match their prior state: ${jsonEncode(evidence.unchanged)}.',
        if (evidence.ambiguous.isNotEmpty)
          'Unverified effects or later changes: ${jsonEncode(evidence.ambiguous)}. Inspect the current files before deciding on a new action; do not repeat the prior call blindly.',
      ].join('\n');
    } on SessionRunInterrupted {
      rethrow;
    } on AppError {
      cancellation.check();
      text = 'The previous file effects could not be verified after the restart. No earlier tool call was run again. Inspect the current files before deciding on a new action.';
    }
    _store.recordSynthetic(
      sessionId,
      text,
      description: 'File effects after restart',
      metadata: const {'notice': 'restart-files'},
    );
  }
}
