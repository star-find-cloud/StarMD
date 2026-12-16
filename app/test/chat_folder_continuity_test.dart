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
  for (final decision in [
    'grant',
    'deny',
    'typed',
    'reopened',
    'changed',
    'renewed',
  ]) {
    test(
      'parent grant remains a live, scoped user decision ($decision)',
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
          PreferencesStore(File('${fixture.container.path}/config.json')),
        );
        addTearDown(models.dispose);
        await models.load();
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Folder continuity',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'fixture', remember: false);
        const folder = 'Doc/Design';
        const current = '$folder/current.md';
        const sibling = 'Doc/shared.md';
        const private = 'marker-from-parent';
        const reason = '需要读取同级规范';
        await store.createDirectory('Doc');
        await store.createDirectory(folder);
        await store.import(current, utf8.encode('current'));
        await store.import(sibling, utf8.encode(private));
        final service = fixtureChatService(
          models: models,
          currentStore: () => store,
          document: (_) => throw StateError('No open editor needed'),
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final original = ChatSession(store.root.absolute.path)
          ..updateIndex([current, sibling])
          ..chooseFolder(folder);
        addTearDown(original.dispose);
        server.handler = (request) async {
          startModelSse(request.response);
          switch (server.bodies.length) {
            case 1:
              writeChatTool(request.response, 0, 'request_parent_access', {
                'reason': reason,
              });
              writeChatTool(request.response, 1, 'read', {'path': sibling});
              finishChatSse(request.response, tools: true);
            case 3:
              writeChatTool(request.response, 0, 'read', {'path': sibling});
              finishChatSse(request.response, tools: true);
            default:
              writeChatDelta(request.response, 'Follow-up');
              finishChatSse(request.response);
          }
        };
        original.draft.text = 'Could you inspect the shared file?';
        await original.send(model, service);
        final turn = original.turns.single;
        expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
        expect(turn.reply?.parentAccessReason, reason);
        expect(original.canAnswerParentAccess(turn, model, service), isTrue);
        expect(jsonEncode(server.bodies[1]), isNot(contains(private)));
        var active = original;
        switch (decision) {
          case 'grant':
            original.draft.text = 'Read after explicit grant';
            original.answerParentAccess(turn, model, service, grant: true);
            expect(original.draft.text, 'Read after explicit grant');
            expect(turn.parentAccessDecision, ParentAccessDecision.granted);
          case 'deny':
            original.answerParentAccess(turn, model, service, grant: false);
            original.answerParentAccess(turn, model, service, grant: true);
            expect(turn.parentAccessDecision, ParentAccessDecision.denied);
          case 'typed':
            break;
          case 'reopened':
            active = ChatSession.fromHistoryJson(original.toHistoryJson())
              ..updateIndex([current, sibling]);
            addTearDown(active.dispose);
            final restored = active.turns.single;
            expect(
              active.canAnswerParentAccess(restored, model, service),
              isFalse,
            );
            active.answerParentAccess(restored, model, service, grant: true);
          case 'changed':
            original.chooseFolder('Doc');
            original.chooseFolder(folder);
            expect(
              original.canAnswerParentAccess(turn, model, service),
              isFalse,
            );
            original.answerParentAccess(turn, model, service, grant: true);
          case 'renewed':
            await models.authorize(model, 'fixture-new-key', remember: false);
            expect(
              original.canAnswerParentAccess(turn, model, service),
              isFalse,
            );
            original.answerParentAccess(turn, model, service, grant: true);
        }
        expect(turn.request.folder, folder);
        expect(active.folder, decision == 'grant' ? 'Doc' : folder);
        expect(
          server.bodies,
          hasLength(2),
          reason: 'consent alone sends no prompt',
        );
        active.draft.text = decision == 'typed'
            ? 'I consent, read it'
            : 'Read the file';
        await active.send(model, service);
        final wire = jsonEncode(server.bodies.last);
        if (decision == 'grant') {
          expect(wire, contains(private));
        } else {
          expect(wire, isNot(contains(private)));
        }
        expect(
          active.canAnswerParentAccess(active.turns.first, model, service),
          isFalse,
        );
      },
    );
  }
}
