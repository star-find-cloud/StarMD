import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  streamFileRecoveryTests();
}

void streamFileRecoveryTests({bool native = false}) {
  for (final stop in [false, true]) {
    Future<void> exercise() async {
      final prior = HttpOverrides.current;
      HttpOverrides.global = RealModelHttpOverrides();
      addTearDown(() => HttpOverrides.global = prior);
      final server = await ModelServer.create();
      addTearDown(server.close);
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('maps');
      final models = ModelRegistry(
        PreferencesStore(File('${fixture.container.path}/prefs.json')),
      );
      addTearDown(models.dispose);
      await models.load();
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Synthetic',
        model: 'local',
        endpoint: server.endpoint,
        protocol: ModelProtocol.chatCompletions,
      );
      await models.put(model);
      await models.authorize(model, 'synthetic', remember: false);
      final service = fixtureChatService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('No rich editor required'),
        transport: ModelHttpTransport(clientFactory: server.client),
      );
      final chat = ChatSession(
        store.root.absolute.path,
        restoreTurn: (owner, turn) async =>
            (await service.recall(owner, turn)).complete,
      )..chooseFolder('maps');
      addTearDown(chat.dispose);
      final release = Completer<void>();
      server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (server.bodies.length == 1) {
          writeChatTool(response, 0, 'create_file', {
            'path': 'maps/north.md',
            'content': 'North',
          });
          finishChatSse(response, tools: true);
        } else if (server.bodies.length == 2) {
          chat.draft.text = 'Next question';
          writeChatDelta(response, 'North');
          writeChatToolFragment(response, {
            'index': 0,
            'id': 'pending-south',
            'type': 'function',
            'function': {
              'name': 'create_file',
              'arguments': '{"path":"maps/south',
            },
          });
          await response.flush();
          if (stop) await release.future;
        } else {
          // OpenCode retries interrupted transports. Its next round sees
          // the already-settled creation and must not replay either call.
          writeChatDelta(response, 'North survived the reconnect.');
          finishChatSse(response);
        }
      };
      if (stop) {
        chat.addListener(() {
          if (chat.canCancelRequest && chat.turns.last.response == 'North') {
            chat.cancel();
          }
        });
      }
      chat.draft.text = 'Create north and south in maps';
      try {
        await chat.send(model, service).timeout(const Duration(seconds: 10));
      } finally {
        if (!release.isCompleted) release.complete();
      }
      final turn = chat.turns.single;
      expect(
        turn.state,
        stop ? ChatTurnState.cancelled : ChatTurnState.complete,
      );
      expect(turn.response, contains('North'));
      expect(turn.appliedPaths, ['maps/north.md']);
      expect(await store.list(), ['maps/north.md']);
      expect(server.bodies, hasLength(stop ? 2 : 3));
      expect(chat.canRetry(turn, service), isFalse);
      expect(chat.draft.text, 'Next question');
      expect(await chat.recallTurn(turn), isTrue);
      expect(await store.list(), isEmpty);
      expect(chat.draft.text, contains('Next question'));
    }

    final name =
        'recall keeps completed file effects after ${stop ? 'cancel' : 'partial EOF'}';
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(exercise);
      });
    } else {
      test(name, exercise);
    }
  }
}
