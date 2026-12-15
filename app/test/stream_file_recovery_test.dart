import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  streamFileRecoveryTests();
}

void streamFileRecoveryTests({bool native = false}) {
  for (final scenario in [
    'EOF',
    'EOF with partial tool input',
    'cancel',
    'cancel during refresh',
    'cancel before write',
  ]) {
    final stop = scenario == 'cancel';
    final pause = scenario.startsWith('cancel ');
    final write = scenario != 'cancel before write';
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
      final chat = ChatSession(store.root.absolute.path)..chooseFolder('maps');
      addTearDown(chat.dispose);
      final created = <String>[];
      final updating = Completer<void>();
      final release = Completer<void>();
      const budget = ContextBudget(32768);
      final service = AiRequestService(
        models: models,
        currentStore: () => store,
        budget: budget,
        document: (_) => throw StateError('No document read expected'),
        transport: ModelHttpTransport(clientFactory: server.client),
        fileAction: (_, command, check) async {
          if (write) {
            await store.createEmptyMarkdown(command.path, beforeWrite: check);
            created.add(command.path);
          }
          if (pause) {
            updating.complete();
            await release.future;
            if (!write) return false;
          }
          if (!pause) chat.updateIndex(await store.list());
          return true;
        },
      );
      server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (server.bodies.length == 1) {
          writeChatTool(response, 0, 'create_file', {'path': 'maps/north.md'});
          finishChatSse(response, tools: true);
        } else {
          chat.draft.text = 'next question';
          writeChatDelta(response, 'North');
          if (scenario == 'EOF with partial tool input') {
            response.write(
              'data: ${jsonEncode({
                'choices': [
                  {
                    'delta': {
                      'tool_calls': [
                        {
                          'index': 0,
                          'id': 'incomplete-south',
                          'type': 'function',
                          'function': {'name': 'create_file', 'arguments': '{"path":"maps/south'},
                        },
                      ],
                    },
                  },
                ],
              })}\n\n',
            );
            // Keep usage in the partial round without signaling finish.
            response.write(
              'data: {"choices":[],"usage":{"prompt_tokens":100,"completion_tokens":2}}\n\n',
            );
            return;
          }
          writeChatTool(response, 0, 'create_file', {'path': 'maps/south.md'});
          response.write(
            'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":100,"completion_tokens":2}}\n\n',
          );
          // No [DONE]. Even valid arguments cannot be executed here.
        }
      };
      if (stop) {
        chat.addListener(() {
          if (chat.sending && chat.turns.last.response == 'North') {
            chat.cancel();
          }
        });
      }
      chat.draft.text = 'Create two empty Markdown files in maps';
      final sending = chat.send(model, service);
      if (pause) {
        await updating.future;
        final pending = chat.turns.single;
        chat.cancel();
        await sending;
        final notified = Completer<void>();
        chat.addListener(() {
          if (!notified.isCompleted) notified.complete();
        });
        try {
          expect(chat.canRetry(pending, service), isFalse);
          await chat.retry(pending, service);
          expect(server.bodies, hasLength(1));
        } finally {
          release.complete();
        }
        await notified.future.timeout(const Duration(seconds: 5));
        expect(pending.filesChanged, write);
        expect(chat.canRetry(pending, service), !write);
        expect(await store.list(), [if (write) 'maps/north.md']);
        expect(server.bodies, hasLength(1));
        return;
      }
      await sending;
      final turn = chat.turns.single;
      expect(turn.state, stop ? ChatTurnState.cancelled : ChatTurnState.failed);
      if (!stop) {
        expect(turn.error, AppErrorCode.modelStreamInterrupted);
        expect(turn.usage.last.total, 102);
      }
      expect(turn.filesChanged, isTrue);
      expect(turn.response, 'North');
      expect(turn.usage, hasLength(2));
      expect(turn.usage.first.tools, 1);
      expect(turn.usage.last.tools, 0);
      expect(chat.draft.text, 'next question');
      expect(chat.canRetry(turn, service), isFalse);
      await chat.retry(turn, service);
      expect(server.bodies, hasLength(2));
      for (final body in server.bodies) {
        expect(body['max_tokens'], budget.responseTokens);
      }
      expect(created, ['maps/north.md']);
      expect(await store.list(), created);
      expect(
        await (await store.resolve(created.single)).readAsBytes(),
        isEmpty,
      );
      final restored = ChatSession.fromHistoryJson(chat.toHistoryJson());
      addTearDown(restored.dispose);
      expect(restored.turns.single.filesChanged, isTrue);
      expect(restored.turns.single.error, turn.error);
      expect(restored.turns.single.response, 'North');
      expect(restored.draft.text, 'next question');
    }

    final name = 'file operation recovery after $scenario';
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(exercise);
      });
    } else {
      test(name, exercise);
    }
  }
}
