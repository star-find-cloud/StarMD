import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/chat_runtime_fixture.dart';

import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'HIST-02 cold send filters actual outbound history by grant and file',
    () async {
      final prior = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = prior);
      final server = await ModelServer.create();
      addTearDown(server.close);
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      const path = 'story.md';
      const original = 'RAW_SOURCE_AMBER';
      const answer = 'VISIBLE_REPLY_COPPER';
      const question = 'Explain the Star Harbor status';
      await fixture.store.import(path, utf8.encode(original));
      final prefs = PreferencesStore(
        File('${fixture.container.path}/prefs.json'),
      );
      final vault = CredentialVault(MemoryCredentialStore());
      final root = Directory('${fixture.container.path}/chat');
      final config = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.deepseek,
        name: 'Local model',
        model: 'deepseek-flash',
        endpoint: server.endpoint,
        protocol: ModelProtocol.chatCompletions,
      );
      server.handler = (req) async {
        startModelSse(req.response);
        writeChatDelta(req.response, answer);
        finishChatSse(req.response);
      };

      Future<void> send(ChatSession chat, ModelRegistry registry) async {
        final controller = await LiveDocumentController.create(
          SourceTextController(await fixture.store.open(path)),
        );
        final service = fixtureChatService(
          models: registry,
          currentStore: () => fixture.store,
          document: (_) async => controller,
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        try {
          await chat.send(config, service);
          expect(
            chat.turns.last.state,
            ChatTurnState.complete,
            reason: chat.turns.last.error?.name,
          );
        } finally {
          final source = controller.source;
          controller.dispose();
          source.dispose();
          source.session.dispose();
        }
      }

      final source = ModelRegistry(prefs, vault: vault);
      await source.load();
      await source.put(config);
      await source.authorize(config, 'synthetic-first-grant', remember: true);
      final initial = ChatSession(fixture.store.root.absolute.path)
        ..updateIndex([path])
        ..attach(path)
        ..draft.text = question;
      await send(initial, source);
      final library = ChatHistoryStore(root);
      await library.load();
      await library.save([initial.toHistoryJson()]);
      final persisted = await File('${root.path}/history.json').readAsString();
      expect(persisted, contains(answer));
      expect(persisted, isNot(contains(original)));
      expect(persisted, isNot(contains('synthetic-first-grant')));
      initial.dispose();
      source.dispose();
      expect(server.bodies, hasLength(1));

      final restored = ModelRegistry(prefs, vault: vault);
      addTearDown(restored.dispose);
      await restored.load();
      await restored.loadCredential(config);
      Future<String> followUp() async {
        final records = await ChatHistoryStore(root).load();
        final session = ChatSession.fromHistoryJson(records.single)
          ..updateIndex([path])
          ..draft.text = 'What follows?';
        final count = server.bodies.length;
        await send(session, restored);
        session.dispose();
        expect(server.bodies, hasLength(count + 1));
        return jsonEncode(server.bodies.last['messages']);
      }

      final unchanged = await followUp();
      expect(unchanged, contains(question));
      expect(unchanged, contains(answer));
      await File('${fixture.store.root.path}/$path')
          .writeAsString('RAW_SOURCE_BLUE');
      final changed = await followUp();
      // The new runner asks read on demand, rather than preloading a file.
      expect(changed, contains(path));
      expect(changed, isNot(contains('RAW_SOURCE_BLUE')));
      // An authorized user still expects the visible prior reply as
      // conversation context. Neither version of the raw source is replayed.
      expect(changed, contains(answer));
      expect(changed, isNot(contains(original)));
      await restored.authorize(
        config,
        'synthetic-other-grant',
        remember: false,
      );
      final reauthorized = await followUp();
      expect(reauthorized, isNot(contains(question)));
      expect(reauthorized, isNot(contains(answer)));
    },
  );
}
