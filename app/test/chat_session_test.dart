import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

class ControlledChatResponder implements ChatResponder {
  final requests = <ChatRequest>[];
  final responses = <Completer<ChatReply>>[];
  final deltas = <void Function(String)>[];
  final cancellations = <ChatCancellation>[];
  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) {
    requests.add(request);
    cancellations.add(cancel);
    deltas.add(onDelta);
    final response = Completer<ChatReply>();
    responses.add(response);
    return response.future;
  }
}

void main() {
  test(
    'recall rejects pending and stale turns and isolates a corrected send',
    () async {
      final chat = ChatSession('workspace');
      addTearDown(chat.dispose);
      final service = ControlledChatResponder();
      final model = modelPreset(ModelProvider.deepseek);
      chat.draft.text = 'obsolete question';
      final first = chat.send(model, service);
      final obsolete = chat.turns.single;
      expect(chat.recall(obsolete), false);
      service.deltas.first('partial');
      chat.cancel();
      expect(obsolete.response, 'partial');
      expect(chat.recall(obsolete), true);
      expect(chat.draft.text, 'obsolete question');
      chat.draft.text = 'corrected';
      final second = chat.send(model, service);
      service.deltas.first('late');
      service.responses.first.complete(const ChatReply('stale'));
      service.responses.last.complete(const ChatReply('fresh'));
      await Future.wait([first, second]);
      await chat.retry(obsolete, service);
      expect(service.requests, hasLength(2));
      expect(service.requests.last.history, isEmpty);
      expect(service.requests.last.prompt, 'corrected');
      expect(chat.turns.single.response, 'fresh');
      expect(chat.recall(obsolete), false);
      expect(chat.recall(chat.turns.single), true);
    },
  );

  test('switching or removing a chat folder isolates references, history and retries', () async {
    final chat = ChatSession('workspace')..updateIndex(['a/x.md', 'ab/y.md']);
    addTearDown(chat.dispose);
    final responder = ControlledChatResponder();
    final model = modelPreset(ModelProvider.deepseek);
    chat.attach('ab/y.md');
    chat.chooseFolder('a');
    expect(chat.references, isEmpty);
    expect(chat.index, ['a/x.md']);
    chat.draft.text = 'first';
    var sent = chat.send(model, responder);
    expect(responder.requests.last.folderPaths, ['a/x.md']);
    responder.responses.last.complete(const ChatReply('folder A'));
    await sent;
    chat.draft.text = 'failed';
    sent = chat.send(model, responder);
    expect(responder.requests.last.history, hasLength(2));
    responder.responses.last.completeError(
      const AppError(AppErrorCode.modelRequestFailed),
    );
    await sent;
    final failed = chat.turns.last;
    chat.chooseFolder('ab');
    await expectLater(chat.retry(failed, responder), throwsA(isA<AppError>()));
    chat.draft.text = 'next';
    sent = chat.send(model, responder);
    expect(responder.requests.last.folderPaths, ['ab/y.md']);
    expect(responder.requests.last.history, isEmpty);
    responder.responses.last.complete(const ChatReply('folder B'));
    await sent;
    chat.chooseFolder(null);
    expect(chat.index, hasLength(2));
    expect(chat.allowsFolderRequest(failed.request), false);
  });
  test('narrowing a reference or revoking Git scope removes older context from history', () async {
    final chat = ChatSession('workspace');
    addTearDown(chat.dispose);
    final service = ControlledChatResponder();
    final model = modelPreset(ModelProvider.deepseek);
    chat.updateIndex(['a.md']);
    chat.attach('a.md');
    Future<ChatRequest> send() async {
      chat.draft.text = 'request';
      final pending = chat.send(model, service);
      final request = service.requests.last;
      service.responses.last.complete(const ChatReply('derived content'));
      await pending;
      return request;
    }

    await send();
    chat.attachSelection('a.md', const AiSelection(0, 4, 0, 'safe outside'));
    expect((await send()).history, isEmpty);
    expect((await send()).history, hasLength(2));
    chat.attachSelection('a.md', const AiSelection(0, 2, 0, 'safe outside'));
    expect((await send()).history, isEmpty);
    chat.attach('a.md');
    chat.setIncludeGit(true);
    final withGit = await send();
    expect(withGit.includeGit, true);
    chat.setIncludeGit(false);
    final withoutGit = await send();
    expect(withoutGit.includeGit, false);
    // Reattaching the whole file cannot revive a revoked earlier grant.
    expect(withoutGit.history, isEmpty);
    expect(withoutGit.selections, isEmpty);
  });
  test('fuzzy mentions match filename and full path; composing and email are excluded', () {
    MentionQuery? query(String text) => MentionQuery.from(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    expect(query('hi@example.invalid'), isNull);
    const middle = TextEditingValue(
      text: '查看 @doc/.rule/ 后文',
      selection: TextSelection.collapsed(offset: 8),
    );
    final partial = MentionQuery.from(middle)!;
    expect(partial.query, 'doc/');
    expect(partial.replace(middle, '').text, '查看  后文');
    expect(partial.replace(middle, '@doc/other/').text, '查看 @doc/other/ 后文');
    expect(
      partial.replace(middle, '@doc/topic.md').text,
      '查看 @doc/topic.md 后文',
    );
    expect(
      MentionQuery.from(
        const TextEditingValue(
          text: '查看 @doc/a.md 后文',
          selection: TextSelection.collapsed(offset: 8),
        ),
        references: ['doc/a.md'],
      ),
      isNull,
    );
    final docs = [for (var i = 0; i < 20; i++) 'doc/.rule/doc$i.md'];
    for (final term in ['@doc', '@DOC']) {
      final options = query(term)!
          .search(docs, directories: ['other/doc', 'doc/.rule', 'doc']);
      expect(options.length, 8);
      expect(options.first, (path: 'doc', folder: true));
      expect(options.any((option) => !option.folder), isTrue);
    }
    expect(
      query('＠doc/')!.search(
        [...docs, 'doc/readme.md', 'docs/a.md'],
        directories: ['doc', 'doc/.rule', 'doc/.rule/deeper', 'docs'],
      ),
      [
        (path: 'doc', folder: true),
        (path: 'doc/.rule', folder: true),
        (path: 'doc/readme.md', folder: false),
      ],
    );
    expect(
      query('@doc/.rule/')!.search(docs, directories: ['doc/.rule']).length,
      21,
    );
    expect(
      query('@doc/missing')!.search(['docs/missing.md', 'doc/sub/missing.md']),
      isEmpty,
    );
    expect(
      query('@doc/.r')!
          .search(docs, directories: ['doc/.rule', 'doc'])
          .single
          .path,
      'doc/.rule',
    );
    final quoted = ChatSession.referenceToken('my docs/');
    expect(
      MentionQuery.from(
        TextEditingValue(
          text: quoted,
          selection: TextSelection.collapsed(offset: quoted.length - 1),
        ),
      )!.query,
      'my docs/',
    );
    expect(
      MentionQuery.pendingPath('keep @doc/ after', ['doc'], [])!.query,
      'doc/',
    );
    expect(
      MentionQuery.pendingPath('read @doc/a.md after', ['doc'], ['doc/a.md']),
      isNull,
    );
    expect(
      query('@doc/.rule')!.search(docs, directories: ['doc/.rule']).first,
      (path: 'doc/.rule', folder: true),
    );
    expect(
      query('read @ab')!
          .search(['a/b.md', 'ab.md', 'abc.md', 'x.md'])
          .map((item) => item.path),
      ['ab.md', 'abc.md', 'a/b.md'],
    );
    expect(
      query('＠中文')!.search(['notes/中间文.md', '中文.md']).map((item) => item.path),
      ['中文.md', 'notes/中间文.md'],
    );
    expect(
      query('@notes/b')!
          .search(['b.md', 'notes/b.md'])
          .map((item) => item.path),
      ['notes/b.md'],
    );
    expect(
      MentionQuery.from(
        const TextEditingValue(
          text: '@zhong',
          selection: TextSelection.collapsed(offset: 6),
          composing: TextRange(start: 1, end: 6),
        ),
      ),
      isNull,
    );
    expect(ChatSession.referenceToken('notes/a b.md'), '@"notes/a b.md"');
  });

  test('explicit references deduplicate, rename and remain visibly invalid after deletion', () async {
    final chat = ChatSession('workspace-a');
    addTearDown(chat.dispose);
    chat.updateIndex(['a.md', 'other/a.md']);
    chat.attach('a.md');
    chat.attach('a.md');
    chat.attach('other/a.md');
    expect(chat.references, ['a.md', 'other/a.md']);
    chat.rename('a.md', 'renamed.md');
    expect(chat.references, ['renamed.md', 'other/a.md']);
    chat.updateIndex(['renamed.md']);
    expect(chat.invalidReferences, ['other/a.md']);
    chat.draft.text = 'keep this draft';
    await expectLater(
      chat.send(modelPreset(ModelProvider.deepseek), ControlledChatResponder()),
      throwsA(isA<AppError>()),
    );
    expect(chat.draft.text, 'keep this draft');
    expect(chat.turns, isEmpty);
    chat.detach('other/a.md');
    expect(chat.invalidReferences, isEmpty);
    final other = ChatSession('workspace-b');
    addTearDown(other.dispose);
    other.updateIndex(['renamed.md']);
    expect(other.references, isEmpty);
    expect(other.draft.text, isEmpty);
  });

  test('request snapshots and history never sweep workspace or cross model/reference scope', () async {
    final chat = ChatSession('workspace-a');
    addTearDown(chat.dispose);
    final service = ControlledChatResponder(),
        model = modelPreset(ModelProvider.deepseek);
    chat.updateIndex(['a.md', 'secret.md']);
    chat.attach('a.md');
    chat.draft.text = 'first';
    var pending = chat.send(model, service);
    expect(service.requests.single.paths, ['a.md']);
    chat.draft.text = 'next';
    service.deltas.single('partial');
    expect(chat.turns.single.response, 'partial');
    service.responses.single.complete(const ChatReply('complete'));
    await pending;
    expect(chat.draft.text, 'next');
    expect(chat.turns.single.state, ChatTurnState.complete);
    pending = chat.send(model, service);
    expect(service.requests.last.history.map((m) => m.text), [
      'first',
      'complete',
    ]);
    service.responses.last.complete(const ChatReply('second'));
    await pending;
    chat.detach('a.md');
    chat.draft.text = 'third';
    pending = chat.send(model, service);
    expect(service.requests.last.history, isEmpty);
    expect(service.requests.last.paths, isEmpty);
    service.responses.last.complete(const ChatReply('third'));
    await pending;
    chat.draft.text = 'different model';
    pending = chat.send(modelPreset(ModelProvider.kimi), service);
    expect(service.requests.last.history, isEmpty);
    service.responses.last.complete(const ChatReply('fourth'));
    await pending;
  });

  test(
    'cancel ignores late text, retry preserves original request and new draft',
    () async {
      final chat = ChatSession('workspace-a');
      addTearDown(chat.dispose);
      final service = ControlledChatResponder();
      chat.draft.text = 'request';
      final first = chat.send(modelPreset(ModelProvider.deepseek), service);
      await chat.send(modelPreset(ModelProvider.deepseek), service);
      expect(service.requests.length, 1);
      chat.cancel();
      await first;
      expect(service.cancellations.first.cancelled, true);
      chat.draft.text = 'new draft';
      final retry = chat.retry(chat.turns.first, service);
      expect(identical(service.requests.first, service.requests.last), true);
      service.deltas.first('late leak');
      service.responses.first.complete(const ChatReply('late'));
      service.responses.last.completeError(
        const ModelStreamFormatError(status: 200, media: 'html', shape: 'html'),
      );
      await retry;
      expect(chat.turns.first.response, isEmpty);
      expect(chat.turns.last.state, ChatTurnState.failed);
      expect(chat.turns.last.error, AppErrorCode.modelStreamingRequired);
      expect(chat.turns.last.streamFormat?.shape, 'html');
      expect(chat.draft.text, 'new draft');
      final finalTry = chat.retry(chat.turns.last, service);
      service.responses.last.complete(const ChatReply('recovered'));
      await finalTry;
      expect(chat.turns.last.response, 'recovered');
      expect(chat.turns.last.streamFormat, isNull);
      expect(chat.draft.text, 'new draft');
    },
  );

  test(
    'default production responder fails explicitly and never invents a reply',
    () async {
      final chat = ChatSession('workspace-a');
      addTearDown(chat.dispose);
      chat.draft.text = 'hello';
      await chat.send(
        modelPreset(ModelProvider.deepseek),
        const UnconfiguredChatResponder(),
      );
      expect(chat.turns.single.state, ChatTurnState.failed);
      expect(chat.turns.single.error, AppErrorCode.modelTransportUnavailable);
      expect(chat.turns.single.response, isEmpty);
    },
  );
}
