import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/directory_tools.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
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
        final event = {
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [
              if (server.bodies.length == 1)
                for (final (i, path) in paths.indexed)
                  {
                    'type': 'function_call',
                    'call_id': 'call_$i',
                    'name': 'create_directory',
                    'arguments': jsonEncode({'path': path}),
                  }
              else
                {
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': '已创建两个目录'},
                  ],
                },
            ],
          },
        };
        request.response.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      };
      final service = AiRequestService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('No document needed'),
        transport: ModelHttpTransport(clientFactory: server.client),
        directoryAction: (_, command, check) async {
          expect(command.operation, DirectoryOperation.create);
          await store.createDirectory(command.path, beforeWrite: check);
          return true;
        },
      );
      final reply = await service.respond(
        ChatRequest(
          workspace: store.root.absolute.path,
          model: model,
          prompt: '新增地图子类设计和敌怪子类设计两个同级目录',
          paths: const [],
          folder: folder,
        ),
        ChatCancellation(),
        (_) {},
      );
      expect(reply.text, '已创建两个目录');
      expect(server.bodies, hasLength(2));
      final system =
          (server.bodies.first['input'] as List).first['content'] as String;
      expect(system, contains('Use create_directory to create empty folders'));
      expect(system, isNot(contains('select a parent folder in the chat')));
      final names = (server.bodies.first['tools'] as List).map(
        (v) => v['name'],
      );
      expect(
        names,
        unorderedEquals([
          ...DirectoryTools.definitions.map((tool) => tool.name),
          'request_parent_access',
        ]),
      );
      final results = (server.bodies.last['input'] as List).where(
        (item) => item['type'] == 'function_call_output',
      );
      expect(results.map((item) => item['call_id']), ['call_0', 'call_1']);
      expect(results.map((item) => jsonDecode(item['output'] as String)), [
        for (final path in paths) {'status': 'ok', 'path': path},
      ]);
      for (final path in paths) {
        expect(await (await store.resolveDirectory(path)).exists(), isTrue);
      }
    },
  );
}
