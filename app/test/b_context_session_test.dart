import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in [
    'reattach',
    'reopen after reattach',
    'external replacement',
    'replacement then reopen',
    'replacement after heading lookup',
  ]) {
    test(
      'native history never resumes stale confidential scope after $mode',
      () async {
        final replacement = mode.contains('replacement');
        final headingLookup = mode.contains('heading');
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
          name: 'Context',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'fixture', remember: false);
        const path = 'source.md';
        const first = 'original-only-marker';
        const updated = 'replaced-only-marker';
        const suggestion = 'Suggestion: make the introduction shorter.';
        await store.import(path, utf8.encode('# Introduction\n$first'));
        final file = await store.resolve(path);
        final source = SourceTextController(await store.open(path));
        final editor = await LiveDocumentController.create(source);
        addTearDown(() {
          editor.dispose();
          source.dispose();
          source.session.dispose();
        });
        final service = fixtureChatService(
          models: models,
          currentStore: () => store,
          document: (_) async => editor,
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final original = ChatSession(store.root.absolute.path)
          ..updateIndex([path])
          ..attach(path);
        addTearDown(original.dispose);
        server.handler = (request) async {
          startModelSse(request.response);
          final i = server.bodies.length;
          if (i == 1 || i == 3) {
            final locate = i == 1 && headingLookup;
            writeChatTool(
              request.response,
              i,
              locate ? 'locate_heading' : 'read',
              {'path': path, if (locate) 'title': 'Introduction'},
            );
            finishChatSse(request.response, tools: true);
          } else {
            writeChatDelta(request.response, i == 2 ? suggestion : 'Ready');
            finishChatSse(request.response);
          }
        };
        original.draft.text = 'Read source content';
        await original.send(model, service);
        expect(original.turns.single.response, suggestion);
        if (headingLookup) {
          expect(original.turns.single.reply!.versions, contains(path));
        } else {
          expect(jsonEncode(server.bodies[1]), contains(first));
        }

        var chat = original;
        if (replacement) {
          expect(first.length, updated.length);
          await file.writeAsString('# Introduction\n$updated', flush: true);
          await file.setLastModified(
            DateTime.now().add(const Duration(seconds: 1)),
          );
        } else {
          original.detach(path);
          original.attach(path);
          if (mode == 'reopen after reattach') {
            chat = ChatSession.fromHistoryJson(original.toHistoryJson())
              ..updateIndex([path]);
            addTearDown(chat.dispose);
            await service.recover([chat]);
          }
        }
        chat.draft.text = 'Read latest content';
        await chat.send(model, service);
        expect(chat.turns.last.response, 'Ready');
        final followUp = jsonEncode(server.bodies[2]);
        expect(followUp, isNot(contains(first)));
        expect(
          followUp,
          replacement ? contains(suggestion) : isNot(contains(suggestion)),
        );
        expect(
          chat.turns.last.messageId!.split(':').first,
          isNot(original.turns.first.messageId!.split(':').first),
        );
        expect(
          jsonEncode(server.bodies[3]),
          contains(replacement ? updated : first),
        );
        if (mode == 'replacement then reopen') {
          final reopened = ChatSession.fromHistoryJson(chat.toHistoryJson())
            ..updateIndex([path]);
          addTearDown(reopened.dispose);
          chat = reopened;
        }
        chat.draft.text = 'Explain the suggestion once more';
        await chat.send(model, service);
        final third = jsonEncode(server.bodies[4]);
        if (replacement) {
          expect(
            RegExp(RegExp.escape(suggestion)).allMatches(third),
            hasLength(1),
          );
          expect(RegExp('Read source content').allMatches(third), hasLength(1));
        } else {
          expect(third, isNot(contains(suggestion)));
        }
        expect(RegExp('Read latest content').allMatches(third), hasLength(1));
        if (replacement) expect(third, isNot(contains(first)));
      },
    );
  }
}
