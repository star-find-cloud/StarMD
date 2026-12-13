part of '../main.dart';

extension _ChatHistoryActions on _HomeState {
  ChatSession watchHistoryChat(ChatSession chat) {
    var sending = chat.sending;
    chat.addListener(() {
      final transition = sending != chat.sending;
      sending = chat.sending;
      if (transition && !chat.sending) {
        unawaited(savePendingProposals(chat));
      }
      scheduleHistorySave(immediate: transition);
    });
    return chat;
  }

  Future<void> savePendingProposals(ChatSession chat) {
    final snapshot = [
      for (final (index, turn) in chat.turns.indexed)
        if (turn.reviewableProposals.isNotEmpty)
          (
            index: index,
            proposals: List<AiEditProposal>.of(turn.reviewableProposals),
          ),
    ];
    final workspace = chat.workspace;
    final sessionId = chat.historyId;
    return pendingProposalWrite = pendingProposalWrite.catchError((_) {}).then((
      _,
    ) async {
      for (final entry in snapshot) {
        try {
          await pendingProposals.save(
            workspaceRoot: workspace,
            sessionId: sessionId,
            turnIndex: entry.index,
            proposals: entry.proposals,
          );
        } catch (_) {
          // Sidecar persistence is best-effort; history receipts remain authoritative.
        }
      }
    });
  }

  Future<void> deletePendingProposals(ChatSession chat) {
    final workspace = chat.workspace;
    final sessionId = chat.historyId;
    final count = chat.turns.length;
    return pendingProposalWrite = pendingProposalWrite.catchError((_) {}).then((
      _,
    ) async {
      for (var i = 0; i < count; i++) {
        try {
          await pendingProposals.delete(
            workspaceRoot: workspace,
            sessionId: sessionId,
            turnIndex: i,
          );
        } catch (_) {}
      }
    });
  }

  Future<void> restorePendingProposalsFor(ChatSession chat) async {
    if (!mounted ||
        !chat.available ||
        !p.equals(chat.workspace, activeStore.root.absolute.path) ||
        restoringProposalChats.contains(chat)) {
      return;
    }
    final candidates = [
      for (final (index, turn) in chat.turns.indexed)
        if (turn.restored &&
            !turn.hasRestoredProposals &&
            turn.state == ChatTurnState.complete &&
            turn.historyProposals.any(
              (item) =>
                  item.kind == HistoryProposalKind.markdown &&
                  item.state == AiEditProposalState.pending,
            ))
          (index: index, turn: turn),
    ];
    if (candidates.isEmpty) return;
    restoringProposalChats.add(chat);
    final store = activeStore;
    try {
      for (final entry in candidates) {
        if (!mounted || !identical(activeStore, store) || !chat.available) {
          return;
        }
        final restored = await pendingProposals.restore(
          store: store,
          document: aiDocument,
          authorized: () =>
              mounted &&
              identical(activeStore, store) &&
              chat.available &&
              p.equals(chat.workspace, store.root.absolute.path),
          sessionId: chat.historyId,
          turnIndex: entry.index,
        );
        if (!mounted || !identical(activeStore, store) || !chat.available) {
          return;
        }
        if (restored.isNotEmpty) {
          chat.attachRestoredProposals(entry.turn, restored);
        }
      }
    } finally {
      restoringProposalChats.remove(chat);
    }
  }

  Future<void> loadHistory() async {
    final restored = <ChatSession>[];
    try {
      final records = await historyStore.load();
      if (!mounted) return;
      for (final record in records) {
        restored.add(
          ChatSession.fromHistoryJson(record, create: newChatSession),
        );
      }
      final placeholder = activeChat;
      conversations.clear();
      for (final chat in restored) {
        if (chat.available && !conversations.containsKey(chat.workspace)) {
          conversations[chat.workspace] = chat;
        } else {
          inactiveChats.add(chat);
        }
      }
      activeChat = chatForRoot(activeStore.root.absolute.path);
      placeholder.dispose();
      historyLoaded = true;
      historyHadRecords = records.isNotEmpty;
    } catch (_) {
      for (final chat in restored) {
        chat.dispose();
      }
      if (mounted) {
        rebuild(() => historyFailure = 'chatHistoryLoadFailed');
        showMessage(s.get('chatHistoryLoadFailed'));
      }
    }
  }

