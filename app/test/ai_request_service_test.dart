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
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final noteOnly in [true, false]) {
    test(
      noteOnly
          ? 'explicit conversation notes expose no workspace tools or file content'
          : 'ordinary file questions read just the requested lines without forced follow-up',
      () async {
        final prior = HttpOverrides.current;
        HttpOverrides.global = _LocalHttp();
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        final store = fixture.store;
        final server = await ModelServer.create();
        addTearDown(server.close);
        final models = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/settings.json')),
        );
        addTearDown(models.dispose);
        await models.load();
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.deepseek,
          name: 'Service fixture',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'synthetic', remember: false);
        const path = 'chapter.md';
        const edge = '_excluded_line_marker_';
        const excerpt = '_inside_requested_lines_';
        final original =
            'Intro\n$excerpt\n$edge\n' +
            List.generate(5500, (i) => 'Unrelated line $i').join('\n');
        await store.import(path, utf8.encode(original));
        final service = fixtureChatService(
          models: models,
          currentStore: () => store,
          document: (_) => throw StateError('No eager editor read'),
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final chat = ChatSession(store.root.absolute.path)
          ..updateIndex([path])
          ..attach(path);
        addTearDown(chat.dispose);
        server.handler = (request) async {
          startModelSse(request.response);
          if (server.bodies.length == 1) {
            if (noteOnly) {
              writeChatTool(request.response, 0, 'read', {'path': path});
            } else {
              writeChatTool(request.response, 0, 'read', {
                'path': path,
                'offset': 2,
                'limit': 1,
              });
            }
            finishChatSse(request.response, tools: true);
          } else {
            writeChatDelta(
              request.response,
              noteOnly ? '记录了约定。' : 'Line 2 matched.',
            );
            finishChatSse(request.response);
          }
        };
        chat.draft.text = noteOnly ? '待办1,核对安装链接,只记录' : 'Read only line 2';
        await chat.send(model, service);
        final turn = chat.turns.single;
        expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
        expect(turn.appliedPaths, isEmpty);
        expect((await store.open(path)).text, original);
        expect(jsonEncode(server.bodies.first), isNot(contains(excerpt)));
        final tools = server.bodies.first['tools'] as List?;
        if (noteOnly) {
          expect(tools ?? [], isEmpty);
          expect(jsonEncode(server.bodies), isNot(contains(excerpt)));
          expect(turn.response, '记录了约定。');
        } else {
          expect(
            tools!.map((tool) => tool['function']['name']),
            containsAll(['read', 'edit']),
          );
          final wire = jsonEncode(server.bodies.last);
          expect(wire, contains(excerpt));
          expect(wire, isNot(contains(edge)));
          expect(wire, isNot(contains('Unrelated line 5000')));
          expect(server.bodies, hasLength(2));
          expect(turn.response, 'Line 2 matched.');
        }
      },
    );
  }
}
