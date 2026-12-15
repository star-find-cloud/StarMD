import 'dart:io';

import '../core/errors/app_error.dart';
import 'chat_history_store.dart';
import 'chat_session.dart';
import 'token_usage.dart';

/// A turn from the old store, not a new session message or tool event.
typedef LegacyChatTurn = ({
  String prompt,
  String response,
  ChatTurnState state,
  DateTime? startedAt,
  String? modelLabel,
  String? modelApiId,
  AppErrorCode? error,
  int attempt,
  bool reportedFileChanges,
  List<TokenUsage> usage,
  List<HistoryProposal> receipts,
});

/// Display data only. Workspace and folder are historical labels, not grants.
typedef LegacyConversation = ({
  String id,
  String workspace,
  String? folder,
  String draft,
  bool archived,
  String? trashId,
  String? modelId,
  String? modelApiId,
  List<LegacyChatTurn> turns,
});

/// Reads the committed legacy JSON using its existing recovery rules. Loading
/// may acquire the legacy file lock; no history payload or new session store
/// is written. The old runtime object is used only to reuse its decoder.
final class LegacyChatArchive {
  const LegacyChatArchive(this.directory);
  final Directory directory;

  Future<List<LegacyConversation>> read() async {
    final records = await ChatHistoryStore(directory).load();
    return List.unmodifiable(records.map(_display));
  }

  static LegacyConversation _display(Map<String, dynamic> record) {
    // No application create callback: decoding never attaches a history
    // writer or enters the UI path that recovers old proposals.
    final chat = ChatSession.fromHistoryJson(record);
    try {
      return (
        id: chat.historyId,
        workspace: chat.workspace,
        folder: chat.folder,
        draft: chat.draft.text,
        archived: chat.archived,
        trashId: chat.trashId,
        modelId: chat.restoredModelId,
        modelApiId: chat.restoredModelApiId,
        turns: List.unmodifiable([
          for (final turn in chat.turns)
            (
              prompt: turn.request.prompt,
              response: turn.response,
              state: turn.state,
              startedAt: turn.startedAt,
              modelLabel: turn.displayModelName,
              modelApiId: turn.displayModelApiId,
              error: turn.error,
              attempt: turn.attempt,
              reportedFileChanges: turn.filesChanged,
              usage: turn.usage,
              receipts: turn.historyProposals,
            ),
        ]),
      );
    } finally {
      chat.dispose();
    }
  }
}
