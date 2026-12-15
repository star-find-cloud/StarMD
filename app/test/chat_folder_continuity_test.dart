import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/clarification_choices.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import 'support/isolated_workspace.dart';

class _WikiScope extends WikiWorkspace {
  _WikiScope(super.documents, super.privateRoot);

  @override
  Future<String> authorization() async => 'synthetic-merge';
}

class _FolderTransport extends ModelHttpTransport {
  final replies = Queue<ModelTurn>();
  final packets = <List<Map<String, Object?>>>[];
  List<ModelTool> offered = const [];

  @override
  Future<ModelTurn> sendTurn({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    String? effort,
    ChatGptEvidence? evidence,
    int? outputTokens,
  }) async {
    cancellation.check();
    packets.add(List.of(messages));
    offered = tools;
    return replies.removeFirst();
  }
}

ModelTurn _readMarkdown(String path) => _toolTurn([
  ModelToolCall(
    'read',
    'read_markdown',
    jsonEncode({'path': path, 'offset': 0}),
  ),
]);

ModelTurn _toolTurn(List<ModelToolCall> calls) => ModelTurn(
  '',
  calls: calls,
  continuation: [
    {
      'role': 'assistant',
      'content': null,
      'tool_calls': [for (final call in calls) call.chatItem],
    },
  ],
);

