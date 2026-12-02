import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';

import '../model_http_transport_test.dart' show RealModelHttpOverrides;
import 'isolated_workspace.dart';
import 'model_server.dart';

void aiUiTests() {
  testWidgets(
    'TLS request review, live SSE reply, excerpt proposal, and explicit save and Git commit',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final previous = HttpOverrides.current;
      HttpOverrides.global = RealModelHttpOverrides();
      addTearDown(() => HttpOverrides.global = previous);
      final finishReply = Completer<void>();
      final (f, server) = (await tester.runAsync(() async {
        final f = await IsolatedWorkspace.create();
        final server = await ModelServer.create();
        await f.store.import('a.md', [
          239,
          187,
          191,
          ...utf8.encode('allow 😀 token\r\nPRIVATE_OUTSIDE_SELECTION  \n'),
        ]);
        await f.store.import(
          'private.md',
          utf8.encode('PRIVATE_FILE_SENTINEL'),
        );
        final registry = ModelRegistry(
          PreferencesStore(
            File('${WorkspaceManager(f.store).managed.path}/preferences.json'),
          ),
        );
        await registry.load();
        await registry.put(
          ModelConfig(
            id: ModelConfig.newId(),
            provider: ModelProvider.custom,
            name: 'Synthetic TLS',
            model: 'synthetic',
            endpoint: server.endpoint,
            protocol: ModelProtocol.chatCompletions,
          ),
        );
        registry.dispose();
        server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          writeChatDelta(response, '## Early answer from SSE\n\n');
          writeChatDelta(
            response,
            '- **Highlighted** action with `git status`\n',
          );
          await response.flush();
          await finishReply.future;
          writeChatDelta(
            response,
            '\n| Step | State |\n| --- | --- |\n| Review | Ready |\n\n'
            '```sh\ngit status\n```\n\n'
            '![Diagram placeholder](file:///Z:/unopened.png)\n\n'
            '```starmd-edit\n${jsonEncode({
              'version': 1,
              'edits': [
                {'path': 'a.md', 'old_text': '😀 token', 'new_text': '😃 reviewed'},
              ],
            })}\n```',
          );
          finishChatSse(response);
        };
        return (f, server);
      }))!;
      addTearDown(server.close);
      addTearDown(f.dispose);
      addTearDown(() {
        if (!finishReply.isCompleted) finishReply.complete();
      });
      final width = ValueNotifier<double>(390);
      addTearDown(width.dispose);
      final captureKey = GlobalKey();
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 240));
          await tester.pump(const Duration(milliseconds: 350));
          await Future<void>.delayed(const Duration(milliseconds: 140));
        });
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) async {
        expect(finder, findsOneWidget);
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await io(() => tester.tap(finder));
      }

      Future<void> tap(String text) async {
        debugPrint('AI UI: $text');
        expect(
          find.text(text),
          findsWidgets,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((w) => w.data)
              .join(' | '),
        );
        await click(find.text(text).last);
      }

      Future<void> type(Finder finder, String text) async {
        await click(finder);
        await tester.enterText(finder, text);
        await tester.pump();
      }

      Future<void> capture(String name) async {
        final evidence = Platform.environment['STARMDS_EVIDENCE'];
        if (evidence == null) return;
        await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$evidence/$name.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      Future<String> git(List<String> args) async =>
          (await tester.runAsync(() async {
            final result = await Process.run('git', [
              '-C',
              f.store.root.path,
              ...args,
            ], stdoutEncoding: utf8);
            expect(result.exitCode, 0);
            return result.stdout as String;
          }))!;
      await io(
        () => tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: ValueListenableBuilder<double>(
              valueListenable: width,
              builder: (_, w, _) => Center(
                child: SizedBox(
                  width: w,
                  child: StarMdApp(
                    store: f.store,
                    modelTransport: ModelHttpTransport(
                      clientFactory: server.client,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tap('Me');
      await tap('LLM model management');
      await tap('Authorization');
      await type(
        find.byKey(const ValueKey('modelApiKey')),
        'synthetic-ui-only',
      );
      await tap('Confirm');
      await io(tester.pageBack);
      await tap('MD');
      await tap('a.md');
      final controller = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller;
      final original = controller.source.session.text;
      controller.source.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 14,
      );
      await tester.pump();
      await tap('Reference selection in AI');
      final chat = tester.widget<ChatPage>(find.byType(ChatPage)).session;
      expect(chat.selectionFor('a.md'), isNotNull);
      await type(
        find.byKey(const ValueKey('chatInput')),
        'Review this selected phrase',
      );
      await click(find.byKey(const ValueKey('chatSend')));
      expect(find.text('Review request content'), findsOneWidget);
      expect(server.bodies, isEmpty);
      await tap('Cancel');
      expect(chat.turns.last.state, ChatTurnState.cancelled);
      expect(server.bodies, isEmpty);
      await tap('Retry this request');
      await capture('send-review-narrow');
      await tap('Send this content');
      for (var i = 0; i < 15 && chat.turns.last.response.isEmpty; i++) {
        await io(() async {});
      }
      expect(chat.turns.last.state, ChatTurnState.pending);
      final markdown = find.byType(MarkdownBody);
      expect(markdown, findsOneWidget);
      final heading = find.descendant(
        of: markdown,
        matching: find.text('Early answer from SSE', findRichText: true),
      );
      expect(heading.hitTestable(), findsOneWidget);
      expect(find.text('## Early answer from SSE'), findsNothing);
      expect(find.text('Receiving response…'), findsOneWidget);
      expect(find.text('Review proposed Diff'), findsNothing);
      await capture('live-sse-reply');
      await io(() async => finishReply.complete());
      for (var i = 0; i < 15 && chat.sending; i++) {
        await io(() async {});
      }
      expect(chat.turns.last.state, ChatTurnState.complete);
      expect(
        find.descendant(of: markdown, matching: find.byType(Table)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: markdown,
          matching: find.text('Diagram placeholder'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: markdown, matching: find.byType(Image)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: markdown,
          matching: find.text('git status', findRichText: true),
        ),
        findsOneWidget,
      );
      await capture('markdown-reply');
      expect(server.bodies.length, 1);
      final messages = server.bodies.single['messages'] as List;
      expect(messages.first, {
        'role': 'system',
        'content': AiRequestService.instructions,
      });
      final sent = jsonEncode(server.bodies.single);
      expect(sent, contains('allow 😀 token'));
      expect(sent, isNot(contains('PRIVATE_OUTSIDE_SELECTION')));
      expect(sent, isNot(contains('private.md')));
      expect(sent, isNot(contains('PRIVATE_FILE_SENTINEL')));
      expect(server.authorizations, ['Bearer synthetic-ui-only']);
      expect(controller.source.session.text, original);
      await tap('Review proposed Diff');
      await capture('proposal-diff-narrow');
      await tap('Cancel');
      expect(controller.source.session.text, original);
      await tap('Review proposed Diff');
      width.value = 1000;
      await tester.pump();
      await capture('proposal-diff-wide');
      await tap('Apply to draft');
      expect(
        identical(
          tester
              .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
              .controller,
          controller,
        ),
        true,
      );
      final expected = original.replaceFirst('😀 token', '😃 reviewed');
      expect(controller.source.session.text, expected);
      expect(controller.source.session.dirty, true);
      await io(() async {
        expect(controller.input.command(const live.Undo()), true);
        expect(controller.source.session.text, original);
        expect(controller.input.command(const live.Redo()), true);
        expect(controller.source.session.text, expected);
      });
      expect(
        await tester.runAsync(
          () async => (await f.store.resolve('a.md')).readAsBytes(),
        ),
        [239, 187, 191, ...utf8.encode(original)],
      );
      await tap('Save');
      expect(
        await tester.runAsync(
          () async => (await f.store.resolve('a.md')).readAsBytes(),
        ),
        [239, 187, 191, ...utf8.encode(expected)],
      );
      await io(tester.pageBack);
      await tap('AI');
      await tap('Open Git to review and commit');
      await tap('Init');
      await tap('Confirm');
      await git(['config', 'core.autocrlf', 'false']);
      await tap('Add');
      await click(
        find.descendant(
          of: find.byKey(const ValueKey('unstaged:a.md')),
          matching: find.byType(TextButton),
        ),
      );
      expect(await git(['diff', '--cached', '--name-only']), 'a.md\n');
      await io(tester.pageBack);
      await tap('Commit');
      await type(find.byType(TextField).at(0), 'Synthetic');
      await type(find.byType(TextField).at(1), 'test@example.invalid');
      await type(find.byType(TextField).at(2), 'Reviewed AI proposal');
      await tap('Confirm');
      final objectBytes = await tester.runAsync(
        () async =>
            (await Process.run('git', [
                  '-C',
                  f.store.root.path,
                  'show',
                  'HEAD:a.md',
                ], stdoutEncoding: null)).stdout
                as List<int>,
      );
      expect(objectBytes, [239, 187, 191, ...utf8.encode(expected)]);
      expect(await git(['status', '--porcelain=v1']), '?? private.md\n');
      expect(await git(['rev-list', '--count', 'HEAD']), '1\n');
      await git(['fsck', '--full']);
      expect(tester.takeException(), isNull);
      await io(() => tester.pumpWidget(const SizedBox()));
    },
  );
}
