import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

const _path = '指南.md';
const _question = '只修改安装章节的最后一段，把旧地址改成新地址';
const _first = '桌面请访问旧地址。🧭';
const _second = '服务端请访问旧地址。';
const _raw =
    '# 桌面\r\n\r\n## 安装\r\n\r\n$_first\r\n\r\n'
    '# 服务端\r\n\r\n## 安装\r\n\r\n$_second\r\n';
const _inserted = '# 移动端\r\n\r\n## 安装\r\n\r\n移动端请访问旧地址。\r\n\r\n';

final _model = ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Heading choice fixture',
  model: 'fixture',
  endpoint: 'https://heading.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
);

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  String? historyIdentityFor(ModelConfig config) => null;
  @override
  ModelConfig resolve(ModelConfig model) => model;
  @override
  bool isAuthorized(ModelConfig model) => true;
  @override
  int authorizationEpoch(String id) => 1;
  @override
  String keyFor(ModelConfig model) => 'synthetic';
  @override
  Future<String> requestKey(ModelConfig model) async => 'synthetic';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _Replay extends ModelHttpTransport {
  final turns = <ModelTurn>[];
  final toolOutputs = <Map<String, dynamic>?>[];
  int get requests => toolOutputs.length;

  @override
  Future<ModelTurn> sendTurn({
    String? effort,
    ChatGptEvidence? evidence,
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    int? outputTokens,
  }) async {
    cancellation.check();
    final output = messages.where((m) => m['role'] == 'tool').lastOrNull;
    toolOutputs.add(
      output == null
          ? null
          : jsonDecode(output['content'] as String) as Map<String, dynamic>,
    );
    expect(turns, isNotEmpty, reason: 'Unexpected model request');
    final turn = turns.removeAt(0);
    for (final call in turn.calls) {
      expect(tools.map((tool) => tool.name), contains(call.name));
    }
    return turn;
  }
}

ModelTurn _tool(String name, Map<String, Object> arguments) {
  final call = ModelToolCall('fixture-$name', name, jsonEncode(arguments));
  return ModelTurn(
    '',
    calls: [call],
    continuation: [
      {
        'role': 'assistant',
        'tool_calls': [call.chatItem],
      },
    ],
  );
}

ModelTurn _edit(String original) => _tool('propose_markdown_edit', {
  'path': _path,
  'edits': [
    {'old_text': original, 'new_text': original.replaceFirst('旧地址', '新地址')},
  ],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late IsolatedWorkspace fixture;
  late LiveDocumentController editor;
  late ChatSession chat;
  late AiRequestService service;
  late _Replay replay;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    await fixture.store.import(_path, utf8.encode(_raw));
    final source = SourceTextController(await fixture.store.open(_path));
    addTearDown(source.session.dispose);
    addTearDown(source.dispose);
    editor = await LiveDocumentController.create(source);
    addTearDown(editor.dispose);
    chat = ChatSession(fixture.store.root.absolute.path)
      ..updateIndex([_path])
      ..attach(_path);
    addTearDown(chat.dispose);
    final models = _Registry();
    addTearDown(models.dispose);
    replay = _Replay();
    service = AiRequestService(
      currentStore: () => fixture.store,
      models: models,
      document: (path) async {
        expect(path, _path);
        return editor;
      },
      transport: replay,
      budget: const ContextBudget(16384),
    );
  });

  Future<ChatTurn> send(String prompt) async {
    chat.draft.text = prompt;
    await chat.send(_model, service);
    return chat.turns.last;
  }

  Future<void> clarify() async {
    replay.turns.addAll([
      _tool('locate_heading', {'path': _path, 'title': '安装'}),
      const ModelTurn('找到两处安装。请选择 ① 桌面 › 安装 或 ② 服务端 › 安装。'),
    ]);
    final turn = await send(_question);
    expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
    expect(turn.reply!.proposals, isEmpty);
    expect(replay.toolOutputs.last, containsPair('total_matches', 2));
    expect(
      replay.toolOutputs.last,
      containsPair('status', 'heading_ambiguous'),
    );
  }

  test(
    'B2-03 a named edit cannot bypass the locator for duplicate headings',
    () async {
      replay.turns.addAll([_edit(_first), const ModelTurn('已尝试修改桌面段落。')]);
      final turn = await send(_question);
      expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
      expect(turn.reply!.proposals, isEmpty);
      expect(editor.source.session.text, _raw);
    },
  );

  test(
    'B2-03 inserting an earlier match invalidates the previous ordinal',
    () async {
      await clarify();
      final requests = replay.requests;
      editor.source.text = '$_inserted$_raw';
      final turn = await send('第一个');
      expect(turn.reply?.proposals ?? [], isEmpty);
      expect(replay.requests, requests);
      expect(editor.source.session.text, '$_inserted$_raw');
    },
  );

  for (final answer in ['桌面下的安装,就用新地址三个字', '第3行的安装,就用新地址三个字', '①']) {
    test(
      'B2-03 rechecking the confirmed first heading after $answer',
      () async {
        await clarify();
        replay.turns.addAll([
          _tool('locate_heading', {'path': _path, 'title': '安装'}),
          _edit(_first),
          const ModelTurn('等待审阅'),
        ]);
        final turn = await send(answer);
        expect(
          turn.reply!.proposals.single.result,
          _raw.replaceFirst(_first, '桌面请访问新地址。🧭'),
        );
        expect(editor.source.session.text, _raw);
      },
    );
  }

  test('B2-03 legacy payload cannot bypass duplicate heading review', () async {
    final payload = jsonEncode({
      'version': 1,
      'edits': [
        {'path': _path, 'old_text': _first, 'new_text': '改错位置'},
      ],
    });
    for (final prompt in ['只修改“安装”章节的最后一段', '第二个']) {
      replay.turns.add(ModelTurn('```starmd-edit\n$payload\n```'));
      final turn = await send(prompt);
      expect(turn.reply!.proposalError, isNull);
      expect(turn.reply!.proposals, isEmpty);
      if (prompt != '第二个') {
        expect(turn.reply!.headingChoices!.items, hasLength(2));
      }
    }
    expect(editor.source.session.text, _raw);
  });

  for (final revoked in [false, true]) {
    test(
      'B2-03 invalid or reattached choice stays local, revoked=$revoked',
      () async {
        await clarify();
        final count = replay.requests;
        if (revoked) {
          chat.detach(_path);
          chat.attach(_path);
        }
        for (final answer in [revoked ? '第一个' : '第三个', '第二个']) {
          final turn = await send(answer);
          expect(turn.reply?.reselectHeading, true);
          expect(turn.reply?.proposals, isEmpty);
          expect(replay.requests, count);
        }
      },
    );
  }

  for (final (target, allowed) in [(_second, true), (_first, false)]) {
    test(
      'B2-03 choosing the second match ${allowed ? 'allows it' : 'rejects a first-match edit'}',
      () async {
        await clarify();
        replay.turns.addAll([_edit(target), const ModelTurn('已尝试修改安装段落。')]);
        final turn = await send('第二个');
        expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
        final proposals = turn.reply!.proposals;
        if (allowed) {
          expect(
            proposals.single.result,
            _raw.replaceFirst(_second, '服务端请访问新地址。'),
          );
        } else {
          expect(proposals, isEmpty);
        }
        expect(editor.source.session.text, _raw);
      },
    );
  }
}
