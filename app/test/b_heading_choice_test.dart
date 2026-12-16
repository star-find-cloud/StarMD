import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final usePatch in [false, true]) {
    test(
      'duplicate heading choices bind native editing to the confirmed section (patch=$usePatch)',
      () async {
        final prior = HttpOverrides.current;
        HttpOverrides.global = _LocalHttp();
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        final server = await ModelServer.create();
        addTearDown(server.close);
        final models = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/prefs.json')),
          vault: CredentialVault(MemoryCredentialStore()),
        );
        addTearDown(models.dispose);
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Local',
          model: usePatch ? 'gpt-5' : 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.load();
        await models.put(model);
        await models.authorize(model, 'synthetic', remember: true);

        await fixture.store.createDirectory('doc');
        const path = 'doc/manual.md';
        const raw =
            '# Desktop\r\n\r\n## Setup\r\n\r\nDesktop old.\r\n\r\n'
            '# Server\r\n\r\n## Setup\r\n\r\nServer old.\r\n';
        final disk = File('${fixture.store.root.path}/$path');
        await disk.writeAsString(raw);
        final source = SourceTextController(await fixture.store.open(path));
        final editor = await LiveDocumentController.create(source);
        addTearDown(() {
          editor.dispose();
          source.dispose();
          source.session.dispose();
        });
        final service = fixtureChatService(
          models: models,
          currentStore: () => fixture.store,
          document: (_) async => editor,
          editorFor: (_) => editor,
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final chat = ChatSession(fixture.store.root.absolute.path)
          ..chooseFolder('doc')
          ..updateIndex([path])
          ..attach(path);
        addTearDown(chat.dispose);
        server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          switch (server.bodies.length) {
            case 1:
              writeChatTool(response, 0, 'locate_heading', {
                'path': path,
                'title': 'Setup',
              });
              finishChatSse(response, tools: true);
            case 2:
              writeChatDelta(response, 'Which Setup section?');
              finishChatSse(response);
            case 3:
              for (final (index, old, next) in [
                (0, 'Desktop old.', 'Wrong section.'),
                (1, 'Server old.', 'Server new.'),
              ]) {
                if (usePatch) {
                  writeChatTool(response, index, 'patch', {
                    'patchText':
                        '*** Begin Patch\n*** Update File: $path\n@@\n-$old\n+$next\n*** End Patch',
                  });
                } else {
                  writeChatTool(response, index, 'edit', {
                    'path': path,
                    'oldString': old,
                    'newString': next,
                  });
                }
              }
              finishChatSse(response, tools: true);
            default:
              writeChatDelta(response, 'Updated the Server section.');
              finishChatSse(response);
          }
        };
        chat.draft.text = 'Change the last paragraph of Setup';
        await chat.send(model, service);
        final question = chat.turns.single;
        expect(
          question.state,
          ChatTurnState.complete,
          reason: question.error?.name,
        );
        final choices = question.reply!.headingChoices!;
        expect(choices.items.map((item) => item.parents.single), [
          'Desktop',
          'Server',
        ]);
        expect(await disk.readAsString(), raw);
        await chat.send(model, service, answer: (turn: question, text: '第二个'));
        final edit = chat.turns.last;
        expect(edit.state, ChatTurnState.complete, reason: edit.error?.name);
        expect(edit.appliedPaths, [path]);
        expect(
          await disk.readAsString(),
          raw.replaceFirst('Server old.', 'Server new.'),
        );
      },
    );
  }
}
