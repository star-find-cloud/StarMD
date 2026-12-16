import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/opencode_session_responses_fixture.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Responses creates two siblings in an empty folder in one batch',
    () async {
      final prior = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = prior);
      final server = await ModelServer.create();
      addTearDown(server.close);
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      const folder = 'doc/设计文档';
      const paths = ['$folder/地图子类设计', '$folder/敌怪子类设计'];
      await store.createDirectory('doc');
      await store.createDirectory(folder);
      final models = ModelRegistry(
        PreferencesStore(File('${fixture.container.path}/prefs.json')),
      );
      addTearDown(models.dispose);
      await models.load();
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Local',
        model: 'test',
        endpoint: server.endpoint,
        protocol: ModelProtocol.responses,
      );
      await models.put(model);
      await models.authorize(model, 'fixture', remember: false);
      server.handler = (request) async {
        startModelSse(request.response);
        if (server.bodies.length == 1) {
          startOpenCodeResponse(request.response, 'resp1');
          for (final (i, path) in paths.indexed) {
            writeOpenCodeResponseCall(
              request.response,
              index: i,
              name: 'create_directory',
              arguments: jsonEncode({'path': path}),
              completed: true,
            );
          }
          writeOpenCodeResponseFrame(request.response, {
            'type': 'response.completed',
            'response': {'id': 'resp1', 'status': 'completed', 'output': []},
          });
        } else {
          finishOpenCodeResponse(request.response, '已创建两个目录');
        }
      };
      final service = fixtureChatService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('No document needed'),
        transport: ModelHttpTransport(clientFactory: server.client),
      );
      final chat = ChatSession(
        store.root.absolute.path,
        restoreTurn: (owner, turn) async =>
            (await service.recall(owner, turn)).complete,
      )..chooseFolder(folder);
      addTearDown(chat.dispose);
      chat.draft.text = '新增地图子类设计和敌怪子类设计两个同级目录';
      await chat.send(model, service);
      expect(
        chat.turns.single.state,
        ChatTurnState.complete,
        reason: '${chat.turns.single.error} : ${server.bodies.length}',
      );
      final reply = chat.turns.single.reply!;
      expect(reply.text, '已创建两个目录');
      expect(server.bodies, hasLength(2));
      final names = (server.bodies.first['tools'] as List).map(
        (v) => v['name'],
      );
      expect(
        names,
        containsAll([
          'create_directory',
          'read',
          'glob',
          'request_parent_access',
        ]),
      );
      expect(names, isNot(contains('propose_markdown_edit')));
      final results = (server.bodies.last['input'] as List).where(
        (item) => item['type'] == 'function_call_output',
      );
      expect(results.map((item) => item['call_id']).toSet(), {
        'call_0',
        'call_1',
      });
      expect(chat.turns.single.appliedPaths.toSet(), paths.toSet());
      for (final path in paths) {
        expect(await (await store.resolveDirectory(path)).exists(), isTrue);
      }
      expect(await chat.recallTurn(chat.turns.single), isTrue);
      for (final path in paths) {
        expect(await (await store.resolveDirectory(path)).exists(), isFalse);
      }
    },
  );
}