  void scheduleHistorySave({bool immediate = false}) {
    if (!historyLoaded) return;
    historyDirty = true;
    if (historyWrite != null) return;
    if (immediate) {
      historyTimer?.cancel();
      historyTimer = null;
    }
    historyTimer ??= Timer(
      immediate ? Duration.zero : const Duration(milliseconds: 400),
      () {
        historyTimer = null;
        unawaited(saveHistoryInBackground());
      },
    );
  }

  Future<void> saveHistoryInBackground() async {
    try {
      await flushHistory();
    } catch (_) {
      // flushHistory reports the failure and leaves the in-memory state dirty.
    }
  }

  Future<void> flushHistory() async {
    historyTimer?.cancel();
    historyTimer = null;
    await pendingProposalWrite.catchError((_) {});
    if (!historyLoaded || !historyDirty) {
      await (historyWrite ?? Future<void>.value());
      return;
    }
    await (historyWrite ??= Future.microtask(drainHistory));
  }

  Future<void> drainHistory() async {
    try {
      await pendingProposalWrite.catchError((_) {});
      while (historyDirty) {
        historyDirty = false;
        final sessions = {...conversations.values, ...inactiveChats};
        final records = [
          for (final chat in sessions)
            if (!chat.isEmpty) chat.toHistoryJson(),
        ];
        if (records.isEmpty && !historyHadRecords) continue;
        await historyStore.save(records);
        historyHadRecords = records.isNotEmpty;
      }
      if (mounted && historyFailure != null) {
        rebuild(() => historyFailure = null);
      }
    } catch (_) {
      historyDirty = true;
      if (mounted && historyFailure == null) {
        rebuild(() => historyFailure = 'chatHistorySaveFailed');
        showMessage(s.get('chatHistorySaveFailed'));
      }
      rethrow;
    } finally {
      historyWrite = null;
    }
  }

  Future<void> deleteHistoryChat(ChatSession chat) async {
    if (!historyLoaded ||
        chat.sending ||
        !await confirm(s.get('chatHistoryDeletePrompt')) ||
        !mounted) {
      return;
    }
    final wasActive = identical(chat, activeChat);
    final wasRoot = identical(conversations[chat.workspace], chat);
    final oldIndex = inactiveChats.indexOf(chat);
    rebuild(() {
      if (wasRoot) conversations.remove(chat.workspace);
      inactiveChats.remove(chat);
      if (wasActive) {
        activeChat = chatForRoot(chat.workspace);
        activeChat.updateIndex(paths);
      }
    });
    historyDirty = true;
    try {
      await flushHistory();
    } catch (_) {
      if (mounted) {
        rebuild(() {
          if (wasRoot) {
            final replacement = conversations[chat.workspace];
            if (replacement != null) inactiveChats.insert(0, replacement);
            conversations[chat.workspace] = chat;
          } else {
            inactiveChats.insert(oldIndex.clamp(0, inactiveChats.length), chat);
          }
          if (wasActive) activeChat = chat;
        });
      }
      return;
    }
    unawaited(deletePendingProposals(chat));
    chat.dispose();
  }

  Widget deleteChatButton(ChatSession chat, {VoidCallback? afterDelete}) =>
      IconButton(
        key: ValueKey('delete-chat-${chat.historyId}'),
        tooltip: s.get('chatHistoryDelete'),
        icon: const Icon(Icons.delete_outline, size: 18),
        onPressed: busy || chat.sending || !historyLoaded
            ? null
            : () => run(() async {
                await deleteHistoryChat(chat);
                if (mounted &&
                    !conversations.containsValue(chat) &&
                    !inactiveChats.contains(chat)) {
                  afterDelete?.call();
                }
              }),
      );

  void showChatDrafts() {
    final drafts = {
      ...conversations.values,
      ...inactiveChats,
    }.where((c) => c.available && !c.hasHistory && c.draft.text.isNotEmpty);
    showPanelDialog<void>(
      context: context,
      builder: (panel) => SimpleDialog(
        title: Text(s.get('chatDrafts')),
        children: [
          for (final chat in drafts)
            ListTile(
              title: Text(
                chat.draft.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(historyFolderName(chat)),
              trailing: deleteChatButton(
                chat,
                afterDelete: () => Navigator.pop(panel),
              ),
              onTap: () {
                Navigator.pop(panel);
                run(() => openHistoryChat(chat));
              },
            ),
        ],
      ),
    );
  }
}
