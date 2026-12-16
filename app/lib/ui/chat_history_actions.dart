part of '../main.dart';

extension _ChatHistoryActions on _HomeState {
  ChatSession watchHistoryChat(ChatSession chat) {
    var sending = chat.sending;
    String? admittedId;
    chat.addListener(() {
      final latest = chat.turns.lastOrNull?.messageId;
      final transition = sending != chat.sending || admittedId != latest;
      sending = chat.sending;
      admittedId = latest;
      scheduleHistorySave(immediate: transition);
    });
    return chat;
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
    if (!historyLoaded || !historyDirty) {
      await (historyWrite ?? Future<void>.value());
      return;
    }
    await (historyWrite ??= Future.microtask(drainHistory));
  }

  Future<void> drainHistory() async {
    try {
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
