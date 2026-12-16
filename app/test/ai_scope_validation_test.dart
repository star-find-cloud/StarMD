import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final switchWorkspace in [false, true]) {
    test(
      switchWorkspace
          ? 'a stale workspace route cannot consume a later draft or write'
          : 'Git index and worktree changes do not invalidate an authorized Markdown read',
      () async {
        final prior = HttpOverrides.current;
        HttpOverrides.global = _LocalHttp();
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = await IsolatedWorkspace.create();
        final second = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        addTearDown(second.dispose);
        final firstStore = fixture.store;
        var active = firstStore;
        const path = 'scope.md';
        await firstStore.import(path, utf8.encode('staged marker'));
        await second.store.import(path, utf8.encode('other workspace marker'));
        final disk = await firstStore.resolve(path);
        final repository = RepositoryService(firstStore);
        await repository.execute(RepositoryCommand.init);
        await repository.execute(RepositoryCommand.stage, path: path);
        final server = await ModelServer.create();
        addTearDown(server.close);
        final models = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/settings.json')),
        );
        addTearDown(models.dispose);
        await models.load();
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Scope',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'synthetic', remember: false);
        final service = fixtureChatService(
          models: models,
          currentStore: () => active,
          document: (_) => throw StateError('No editor open'),
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final chat = ChatSession(firstStore.root.absolute.path)
          ..updateIndex([path])
          ..attach(path);
        addTearDown(chat.dispose);
        server.handler = (request) async {
          startModelSse(request.response);
          if (server.bodies.length == 1) {
            if (switchWorkspace) {
              active = second.store;
              writeChatTool(request.response, 0, 'edit', {
                'path': path,
                'oldString': 'staged marker',
                'newString': 'unsafe',
              });
            } else {
              await disk.writeAsString('worktree marker', flush: true);
              writeChatTool(request.response, 0, 'read', {'path': path});
            }
            finishChatSse(request.response, tools: true);
          } else {
            writeChatDelta(request.response, 'Read the current document.');
            finishChatSse(request.response);
          }
        };
        chat.draft.text = 'Check current document';
        await chat.send(model, service);
        final turn = chat.turns.single;
        if (switchWorkspace) {
          expect(turn.error, AppErrorCode.aiContextChanged);
          expect(turn.appliedPaths, isEmpty);
          expect(server.bodies, hasLength(1));
          expect(await disk.readAsString(), 'staged marker');
          expect(
            (await second.store.open(path)).text,
            'other workspace marker',
          );
        } else {
          expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
          expect(turn.response, 'Read the current document.');
          final wire = jsonEncode(server.bodies.last);
          expect(wire, contains('worktree marker'));
          expect(wire, isNot(contains('staged marker')));
          expect(await disk.readAsString(), 'worktree marker');
        }
      },
    );
  }
}
