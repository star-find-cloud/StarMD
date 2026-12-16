import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
  test('native directory paths isolate a partly successful batch and recall only its effects', () async {
    final prior = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    addTearDown(() => HttpOverrides.global = prior);
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final store = fixture.store;
    final server = await ModelServer.create();
    addTearDown(server.close);
    final models = ModelRegistry(
      PreferencesStore(File(p.join(fixture.container.path, 'settings.json'))),
    );
    addTearDown(models.dispose);
    await models.load();
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'Directory tool fixture',
      model: 'fixture',
      endpoint: server.endpoint,
      protocol: ModelProtocol.chatCompletions,
    );
    await models.put(model);
    await models.authorize(model, 'synthetic', remember: false);
    for (final directory in [
      'Notes',
      'Notes/Area',
      'Notes/Occupied',
      'Outside',
    ]) {
      await store.createDirectory(directory);
    }
    final old = File(p.join(store.root.path, 'Notes', 'Area', 'a.txt'));
    final moved = File(p.join(store.root.path, 'Notes', 'Moved', 'a.txt'));
    final outside = File(p.join(store.root.path, 'Outside', 'private.md'));
    final internal = Directory(p.join(store.root.path, 'Notes', '.starmd'));
    await internal.create();
    await old.writeAsBytes([9, 100, 0, 255, 10]);
    await outside.writeAsString('private marker');
    if (!Platform.isWindows) {
      await Link(p.join(store.root.path, 'Notes', 'link'))
          .create(p.join(store.root.path, 'Outside'));
    }
    final created = Directory(p.join(store.root.path, 'Notes', '待办'));
    final routes = [
      ('create_directory', {'path': 'Notes/待办'}),
      (
        'move_directory',
        {'path': 'Notes/Area', 'destination': 'Notes/Occupied'},
      ),
      ('create_directory', {'path': 'Outside/NotAllowed'}),
      ('create_directory', {'path': 'Notes/../Escapes'}),
      ('delete_directory', {'path': 'Notes/.starmd'}),
      ('create_directory', {'path': 'Notes/C:\\restricted'}),
      if (!Platform.isWindows)
        ('create_directory', {'path': 'Notes/link/no-write'}),
    ];
    server.handler = (request) async {
      startModelSse(request.response);
      switch (server.bodies.length) {
        case 1:
          for (final (i, (tool, args)) in routes.indexed) {
            writeChatTool(request.response, i, tool, args);
          }
          finishChatSse(request.response, tools: true);
        case 2:
          writeChatTool(request.response, 0, 'move_directory', {
            'path': 'Notes/Area',
            'destination': 'Notes/Moved',
          });
          finishChatSse(request.response, tools: true);
        case 3:
          writeChatDelta(
            request.response,
            'Created 待办 and moved Area to Moved.',
          );
          finishChatSse(request.response);
        case 4:
          writeChatTool(request.response, 0, 'delete_directory', {
            'path': 'Notes/Moved',
          });
          finishChatSse(request.response, tools: true);
        default:
          writeChatDelta(request.response, 'Deleted Moved.');
          finishChatSse(request.response);
      }
    };
    final service = fixtureChatService(
      models: models,
      currentStore: () => store,
      document: (_) => throw StateError('No open document needed'),
      transport: ModelHttpTransport(clientFactory: server.client),
    );
    final chat = ChatSession(
      store.root.absolute.path,
      restoreTurn: (owner, turn) async =>
          (await service.recall(owner, turn)).complete,
    )..chooseFolder('Notes');
    addTearDown(chat.dispose);
    chat.draft.text = '待办：创建目录并移动 Area';
    await chat.send(model, service);
    final first = chat.turns.single;
    expect(first.state, ChatTurnState.complete, reason: '${first.error}');
    expect(first.response, 'Created 待办 and moved Area to Moved.');
    expect(
      first.appliedPaths.toSet(),
      {
        'Notes/Area',
        'Notes/Area/a.txt',
        'Notes/Moved',
        'Notes/Moved/a.txt',
        'Notes/待办',
      },
      reason: server.bodies
          .map(
            (body) => (body['messages'] as List)
                .where((item) => item['role'] == 'tool')
                .toList(),
          )
          .toString(),
    );
    expect(await created.exists(), isTrue);
    expect(await moved.readAsBytes(), [9, 100, 0, 255, 10]);
    expect(await old.exists(), isFalse);
    expect(await internal.exists(), isTrue);
    expect(await outside.readAsString(), 'private marker');
    expect(
      await Directory(p.join(store.root.path, 'Outside', 'NotAllowed'))
          .exists(),
      isFalse,
    );
    expect(
      await Directory(p.join(store.root.path, 'Outside', 'no-write')).exists(),
      isFalse,
    );
    expect(
      await Directory(p.join(store.root.path, 'Escapes')).exists(),
      isFalse,
    );
    final batch = (server.bodies[1]['messages'] as List)
        .where((item) => item['role'] == 'tool')
        .toList();
    expect(batch, hasLength(routes.length));
    expect(batch.first['content'], contains('Notes/待办'));
    for (final item in batch.skip(1)) {
      expect(item['content'], isNot(contains('"applied"')));
    }

    chat.draft.text = '删除已移动目录';
    await chat.send(model, service);
    expect(await moved.exists(), isFalse);
    expect(await chat.recallTurn(chat.turns.last), isTrue);
    expect(await moved.readAsBytes(), [9, 100, 0, 255, 10]);
    expect(await chat.recallTurn(chat.turns.single), isTrue);
    expect(await old.readAsBytes(), [9, 100, 0, 255, 10]);
    expect(await moved.exists(), isFalse);
    expect(await created.exists(), isFalse);
    expect(await internal.exists(), isTrue);
    expect(await outside.readAsString(), 'private marker');
  });
}
