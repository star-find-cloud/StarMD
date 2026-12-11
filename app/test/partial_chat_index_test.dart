import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

import 'chat_session_test.dart' show ControlledChatResponder;

void main() {
  for (final folderScope in [true, false]) {
    test(
      'unreadable paths suspend authorization, folder=$folderScope',
      () async {
        const path = 'notes/a.md';
        const selection = AiSelection(0, 3, 0, 'sample');
        final chat = ChatSession('workspace')..updateIndex([path]);
        addTearDown(chat.dispose);
        if (folderScope) chat.chooseFolder('notes');
        chat.attachSelection(path, selection);
        final model = modelPreset(ModelProvider.deepseek);
        final responder = ControlledChatResponder();
        chat.draft.text = 'read selection';
        final pending = chat.send(model, responder);
        final turn = chat.turns.single;
        chat.useWorkspaceIndex(
          [],
          partial: true,
          unreadableDirectories: ['notes'],
        );
        await pending;
        expect(turn.state, ChatTurnState.cancelled);
        expect(chat.references, [path]);
        expect(chat.selectionFor(path), same(selection));
        expect(chat.canRetry(turn, responder), isFalse);
        chat.draft.text = 'another request';
        await expectLater(
          chat.send(model, responder),
          throwsA(isA<AppError>()),
        );
        expect(responder.requests, hasLength(1));
        chat.useWorkspaceIndex([path]);
        expect(chat.canRetry(turn, responder), isTrue);
        final retry = chat.retry(turn, responder);
        responder.responses.last.complete(
          const ChatReply('selection response'),
        );
        await retry;
        final complete = chat.turns.last;
        chat.useWorkspaceIndex(
          [],
          partial: true,
          unreadableDirectories: ['unrelated'],
        );
        chat.useWorkspaceIndex([path]);
        expect(chat.allowsReview(complete, responder), isFalse);
        expect(chat.prepareRequest(model).history, isEmpty);
      },
    );
  }

  test('detaching during an incomplete scan revokes permanently', () async {
    final chat = ChatSession('workspace')
      ..updateIndex(['a.md'])
      ..attach('a.md');
    addTearDown(chat.dispose);
    final model = modelPreset(ModelProvider.deepseek);
    final responder = ControlledChatResponder();
    chat.draft.text = 'read document';
    final request = chat.send(model, responder);
    responder.responses.single.complete(const ChatReply('document history'));
    await request;
    chat.useWorkspaceIndex([], partial: true);
    chat.detach('a.md');
    chat.useWorkspaceIndex(['a.md']);
    chat.attach('a.md');
    expect(chat.allowsReview(chat.turns.single, responder), isFalse);
    chat.draft.text = 'next';
    expect(chat.prepareRequest(model).history, isEmpty);
  });
}
