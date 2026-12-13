import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/models/model_config.dart';

import 'chat_session_test.dart' show ControlledChatResponder;

void main() {
  final model = modelPreset(ModelProvider.deepseek);
  const old = 'doc/old/file.md';
  const keep = 'doc/index.md';
  late ChatSession chat;
  late ControlledChatResponder responder;

  setUp(() {
    chat = ChatSession('workspace')
      ..updateIndex([old, keep])
      ..chooseFolder('doc')
      ..attach(old)
      ..attach(keep)
      ..draft.text = 'first question';
    responder = ControlledChatResponder();
  });
  tearDown(() => chat.dispose());

  test('a known move preserves unrelated Git reviews but never retargets old proposals', () async {
    chat.setIncludeGit(true);
    final sent = chat.send(model, responder);
    final stay = AiGitProposal.stage(keep);
    responder.responses.single.complete(
      AiChatReply(
        'first answer',
        [],
        null,
        gitProposals: [
          stay,
          AiGitProposal.stage(old),
          AiGitProposal.commit('commit', [old, keep]),
        ],
      ),
    );
    await sent;
    final turn = chat.turns.single;
    chat.renameDirectory('doc/old', 'doc/new');
    expect(chat.allowsReview(turn, responder), isTrue);
    expect(turn.reviewableGitProposals, [stay]);
    chat.renameDirectory('doc/new', 'doc/old');
    expect(turn.reviewableGitProposals, [stay]);
    chat.setIncludeGit(false);
    chat.setIncludeGit(true);
    expect(chat.allowsReview(turn, responder), isFalse);
  });

  test(
    'moved selection stays narrow and cannot be reauthorized by moving back',
    () async {
      const selection = AiSelection(0, 4, 1, 'part of a document');
      chat.attachSelection(old, selection);
      final sent = chat.send(model, responder);
      responder.responses.single.complete(const ChatReply('answer'));
      await sent;
      chat.renameDirectory('doc/old', 'doc/new');
      chat.draft.text = 'follow-up';
      final next = chat.prepareRequest(model);
      expect(next.history, hasLength(2));
      expect(next.selections, {'doc/new/file.md': selection});
      expect(next.folderPaths, isNot(contains(old)));
      chat.detach('doc/new/file.md');
      chat.renameDirectory('doc/new', 'doc/old');
      chat.attachSelection(old, selection);
      expect(chat.prepareRequest(model).history, isEmpty);
    },
  );

  test('the active request can move its own subtree twice, external moves still cancel it', () async {
    final sent = chat.send(model, responder);
    final owner = responder.requests.single;
    chat.renameDirectory('doc/old', 'doc/new', owner: owner);
    chat.renameDirectory('doc/new', 'doc/archive', owner: owner);
    expect(chat.sending, isTrue);
    expect(chat.references, ['doc/archive/file.md', keep]);
    expect(owner.paths, [old, keep]);
    chat.renameDirectory('doc/archive', 'doc/final');
    expect(responder.cancellations.single.cancelled, isTrue);
    responder.responses.single.complete(const ChatReply('late'));
    await sent;
    expect(chat.turns.single.state, ChatTurnState.cancelled);
    expect(chat.canRetry(chat.turns.single, responder), isFalse);
  });

  test(
    'moving out of scope and back cannot restore a revoked conversation',
    () async {
      final sent = chat.send(model, responder);
      responder.responses.single.complete(const ChatReply('answer'));
      await sent;
      chat.renameDirectory('doc/old', 'outside');
      chat.renameDirectory('outside', 'doc/old');
      chat.draft.text = 'follow-up';
      expect(chat.prepareRequest(model).history, isEmpty);
    },
  );
}
