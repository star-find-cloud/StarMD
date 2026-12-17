import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';
import 'support/widget_chat_history_store.dart';

class _LocalHttp extends HttpOverrides {}

void main() => runOpenCodeAppEntryTests();

void runOpenCodeAppEntryTests() {
  for (final dark in [false, true]) {
    final label = dark ? 'dark, narrow' : 'light, desktop';
    testWidgets('StarMdApp writes and recalls on the actual AI page ($label)', (
      tester,
    ) async {
      tester.view.physicalSize = dark
          ? const Size(520, 900)
          : const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final prior = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = prior);
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      final server = (await tester.runAsync(ModelServer.create))!;
      addTearDown(fixture.dispose);
      addTearDown(server.close);
      final vault = CredentialVault(MemoryCredentialStore());
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Local fixture',
        model: 'fixture',
        endpoint: server.endpoint,
        protocol: ModelProtocol.chatCompletions,
      );
      final disk = File('${fixture.store.root.path}/note.md');
      final other = File('${fixture.store.root.path}/second.md');
      final renamed = File('${fixture.store.root.path}/renamed.md');
      final child = File('${fixture.store.root.path}/New folder/generated.md');
      await tester.runAsync(() async {
        await disk.writeAsString('Before\n');
        await other.writeAsString('Second before\n');
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
          vault: vault,
        );
        await registry.load();
        await registry.put(model);
        await registry.authorize(model, 'synthetic', remember: true);
        await registry.setDisplay(language: 'en', autoSave: !dark, dark: dark);
        registry.dispose();
        server.handler = (request) async {
          startModelSse(request.response);
          if (server.bodies.length == 1) {
            writeChatTool(request.response, 0, 'edit', {
              'path': 'note.md',
              'oldString': 'Before',
              'newString': 'After',
            });
            writeChatTool(request.response, 1, 'edit', {
              'path': 'second.md',
              'oldString': 'Second before',
              'newString': 'Second after',
            });
            finishChatSse(request.response, tools: true);
          } else if (server.bodies.length == 3) {
            writeChatTool(request.response, 0, 'read', {'path': 'note.md'});
            finishChatSse(request.response, tools: true);
          } else if (server.bodies.length == 5) {
            writeChatTool(request.response, 0, 'create_directory', {
              'path': 'New folder',
            });
            finishChatSse(request.response, tools: true);
          } else if (server.bodies.length == 6) {
            writeChatTool(request.response, 0, 'create_file', {
              'path': 'New folder/generated.md',
              'content': 'Generated without review.\n',
            });
            finishChatSse(request.response, tools: true);
          } else if ({8, 10}.contains(server.bodies.length)) {
            writeChatTool(request.response, 0, 'rename_file', {
              'path': 'note.md',
              'new_name': 'renamed.md',
            });
            finishChatSse(request.response, tools: true);
          } else if (server.bodies.length == 12) {
            writeChatTool(request.response, 0, 'delete_file', {
              'path': 'renamed.md',
            });
            finishChatSse(request.response, tools: true);
          } else {
            writeChatDelta(request.response, switch (server.bodies.length) {
              2 => 'Saved two changes.',
              4 => 'Read restored file.',
              9 || 11 => 'Renamed the document.',
              13 => 'Deleted the document.',
              _ => 'Created folder and document.',
            });
            finishChatSse(request.response);
          }
        };
        await tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            credentialVault: vault,
            modelTransport: ModelHttpTransport(clientFactory: server.client),
            documentBackups: Platform.isWindows
                ? null
                : FixtureChatBackups(
                    Directory('${fixture.container.path}/test-runtime'),
                  ),
          ),
        );
      });

      Future<void> until(bool Function() ready) async {
        for (var tries = 0; tries < 90; tries++) {
          await tester.runAsync(() async {
            await tester.pump(const Duration(milliseconds: 50));
            await Future<void>.delayed(const Duration(milliseconds: 35));
          });
          if (ready()) return;
        }
        fail('UI condition was not reached');
      }

      Future<void> tap(Finder finder) async {
        await until(() => finder.evaluate().isNotEmpty);
        await tester.ensureVisible(finder.first);
        await until(() => finder.hitTestable().evaluate().isNotEmpty);
        await tester.runAsync(() => tester.tap(finder.hitTestable().first));
      }

      await tap(find.text('MD'));
      await tap(find.text('note.md'));
      final editor = find.byType(LiveDocumentEditor);
      bool editorShows(String path) =>
          editor.evaluate().length == 1 &&
          tester
                  .widget<LiveDocumentEditor>(editor)
                  .controller
                  .source
                  .session
                  .path ==
              path;
      Future<void> waitForDocument(String path) =>
          until(() => editorShows(path));
      await waitForDocument('note.md');
      expect(
        tester
            .widget<LiveDocumentEditor>(editor)
            .controller
            .source
            .session
            .text,
        'Before\n',
      );
      if (find.text('AI').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('AI'));
      final chatPage = find.byType(ChatPage);
      await until(
        () =>
            chatPage.evaluate().isNotEmpty &&
            tester.widget<ChatPage>(chatPage).enabled,
      );
      expect(
        Theme.of(tester.element(chatPage)).brightness,
        dark ? Brightness.dark : Brightness.light,
      );
      final page = tester.widget<ChatPage>(chatPage);
      await tester.runAsync(() async {
        if (!page.models.isAuthorized(model)) {
          await page.models.loadCredential(model);
        }
        page.session.attach('note.md');
        page.session.attach('second.md');
      });
      final input = find.byKey(const ValueKey('chatInput'));
      await tester.enterText(input, 'Replace both drafts');
      await tester.runAsync(
        () => tester.sendKeyEvent(LogicalKeyboardKey.enter),
      );
      await until(() => page.session.turns.isNotEmpty && !page.session.sending);
      final turn = page.session.turns.single;
      expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
      expect(turn.appliedPaths.toSet(), {'note.md', 'second.md'});
      expect(await tester.runAsync(disk.readAsString), 'After\n');
      expect(await tester.runAsync(other.readAsString), 'Second after\n');
      expect(find.text('Review changes'), findsNothing);
      final prompt = find.text('Replace both drafts');
      await until(() => prompt.hitTestable().evaluate().isNotEmpty);
      await tester.runAsync(
        () => tester.tap(prompt, buttons: kSecondaryMouseButton),
      );
      await tap(find.text('Recall'));
      await until(() => page.session.turns.isEmpty);
      expect(await tester.runAsync(disk.readAsString), 'Before\n');
      expect(await tester.runAsync(other.readAsString), 'Second before\n');
      expect(page.session.draft.text, 'Replace both drafts');
      await tester.runAsync(() async {
        page.session.attach('note.md');
        page.session.draft.text = 'Read the restored note';
        await page.session.send(model, page.responder);
      });
      await until(() => !page.session.sending);
      expect(page.session.turns.single.response, 'Read restored file.');
      final round = (server.bodies.last['messages'] as List)
          .where((item) => item['role'] == 'tool')
          .toList();
      expect(round.single['content'], contains('Before'));
      expect(round.single['content'], isNot(contains('After')));
      await tester.runAsync(() async {
        page.session.chooseFolder('');
        page.session.draft.text = 'Create a folder and a document';
        await page.session.send(model, page.responder);
      });
      await until(() => !page.session.sending);
      final directoryTurn = page.session.turns.last;
      expect(
        directoryTurn.state,
        ChatTurnState.complete,
        reason: '${directoryTurn.error}',
      );
      expect(directoryTurn.appliedPaths.toSet(), {
        'New folder',
        'New folder/generated.md',
      });
      expect(
        await tester.runAsync(child.readAsString),
        'Generated without review.\n',
      );
      if (find.text('MD').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('MD'));
      if (!editorShows('note.md')) await tap(find.text('note.md'));
      await waitForDocument('note.md');
      expect(
        tester
            .widget<LiveDocumentEditor>(editor)
            .controller
            .source
            .session
            .text,
        'Before\n',
      );
      if (find.text('New folder').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('New folder'));
      await tap(find.text('generated.md'));
      await waitForDocument('New folder/generated.md');
      expect(
        tester
            .widget<LiveDocumentEditor>(editor)
            .controller
            .source
            .session
            .text,
        'Generated without review.\n',
      );
      if (find.text('AI').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('AI'));
      await until(() => chatPage.evaluate().isNotEmpty);
      await tester.runAsync(() => page.session.recallTurn(directoryTurn));
      expect(await tester.runAsync(child.exists), isFalse);
      expect(await tester.runAsync(child.parent.exists), isFalse);
      if (find.text('MD').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('MD'));
      if (find.text('note.md').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await until(() => find.text('note.md').evaluate().isNotEmpty);
      expect(find.text('New folder'), findsNothing);
      await tap(find.text('note.md'));
      await waitForDocument('note.md');
      if (find.text('AI').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('AI'));
      await until(() => chatPage.evaluate().isNotEmpty);
      await tester.runAsync(() async {
        page.session.attach('note.md');
        page.session.draft.text = 'Rename the open note';
        await page.session.send(model, page.responder);
      });
      expect(
        page.session.turns.last.state,
        ChatTurnState.complete,
        reason: 'rename: ${page.session.turns.last.error}',
      );
      expect(page.session.references, contains('renamed.md'));
      expect(page.session.references, isNot(contains('note.md')));
      final persistedMove = ChatSession.fromHistoryJson(
        page.session.toHistoryJson(),
      );
      addTearDown(persistedMove.dispose);
      expect(persistedMove.turns.last.pathMoves, [
        (source: 'note.md', destination: 'renamed.md', directory: false),
      ]);
      expect(await tester.runAsync(disk.exists), isFalse);
      expect(await tester.runAsync(renamed.readAsString), 'Before\n');
      if (find.text('MD').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('MD'));
      if (editor.evaluate().isNotEmpty) {
        await waitForDocument('renamed.md');
        expect(
          tester
              .widget<LiveDocumentEditor>(editor)
              .controller
              .source
              .session
              .path,
          'renamed.md',
          reason: 'the existing editor follows the physical move',
        );
      } else {
        await tap(find.text('renamed.md'));
        await waitForDocument('renamed.md');
      }
      if (find.text('AI').evaluate().isEmpty) {
        await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
      }
      await tap(find.text('AI'));
      await until(() => chatPage.evaluate().isNotEmpty);
      expect(
        await tester.runAsync(
          () => page.session.recallTurn(page.session.turns.last),
        ),
        isTrue,
      );
      expect(await tester.runAsync(renamed.exists), isFalse);
      expect(await tester.runAsync(disk.readAsString), 'Before\n');
      expect(page.session.references, contains('note.md'));
      expect(page.session.references, isNot(contains('renamed.md')));
      await tester.runAsync(() async {
        page.session.draft.text = 'Rename the restored note';
        await page.session.send(model, page.responder);
      });
      expect(page.session.turns.last.state, ChatTurnState.complete);
      expect(page.session.references, contains('renamed.md'));
      await tester.runAsync(() async {
        page.session.draft.text = 'Delete the renamed note';
        await page.session.send(model, page.responder);
      });
      expect(
        page.session.turns.last.state,
        ChatTurnState.complete,
        reason: 'delete: ${page.session.turns.last.error}',
      );
      expect(page.session.references, isNot(contains('renamed.md')));
      expect(await tester.runAsync(renamed.exists), isFalse);
      await tester.runAsync(
        () => page.session.recallTurn(page.session.turns.last),
      );
      expect(await tester.runAsync(renamed.readAsString), 'Before\n');
      await tester.runAsync(() => tester.binding.handleRequestAppExit());
      await tester.pumpWidget(const SizedBox.shrink());
      await history.settleWrites(tester);
    });
  }
}
