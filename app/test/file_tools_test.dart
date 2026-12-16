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

  test('native path tools deny both directions across a folder grant and protect new edits on recall', () async {
    final prior = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    addTearDown(() => HttpOverrides.global = prior);
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final server = await ModelServer.create();
    addTearDown(server.close);
    final store = fixture.store;
    await store.createDirectory('allowed');
    await store.createDirectory('neighbor');
    final before = utf8.encode('# Source\r\n');
    await store.import('allowed/doc.md', before);
    await store.import('neighbor/private.md', utf8.encode('Private'));
    final models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/prefs.json')),
    );
    addTearDown(models.dispose);
    await models.load();
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'Local model',
      model: 'test',
      endpoint: server.endpoint,
      protocol: ModelProtocol.chatCompletions,
    );
    await models.put(model);
    await models.authorize(model, 'synthetic', remember: false);
    final service = fixtureChatService(
      models: models,
      currentStore: () => store,
      document: (_) async => throw StateError('No editor needed'),
      transport: ModelHttpTransport(clientFactory: server.client),
    );
    final chat =
        ChatSession(
            store.root.absolute.path,
            restoreTurn: (owner, turn) async =>
                (await service.recall(owner, turn)).complete,
          )
          ..chooseFolder('allowed')
          ..updateIndex(['allowed/doc.md', 'neighbor/private.md']);
    addTearDown(chat.dispose);
    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      if (server.bodies.length == 1) {
        writeChatTool(response, 0, 'move_file', {
          'path': 'allowed/doc.md',
          'destination': 'neighbor/moved.md',
        });
        writeChatTool(response, 1, 'move_file', {
          'path': 'neighbor/private.md',
          'destination': 'allowed/private.md',
        });
        writeChatTool(response, 2, 'create_file', {
          'path': 'allowed/new.md',
          'content': '# Real saved content',
        });
        finishChatSse(response, tools: true);
      } else {
        writeChatDelta(response, 'Only the permitted create took effect.');
        finishChatSse(response);
      }
    };
    chat.draft.text = 'Move the files and create new.md';
    await chat.send(model, service);
    final turn = chat.turns.single;
    expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
    expect(turn.appliedPaths, ['allowed/new.md']);
    final newFile = await store.resolve('allowed/new.md');
    expect(await newFile.readAsString(), '# Real saved content');
    expect(await (await store.resolve('allowed/doc.md')).readAsBytes(), before);
    expect(
      await (await store.resolve('neighbor/private.md')).readAsString(),
      'Private',
    );
    expect(await (await store.resolve('neighbor/moved.md')).exists(), isFalse);
    expect(await (await store.resolve('allowed/private.md')).exists(), isFalse);

    await newFile.writeAsString('Later manual edit');
    expect(await chat.recallTurn(turn), isFalse);
    expect(await newFile.readAsString(), 'Later manual edit');
    expect(chat.turns, [turn]);
  });

  test(
    'Windows case-only rename preserves bytes and the exact spelling',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final original = utf8.encode('# Notes\r\n');
      await store.import('notes.md', original);
      final session = await store.open('notes.md');
      addTearDown(session.dispose);
      await store.rename(session, 'Notes.md', allowCaseOnly: true);
      expect(session.path, 'Notes.md');
      expect(await store.list(), ['Notes.md']);
      expect(await (await store.resolve('Notes.md')).readAsBytes(), original);
    },
    skip: !Platform.isWindows,
  );
}