Map<String, dynamic> _readResult(List<Map<String, Object?>> packet) =>
    jsonDecode(
      packet.singleWhere((message) => message['role'] == 'tool')['content']
          as String,
    ) as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const folder = 'doc/设计文档';
  const draftPath = '$folder/要点.md';
  const sharedPath = 'doc/.rule/common.md';
  const original = '# 关卡要点\r\n\r\n保留起点和出口。  \r\n';
  const shared = '# 共同规范\n按固定顺序列出约束。\n';
  const draftPrompt = '阅读目录里的要点，整理一份草案供我审阅';
  const draftAnswer = '## 关卡草案\n\n从唯一的起点出发，抵达出口。';
  const rewritePrompt = '重新写入';
  const index = [draftPath, sharedPath];
  const parentTool = 'request_parent_access';
  const parentReason = '需要读取共同规范以检查设计文档。';
  const parentCall = ModelToolCall(
    'ask',
    parentTool,
    '{"reason":"$parentReason"}',
  );

  late IsolatedWorkspace fixture;
  late Map<String, LiveDocumentController> controllers;
  late ModelRegistry models;
  late _FolderTransport transport;
  late AiRequestService service;
  final checkedPaths = <String>[];

  void closeEditors() {
    for (final controller in controllers.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    controllers.clear();
  }

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    await fixture.store.createDirectory('doc');
    await fixture.store.createDirectory(folder);
    await fixture.store.createDirectory('doc/.rule');
    await fixture.store.import(draftPath, utf8.encode(original));
    await fixture.store.import(sharedPath, utf8.encode(shared));
    controllers = {};
    checkedPaths.clear();
    addTearDown(closeEditors);
    models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/settings.json')),
    );
    addTearDown(models.dispose);
    await models.load();
    await models.addPreset(ModelProvider.deepseek);
    await models.authorize(models.selected!, 'synthetic-only', remember: false);
    transport = _FolderTransport();
    service = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (path) async {
        return controllers[path] ??= await LiveDocumentController.create(
          SourceTextController(await fixture.store.open(path)),
        );
      },
      existingDocument: (path) async {
        checkedPaths.add(path);
        return controllers[path];
      },
      confirm: (_, _) async => true,
      transport: transport,
    );
  });

  ChatSession openFolderChat() {
    final chat = ChatSession(fixture.store.root.absolute.path)
      ..updateIndex(index)
      ..chooseFolder(folder);
    addTearDown(chat.dispose);
    return chat;
  }

  ChatSession restoreChat(
    ChatSession live, {
    List<String> indexedPaths = index,
    int? legacyReplayDisabledAt,
  }) {
    final json =
        jsonDecode(jsonEncode(live.toHistoryJson())) as Map<String, dynamic>;
    if (legacyReplayDisabledAt != null) {
      json['turns'][legacyReplayDisabledAt]['replay'] = false;
    }
    closeEditors();
    final chat = ChatSession.fromHistoryJson(json)..updateIndex(indexedPaths);
    addTearDown(chat.dispose);
    return chat;
  }

  Future<ChatTurn> send(
    ChatSession chat,
    String prompt,
    List<ModelTurn> replies, {
    ChatTurn? choice,
  }) async {
    final sent = transport.packets.length;
    transport.replies.addAll(replies);
    if (choice == null) chat.draft.text = prompt;
    await chat.send(
      models.selected!,
      service,
      answer: choice == null ? null : (turn: choice, text: prompt),
    );
    final turn = chat.turns.last;
    expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
    expect(transport.packets.length, sent + replies.length);
    return turn;
  }

  for (final restored in [false, true]) {
    for (final changed in [false, true]) {
      test(
        'folder draft replay after ${restored ? 'restoration' : 'an in-memory turn'} '
        'with ${changed ? 'changed' : 'unchanged'} source',
        () async {
          final live = openFolderChat();
          final first = await send(live, draftPrompt, [
            _readMarkdown(draftPath),
            const ModelTurn(draftAnswer),
          ]);
          expect(first.request.paths, isEmpty);
          expect(first.response, draftAnswer);
          expect(_readResult(transport.packets.last)['content'], original);
          final file = await fixture.store.resolve(draftPath);
          expect(await file.readAsBytes(), utf8.encode(original));

          final chat = restored ? restoreChat(live) : live;
          const replacement = '# 关卡要点\r\n\r\n改用两个出口。  \r\n';
          if (changed) await file.writeAsString(replacement);
          await send(chat, rewritePrompt, [const ModelTurn('已收到写入请求。')]);

          final wire = jsonEncode(transport.packets.last);
          expect(wire, contains(rewritePrompt));
          expect(wire, contains(draftPrompt));
          expect(wire.contains('从唯一的起点出发'), !changed);
          expect(
            transport.packets.last.any(
              (message) =>
                  message['role'] == 'assistant' &&
                  message['content'] == draftAnswer,
            ),
            !changed,
          );
          expect(wire, isNot(contains('Earlier answer withheld')));
          expect(wire, isNot(contains('保留起点和出口。')));
          expect(wire, isNot(contains('改用两个出口。')));
          if (restored) expect(controllers, isEmpty);
          expect(
            await file.readAsBytes(),
            utf8.encode(changed ? replacement : original),
          );
        },
      );
    }
  }

  test(
    'checks shared sources once and omits answers when the source disappears',
    () async {
      final chat = openFolderChat();
      chat.expandToParent();
      for (var i = 0; i < 2; i++) {
        await send(chat, draftPrompt, [
          _readMarkdown(draftPath),
          const ModelTurn(draftAnswer),
        ]);
      }
      checkedPaths.clear();
      await send(chat, rewritePrompt, [const ModelTurn('需要确认')]);
      expect(checkedPaths, [draftPath]);
      expect(chat.turns.last.reply!.versions, isEmpty);
      final restored = restoreChat(chat);
      await (await fixture.store.resolve(draftPath)).delete();
      await send(restored, rewritePrompt, [const ModelTurn('请重新选择目标')]);
      final wire = jsonEncode(transport.packets.last);
      expect(wire, isNot(contains('从唯一的起点出发')));
      expect(wire, contains('需要确认'));
      expect(wire, isNot(contains('Earlier answer withheld')));
    },
  );

  test('a saved echo of the old marker stays local on continuation', () async {
    const marker =
        '[Earlier answer withheld. No version comparison. Re-read only if needed for this question.]';
    final chat = openFolderChat();
    await send(chat, draftPrompt, [
      _readMarkdown(draftPath),
      const ModelTurn(draftAnswer),
    ]);
    await send(chat, '按刚才的草案继续', [const ModelTurn(marker)]);
    final restored = restoreChat(chat);
    expect(restored.turns.last.response, marker);
    await send(restored, rewritePrompt, [const ModelTurn('已收到')]);
    final wire = jsonEncode(transport.packets.last);
    expect(wire, contains('从唯一的起点出发'));
    expect(wire, isNot(contains(marker)));
  });

  for (final replayDisabled in [false, true]) {
    test(
      'restored folder question without reads ${replayDisabled ? 'respects old replay=false' : 'replays its answer'}',
      () async {
        final live = openFolderChat();
        const question = '介绍两种整理设计文档的方法';
        const answer = '可以按读者分组，也可以按主题分组。';
        final first = await send(live, question, [const ModelTurn(answer)]);
        expect(first.reply?.versions, isEmpty);
        final chat = restoreChat(
          live,
          legacyReplayDisabledAt: replayDisabled ? 0 : null,
        );
        await send(chat, '详细介绍第二种方法', [const ModelTurn('按主题建立索引。')]);
        final wire = jsonEncode(transport.packets.last);
        if (replayDisabled) {
          expect(wire, isNot(contains(answer)));
        } else {
          expect(wire, contains(answer));
        }
      },
    );
  }

  Future<ChatTurn> requestParent(ChatSession chat) async {
    final turn = await send(chat, '按共同规范检查设计文档', [
      _toolTurn([parentCall]),
    ]);
    expect(turn.reply?.parentAccessReason, parentReason);
    expect(chat.canAnswerParentAccess(turn, models.selected!, service), isTrue);
    return turn;
  }

  for (final scope in ['', null]) {
    test(
      'no parent request for ${scope == null ? 'attachments' : 'the root'}',
      () async {
        final chat = openFolderChat()
          ..chooseFolder(scope)
          ..attach(draftPath);
        final turn = await send(chat, '检查文档', [
          _toolTurn([parentCall]),
          const ModelTurn('仅检查当前文档。'),
        ]);
        expect(
          transport.offered.map((tool) => tool.name),
          isNot(contains(parentTool)),
        );
        expect(
          transport.packets.first.first['content'],
          isNot(contains(parentTool)),
        );
        expect(
          _readResult(transport.packets.last)['status'],
          'tool_not_authorized',
        );
        expect(turn.reply?.parentAccessReason, isNull);
      },
    );
  }

  test(
    'a folder does not enable parent access in notes or Wiki merge',
    () async {
      final chat = openFolderChat();
      await send(chat, '用英文简单回答', [const ModelTurn('Understood.')]);
      expect(transport.offered, isEmpty);
      final wiki = _WikiScope(fixture.store, fixture.container);
      service = AiRequestService(
        models: models,
        currentStore: () => fixture.store,
        document: service.document,
        transport: transport,
        wikiWorkspace: (_) => wiki,
      );
      chat.authorizeWiki(await wiki.authorization());
      await send(chat, '检查 Wiki 合并冲突', [const ModelTurn('已收到。')]);
      final offered = transport.offered.map((tool) => tool.name);
      expect(offered, contains('wiki_merge_prepare'));
      expect(offered, isNot(contains(parentTool)));
    },
  );

  test(
    'parent access requires a reason and cannot name its own target',
    () async {
      final chat = openFolderChat();
      for (final arguments in [
        {'reason': parentReason, 'path': '.'},
        {'reason': ' \t '},
        {'reason': 1},
        <String, Object>{},
      ]) {
        final turn = await send(chat, '按共同规范检查设计文档', [
          _toolTurn([ModelToolCall('ask', parentTool, jsonEncode(arguments))]),
          const ModelTurn('无法发起申请。'),
        ]);
        expect(
          _readResult(transport.packets.last)['status'],
          'invalid_arguments',
        );
        expect(turn.reply?.parentAccessReason, isNull);
        expect(
          chat.canAnswerParentAccess(turn, models.selected!, service),
          isFalse,
        );
        expect(chat.folder, folder);
      }
    },
  );

  test('the native request ends its batch and a grant affects only the next message', () async {
    final chat = openFolderChat();
    final model = models.selected!;
    final turn = await send(chat, '按共同规范检查设计文档', [
      _readMarkdown(sharedPath),
      _toolTurn([parentCall, ..._readMarkdown(draftPath).calls]),
    ]);
    final tool = transport.offered.singleWhere(
      (tool) => tool.name == parentTool,
    );
    expect(tool.properties, {
      'reason': {'type': 'string'},
    });
    expect(tool.optional, isEmpty);
    expect(transport.packets.first.first['content'], contains(parentTool));
    expect(
      _readResult(transport.packets.last)['status'],
      'path_not_authorized',
    );
    expect(
      controllers,
      isEmpty,
      reason: 'the read after the request must not run',
    );
    expect(turn.reply?.parentAccessReason, parentReason);
    expect(turn.parentAccessDecision, isNull);
    expect(chat.folder, folder);
    expect(chat.canAnswerParentAccess(turn, model, service), isTrue);
    chat.draft.text = '现在继续检查';
    chat.answerParentAccess(turn, model, service, grant: true);
    expect(turn.parentAccessDecision, ParentAccessDecision.granted);
    expect(chat.canAnswerParentAccess(turn, model, service), isFalse);
    chat.answerParentAccess(turn, model, service, grant: true);
    expect(chat.folder, 'doc');
    expect(chat.draft.text, '现在继续检查');
    expect(transport.packets, hasLength(2));
    expect(controllers, isEmpty);
    final next = await send(chat, chat.draft.text, [
      _readMarkdown(sharedPath),
      const ModelTurn('已核对共同规范。'),
    ]);
    expect(next.request.folderPaths, unorderedEquals(index));
    expect(_readResult(transport.packets.last)['content'], shared);
    expect(turn.request.folder, folder);
    expect(turn.request.folderPaths, [draftPath]);
  });

  test('denial cannot be reversed by a stale click or a text reply', () async {
    final chat = openFolderChat();
    final model = models.selected!;
    final turn = await requestParent(chat);
    chat.answerParentAccess(turn, model, service, grant: false);
    expect(chat.canAnswerParentAccess(turn, model, service), isFalse);
    chat.answerParentAccess(turn, model, service, grant: true);
    expect(turn.parentAccessDecision, ParentAccessDecision.denied);
    expect(transport.packets, hasLength(1));
    final next = await send(chat, '同意授权上一级目录', [
      _readMarkdown(sharedPath),
      const ModelTurn('还不能读取共同规范。'),
    ]);
    expect(next.request.folderPaths, [draftPath]);
    expect(
      _readResult(transport.packets.last)['status'],
      'path_not_authorized',
    );
    expect(chat.folder, folder);
  });

  void expectExpired(ChatSession chat, ChatTurn turn) {
    expect(
      chat.canAnswerParentAccess(turn, models.selected!, service),
      isFalse,
    );
    chat.answerParentAccess(turn, models.selected!, service, grant: true);
    expect(chat.folder, folder);
    expect(turn.parentAccessDecision, isNull);
  }

  test('typing consent does not answer a pending native request', () async {
    final chat = openFolderChat();
    final turn = await requestParent(chat);
    final next = await send(chat, '同意授权', [const ModelTurn('仍在原目录。')]);
    expect(next.request.folderPaths, [draftPath]);
    expectExpired(chat, turn);
  });

  test('a restored question cannot grant access', () async {
    final live = openFolderChat();
    await requestParent(live);
    final chat = restoreChat(live);
    expectExpired(chat, chat.turns.single);
  });

  test(
    'changing scope invalidates the request even after switching back',
    () async {
      final chat = openFolderChat();
      final turn = await requestParent(chat);
      chat
        ..chooseFolder('doc/.rule')
        ..chooseFolder(folder);
      expectExpired(chat, turn);
    },
  );

  test(
    'renewing credentials on the same model invalidates a request',
    () async {
      final chat = openFolderChat();
      final turn = await requestParent(chat);
      await models.authorize(
        models.selected!,
        'another-synthetic-key',
        remember: false,
      );
      expectExpired(chat, turn);
    },
  );

  test('a pending choice cannot use the newly granted parent folder', () async {
    final chat = openFolderChat();
    final turn = await send(chat, '如何检查规则？', [
      const ModelTurn('请选择检查范围：\n1. 读取共同规范\n2. 只检查设计文档'),
    ]);
    expect(chat.canAnswerChoice(turn, models.selected!, service), isTrue);
    chat.draft.text = '待发送内容';
    chat.expandToParent();
    expect(chat.canAnswerChoice(turn, models.selected!, service), isFalse);
    await expectLater(
      chat.send(
        models.selected!,
        service,
        answer: (turn: turn, text: '读取共同规范'),
      ),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.aiContextChanged,
        ),
      ),
    );
    expect(chat.draft.text, '待发送内容');
    expect(transport.packets, hasLength(1));
    expect(chat.folder, 'doc');
  });

  test(
    'choosing clarification text preserves the folder until explicit expansion',
    () async {
      final chat = openFolderChat();
      final id = chat.historyId;
      await send(chat, draftPrompt, [
        _readMarkdown(draftPath),
        const ModelTurn(draftAnswer),
      ]);
      final clarification = await send(chat, '按共同规范检查草案', [
        const ModelTurn('请选择检查范围：\n1. 扩大授权到 doc/\n2. 只检查设计文档'),
      ]);
      expect(clarificationChoices(clarification.response), isNull);
      expect(
        chat.canAnswerParentAccess(clarification, models.selected!, service),
        isFalse,
      );
      // Even a submitted answer from a legacy menu cannot grant access.
      final denied = await send(chat, '扩大授权到 doc/', [
        _readMarkdown(sharedPath),
        const ModelTurn('共同规范暂不可读。'),
      ], choice: clarification);
      expect(denied.request.prompt, '扩大授权到 doc/');
      expect(chat.folder, folder);
      expect(denied.request.folderPaths, [draftPath]);
      final deniedRead = _readResult(transport.packets.last);
      expect(deniedRead['status'], 'path_not_authorized');
      expect(deniedRead, isNot(contains('content')));

      chat.expandToParent();
      expect(chat.folder, 'doc');
      expect(chat.historyId, id);
      expect(chat.turns, hasLength(3));
      final allowed = await send(chat, '现在读取共同规范并检查草案', [
        _readMarkdown(sharedPath),
        const ModelTurn('共同规范已用于检查。'),
      ]);
      expect(allowed.request.folderPaths, unorderedEquals(index));
      expect(_readResult(transport.packets.last)['content'], shared);
      expect(
        transport.packets.last.any(
          (message) =>
              message['role'] == 'assistant' &&
              message['content'] == draftAnswer,
        ),
        isTrue,
      );
      expect(chat.turns.map((turn) => turn.response), contains(draftAnswer));
    },
  );

  test('restoring expanded scope still honors the original subtree and replay flags', () async {
    final live = openFolderChat();
    const revokedAnswer = '已经撤销的目录问答。';
    const legacyAnswer = '旧记录明确禁止回放的问答。';
    await send(live, '介绍第一种编排方式', [const ModelTurn(revokedAnswer)]);
    live
      ..chooseFolder('doc/.rule')
      ..chooseFolder(folder);
    await send(live, '介绍第二种编排方式', [const ModelTurn(legacyAnswer)]);
    await send(live, draftPrompt, [
      _readMarkdown(draftPath),
      const ModelTurn(draftAnswer),
    ]);
    live.expandToParent();
    expect(live.folder, 'doc');

    const newSibling = 'doc/新增说明.md';
    await fixture.store.import(newSibling, utf8.encode('新增的上级目录文件。'));
    final restored = restoreChat(
      live,
      indexedPaths: [...index, newSibling],
      legacyReplayDisabledAt: 1,
    );
    expect(restored.historyId, live.historyId);
    expect(restored.folder, 'doc');
    final followup = await send(restored, rewritePrompt, [
      const ModelTurn('已收到写入请求。'),
    ]);
    expect(
      followup.request.folderPaths,
      unorderedEquals([...index, newSibling]),
    );
    final wire = jsonEncode(transport.packets.last);
    expect(
      transport.packets.last.any(
        (message) =>
            message['role'] == 'assistant' && message['content'] == draftAnswer,
      ),
      isTrue,
    );
    expect(wire, isNot(contains(revokedAnswer)));
    expect(wire, isNot(contains(legacyAnswer)));
    expect(wire, isNot(contains('保留起点和出口。')));
    expect(controllers, isEmpty);
  });
}
