import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const path = 'doc/status.md';
  const other = 'doc/private.md';
  const blocker = '合成阻塞：验收章尚缺绿松石印记。';
  const prompt = '分析当前阻塞点';
  const marker =
      '<｜｜DSML｜｜invoke name="read_markdown">{"path":"doc/private.md"}';

  late ModelServer server;
  late IsolatedWorkspace fixture;
  late ModelRegistry registry;
  late ModelConfig model;
  late ChatSession chat;
  late AiRequestService service;
  late Map<String, LiveDocumentController> opened;
  late HttpOverrides? prior;

  setUp(() async {
    prior = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    server = await ModelServer.create();
    fixture = await IsolatedWorkspace.create();
    await Directory('${fixture.store.root.path}/doc').create();
    await fixture.store.import(path, utf8.encode(blocker));
    await fixture.store.import(other, utf8.encode('UNREAD_SYNTHETIC_BODY'));
    registry = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/prefs.json')),
    );
    await registry.load();
    model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.deepseek,
      name: 'DeepSeek',
      model: 'deepseek-flash',
      endpoint: server.endpoint,
      protocol: ModelProtocol.chatCompletions,
    );
    await registry.put(model);
    await registry.authorize(model, 'synthetic-key', remember: false);
    opened = {};
    service = AiRequestService(
      models: registry,
      currentStore: () => fixture.store,
      document: (path) async =>
          opened[path] ??= await LiveDocumentController.create(
            SourceTextController(await fixture.store.open(path)),
          ),
      transport: ModelHttpTransport(clientFactory: server.client),
    );
    chat = ChatSession(fixture.store.root.absolute.path)
      ..updateIndex([path, other])
      ..chooseFolder('doc')
      ..draft.text = prompt;
  });
  tearDown(() async {
    chat.dispose();
    for (final controller in opened.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    registry.dispose();
    await server.close();
    await fixture.dispose();
    HttpOverrides.global = prior;
  });

  void read(HttpResponse response) {
    writeChatDelta(response, '先查找资料。');
    writeChatTool(response, 0, 'read_markdown', {'path': path});
    finishChatSse(response, tools: true);
  }

  void malformed(HttpResponse response) {
    for (final piece in ['先查找资料。<｜', marker.substring(2)]) {
      writeChatDelta(response, piece);
    }
    finishChatSse(response);
  }

  for (final leaks in [0, 2]) {
    test(
      'AND-AI-01 folder answer cites verified text with $leaks malformed rounds',
      () async {
        server.handler = (req) async {
          startModelSse(req.response);
          if (server.bodies.length == 1) return read(req.response);
          if (server.bodies.length <= leaks + 1) return malformed(req.response);
          final messages = server.bodies.last['messages'] as List;
          final result = jsonDecode(
            messages.singleWhere((m) => m['role'] == 'tool')['content']
                as String,
          );
          writeChatDelta(
            req.response,
            '${result['path']}：${result['content']}',
          );
          finishChatSse(req.response);
        };
        await chat.send(model, service);
        final turn = chat.turns.single;
        expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
        expect(turn.response, contains('$path：$blocker'));
        expect(turn.response, isNot(contains('DSML')));
        expect(turn.reply!.proposals, isEmpty);
        expect(opened.keys, [path]);
        expect(server.bodies.length, leaks + 2);
        for (final body in server.bodies) {
          expect(body['model'], 'deepseek-flash');
          final messages = jsonEncode(body['messages']);
          expect(messages, contains(prompt));
          expect(messages, isNot(contains('UNREAD_SYNTHETIC_BODY')));
          expect(messages, isNot(contains(marker)));
        }
        expect(server.bodies.first['tools'], isNotEmpty);
        if (leaks == 2) {
          expect(server.bodies.last.containsKey('tools'), isFalse);
        }
      },
    );
  }
  for (final hasRead in [true, false]) {
    test(
      'AND-AI-01 final malformed response exposes evidence gap with prior read $hasRead',
      () async {
        server.handler = (req) async {
          startModelSse(req.response);
          if (hasRead && server.bodies.length == 1) return read(req.response);
          malformed(req.response);
        };
        await chat.send(model, service);
        final turn = chat.turns.single;
        expect(turn.error, AppErrorCode.aiToolProtocol);
        expect(turn.response, isEmpty);
        expect(
          turn.lastReadPage,
          hasRead ? (path: path, from: 0, to: blocker.length) : null,
        );
        final gap = const Strings(true)
            .toolProtocolGap(turn.lastReadPage, path);
        expect(gap, contains(path));
        expect(gap, contains(hasRead ? '0–${blocker.length}' : '没有可核实'));
        expect(server.bodies.length, hasRead ? 4 : 3);
        expect(server.bodies.last.containsKey('tools'), isFalse);
        expect(opened.keys, hasRead ? [path] : isEmpty);
      },
    );
  }

  test(
    'AND-AI-01 stop during repair never dispatches a continuation',
    () async {
      chat.addListener(() {
        if (chat.turns.lastOrNull?.progress == AgentProgress.repairing &&
            chat.sending) {
          chat.cancel();
        }
      });
      server.handler = (req) async {
        startModelSse(req.response);
        malformed(req.response);
      };
      await chat.send(model, service);
      expect(chat.turns.single.state, ChatTurnState.cancelled);
      await Future<void>.delayed(Duration.zero);
      expect(server.bodies.length, 1);
      expect(opened, isEmpty);
    },
  );
}
