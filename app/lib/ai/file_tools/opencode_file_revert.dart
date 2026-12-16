import 'dart:math';

import '../session/session_store.dart';
import 'opencode_turn_file_backup.dart';

/// Connects the OpenCode staged transcript boundary to StarMD's private
/// file-level journal. This does not open a repository, read Git state, or
/// wire the production chat UI.
final class OpenCodeFileRevert {
  OpenCodeFileRevert(this.sessions, this.backup);

  final OpenCodeSessionStore sessions;
  final OpencodeTurnFileBackup backup;

  static String _intent() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void reconcile(String sessionId) {
    for (final intent in sessions.committedFileRevertIntents(sessionId)) {
      backup.commit(sessionId, intentId: intent);
    }
  }

  Future<OpencodeTurnFileReport> stage(String sessionId, String messageId) =>
      sessions.withFileRevert(sessionId, () async {
        reconcile(sessionId);
        final intent = _intent();
        late final OpencodeTurnFileReport report;
        try {
          await sessions.stageRevert(
            sessionId,
            messageId,
            fileRevertIntent: intent,
            beforeStage: () async {
              final turns = sessions.fileRevertTurns(sessionId, messageId);
              await sessions.stopSubagentsForTurns(sessionId, turns);
              report = await backup.stage(
                sessionId: sessionId,
                turnIds: turns,
                intentId: intent,
              );
              if (!report.complete) throw const _Partial();
            },
          );
        } on _Partial {
          // Successfully restored paths keep their durable staged receipts;
          // a retry does not overwrite files which failed their checks.
        }
        return report;
      });

  Future<OpencodeTurnFileReport> clear(String sessionId) =>
      sessions.withFileRevert(sessionId, () async {
        reconcile(sessionId);
        // A partial restore can exist before a transcript boundary was
        // published. Clearing must restore its successful paths, too.
        final report = await backup.clear(sessionId);
        if (report.complete) await sessions.clearRevert(sessionId);
        return report;
      });

  void commit(String sessionId) {
    sessions.commitRevert(sessionId);
    reconcile(sessionId);
  }
}

final class _Partial implements Exception {
  const _Partial();
}
