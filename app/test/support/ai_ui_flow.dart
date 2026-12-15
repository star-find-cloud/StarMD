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
import 'widget_chat_history_store.dart';

void aiUiTests({bool autoSave = true}) {
  testWidgets(
    'TLS SSE tool rounds edit an excerpt and review Git writes in the actual UI',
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
      final suffix = ModelConfig.newId().substring(6, 14);
      final heading = 'Setup-$suffix';
      final old = 'Address-$suffix';
      final next = 'Updated-$suffix';
      final retry = Completer<void>();
      addTearDown(() {
        if (!retry.isCompleted) retry.complete();
      });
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
          utf8.encode(
            'PRIVATE_FILE_SENTINEL\n[Go](#install) [Old](#legacy) [Help][help]\n${'extra text\n' * 6200}\n<a id="install"></a>\n[help]: #install\n## $heading\n$old\n## Other\nUntouched\n',
          ),
        );
        final registry = ModelRegistry(
          PreferencesStore(
            File('${WorkspaceManager(f.store).managed.path}/preferences.json'),
          ),
        );
        await registry.load();
        await registry.setDisplay(autoSave: autoSave);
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
        if (!autoSave || Platform.environment['STARMDS_TEST_DARK'] == '1') {
          await registry.setDisplay(dark: true);
        }
        registry.dispose();
        server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          if (server.bodies.length == 1) {
            writeChatDelta(response, '<｜｜D');
            writeChatDelta(
              response,
              'SML｜｜ calls><｜｜DSML｜｜ invoke name="read_markdown">',
            );
            finishChatSse(response);
            return;
          }
          if (server.bodies.length == 2) await retry.future;
          final input = server.bodies.last['messages'] as List;
          if ((input.last as Map)['role'] == 'tool') {
            writeChatDelta(response, 'The edit is ready for review.');
            finishChatSse(response);
            return;
          }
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
            '![Diagram placeholder](file:///Z:/unopened.png)\n\n',
          );
          writeChatTool(response, 0, 'read_markdown', {'path': 'a.md'});
          writeChatTool(response, 1, 'read_markdown', {'path': 'private.md'});
          writeChatTool(response, 2, 'propose_markdown_edit', {
            'path': 'a.md',
            'edits': [
              {'old_text': '😀 token', 'new_text': '😃 reviewed'},
            ],
          });
          finishChatSse(response, tools: true);
        };
        return (f, server);
      }))!;
      addTearDown(server.close);
      addTearDown(f.dispose);
      final historyStore = await WidgetChatHistoryStore.forFixture(tester, f);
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
        if (!autoSave) name = 'manual-$name';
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
                    chatHistoryStore: historyStore,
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
      await tap('Custom');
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
      expect(find.byType(AlertDialog), findsNothing);
      for (var i = 0; i < 15 && server.bodies.length < 2; i++) {
        await io(() async {});
      }
      expect(chat.turns.last.response, isEmpty);
      expect(find.text('Requesting a corrected tool call…'), findsOneWidget);
      await capture('agent-retry');
      await io(() async => retry.complete());
      for (var i = 0; i < 15 && chat.turns.last.response.isEmpty; i++) {
        await io(() async {});
      }
      expect(chat.turns.last.state, ChatTurnState.pending);
      final markdown = find.byType(MarkdownBody);
      expect(markdown, findsOneWidget);
      final headingWidget = find.descendant(
        of: markdown,
        matching: find.text('Early answer from SSE', findRichText: true),
      );
      expect(headingWidget.hitTestable(), findsOneWidget);
      expect(find.text('## Early answer from SSE'), findsNothing);
      expect(find.text('Receiving response…'), findsOneWidget);
      expect(find.text('View changes'), findsNothing);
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
      expect(server.bodies.length, 3);
      expect(chat.turns.last.response, isNot(contains('DSML')));
      expect(jsonEncode(server.bodies[1]), contains('invalid tool markup'));
      expect(jsonEncode(server.bodies[1]), isNot(contains('DSML')));
      final messages = server.bodies.first['messages'] as List;
      expect(messages.first, {
        'role': 'system',
        'content':
            '${AiRequestService.instructions}\n'
            '${AiRequestService.noFolderInstructions}\n'
            '${AiRequestService.selectionInstructions}',
      });
      final definitions = (server.bodies.first['tools'] as List).map(
        (tool) => tool['function']['name'],
      );
      expect(definitions, [
        'read_markdown',
        'locate_heading',
        'propose_markdown_edit',
      ]);
      final sent = jsonEncode(server.bodies.first);
      expect(sent, contains('allow 😀 token'));
      expect(sent, isNot(contains('PRIVATE_OUTSIDE_SELECTION')));
      expect(sent, isNot(contains('private.md')));
      expect(sent, isNot(contains('PRIVATE_FILE_SENTINEL')));
      final toolResults = (server.bodies.last['messages'] as List)
          .where((message) => message['role'] == 'tool')
          .map((message) => jsonDecode(message['content'] as String) as Map)
          .toList();
      expect(toolResults.map((result) => result['status']), [
        'ok',
        'path_not_authorized',
        'queued_for_review',
      ]);
      expect(toolResults.first['content'], 'allow 😀 token');
      expect(jsonEncode(toolResults), isNot(contains('PRIVATE_')));
      expect(server.authorizations, [
        'Bearer synthetic-ui-only',
        'Bearer synthetic-ui-only',
        'Bearer synthetic-ui-only',
      ]);
      expect(controller.source.session.text, original);
      expect(
        find.textContaining('select it in the editor and reference it again'),
        findsWidgets,
      );
      expect(find.text('Open Git to review and commit'), findsNothing);
      expect(find.text('View changes'), findsOneWidget);
      await click(find.byKey(const ValueKey('review-markdown-a.md')));
      await capture('proposal-diff-narrow');
      await tap('Close for now');
      expect(controller.source.session.text, original);
      await click(find.byKey(const ValueKey('review-markdown-a.md')));
      width.value = 1000;
      await tester.pump();
      await capture('proposal-diff-wide');
      await tap('Apply to draft');
      expect(find.text('Applied to draft'), findsOneWidget);
      expect(find.byKey(const ValueKey('chatInput')), findsOneWidget);
      await tap('MD');
      await tap('a.md');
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
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        await tester.binding.handleRequestAppExit();
        expect((await f.store.resolve('a.md')).readAsStringSync(), original);
      });
      expect(controller.source.session.dirty, true);
      await io(() async {
        expect(controller.input.command(const live.Undo()), true);
        expect(controller.source.session.text, original);
        expect(controller.input.command(const live.Redo()), true);
        expect(controller.source.session.text, expected);
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        await tester.binding.handleRequestAppExit();
        expect(controller.source.session.dirty, isTrue);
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
      await io(() async {
        controller.source.selection = const TextSelection.collapsed(offset: 0);
        expect(
          controller.input.command(const live.InsertText('user-')),
          isTrue,
        );
        final typed = controller.source.session.text;
        expect(typed, isNot(expected));
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        await tester.binding.handleRequestAppExit();
        expect(
          (await f.store.resolve('a.md')).readAsStringSync(),
          autoSave ? typed : expected,
        );
        expect(controller.input.command(const live.Undo()), isTrue);
        expect(controller.source.session.text, expected);
      });
      if (controller.source.session.dirty) await tap('Save');
      await io(tester.pageBack);
      await tap('AI');
      expect(find.text('Open Git to review and commit'), findsNothing);
      expect(find.text('Applied to draft'), findsOneWidget);
      expect(find.textContaining('Ctrl+S'), findsNothing);
      await tap('Git');
      await tap('Init');
      await tap('Confirm');
      await git(['config', 'core.autocrlf', 'false']);
      server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        final input = server.bodies.last['messages'] as List;
        if ((input.last as Map)['role'] == 'tool') {
          writeChatDelta(response, 'Staging and commit are ready for review.');
          finishChatSse(response);
        } else {
          writeChatTool(response, 0, 'git_status', {});
          writeChatTool(response, 1, 'git_diff', {});
          writeChatTool(response, 2, 'git_stage', {'path': 'private.md'});
          writeChatTool(response, 3, 'git_stage', {'path': 'a.md'});
          writeChatTool(response, 4, 'git_commit', {
            'message': 'Reviewed AI proposal',
          });
          finishChatSse(response, tools: true);
        }
      };
      await tap('AI');
      expect(find.text('Open Git to review and commit'), findsNothing);
      await tap('Git');
      await tap('AI');
      // Applying the edit overlaps the excerpt. Choosing the existing
      // reference again must not silently expand it to the whole file.
      expect(chat.invalidReferences, contains('a.md'));
      await click(find.byTooltip('Attachments and context'));
      await tap('Choose Markdown document');
      await click(find.widgetWithText(ListTile, 'a.md'));
      expect(chat.invalidReferences, contains('a.md'));
      await click(find.byTooltip('Remove reference a.md'));
      await click(find.byTooltip('Attachments and context'));
      await tap('Choose Markdown document');
      await click(find.widgetWithText(ListTile, 'a.md'));
      expect(chat.selectionFor('a.md'), isNull);
      expect(chat.invalidReferences, isEmpty);
      await click(find.byTooltip('Attachments and context'));
      await click(
        find.widgetWithText(
          CheckboxListTile,
          'Include Git status and diffs for attached whole files only',
        ),
      );
      expect(
        find.byTooltip('Attachments and context · Git enabled'),
        findsOneWidget,
      );
      await type(
        find.byKey(const ValueKey('chatInput')),
        'Stage and commit the saved changes',
      );
      await click(find.byKey(const ValueKey('chatSend')));
      for (var i = 0; i < 15 && chat.sending; i++) {
        await io(() async {});
      }
      expect(chat.turns.last.state, ChatTurnState.complete);
      expect(chat.turns.last.reply!.gitProposals, hasLength(2));
      final gitToolResults = (server.bodies.last['messages'] as List)
          .where((message) => message['role'] == 'tool')
          .map((message) => jsonDecode(message['content'] as String) as Map)
          .toList();
      expect(gitToolResults.map((result) => result['status']), [
        'ok',
        'ok',
        'path_not_authorized',
        'queued_for_review',
        'queued_for_review',
      ]);
      expect(gitToolResults.first['unstaged'], ['a.md']);
      expect(
        jsonEncode(gitToolResults),
        isNot(contains('PRIVATE_FILE_SENTINEL')),
      );
      expect(await git(['diff', '--cached', '--name-only']), isEmpty);
      await tap('Review staging a.md');
      await tap('Cancel');
      expect(await git(['diff', '--cached', '--name-only']), isEmpty);
      await tap('Review staging a.md');
      await capture('git-stage-review');
      await tap('Confirm');
      expect(await git(['diff', '--cached', '--name-only']), 'a.md\n');
      await git(['add', '--', 'private.md']);
      await tap('Review local commit');
      expect(
        find.text(
          'The index includes files outside this request. Review them in the Git tab.',
        ),
        findsOneWidget,
      );
      await git(['rm', '--cached', '--', 'private.md']);
      await tap('Review local commit');
      await capture('git-commit-review');
      await tap('Confirm');
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await type(fields.at(0), 'Synthetic');
      await type(fields.at(1), 'test@example.invalid');
      expect(find.text('Reviewed AI proposal'), findsWidgets);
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
      final beforeAudit = server.bodies.length;
      await click(find.byTooltip('Remove reference a.md'));
      await click(find.byTooltip('Attachments and context · Git enabled'));
      await tap('Choose Markdown document');
      await click(find.widgetWithText(ListTile, 'private.md'));
      await type(find.byKey(const ValueKey('chatInput')), '检查交叉引用，范围是全文');
      await click(find.byKey(const ValueKey('chatSend')));
      expect(find.text('Local check · 0 model requests'), findsWidgets);
      await tap('Start check');
      for (var i = 0; i < 15 && chat.sending; i++) {
        await io(() async {});
      }
      final audit = chat.turns.last.request.audit!;
      expect(audit.complete, isFalse);
      expect(audit.references!.coveredUnits, 65536);
      await capture('audit-first');
      await tap('Continue to the next section');
      for (var i = 0; i < 15 && chat.sending; i++) {
        await io(() async {});
      }
      expect(audit.complete, isTrue);
      expect(audit.references!.findings.map((f) => f.status.name), [
        'resolved',
        'missing',
        'resolved',
      ]);
      expect(server.bodies, hasLength(beforeAudit));
      expect(find.text('Check complete'), findsOneWidget);
      final attachments = find.byKey(const ValueKey('chatContext'));
      final badge = find.descendant(
        of: attachments,
        matching: find.byType(Badge),
      );
      final label = find.descendant(
        of: attachments,
        matching: find.text('Choose a workspace or document'),
      );
      expect(tester.getRect(badge).right, lessThan(tester.getRect(label).left));
      await capture('audit-done');
      String? readSection;
      Object? proposalStatus;
      // Drive the real protocol from returned offsets rather than preset positions.
      server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        final input = server.bodies.last['messages'] as List;
        final last = input.last as Map;
        final result = last['role'] == 'tool'
            ? jsonDecode(last['content'] as String) as Map
            : null;
        if (result == null) {
          writeChatTool(response, 0, 'locate_heading', {
            'path': 'private.md',
            'title': heading,
          });
        } else if (result['candidates'] case final List candidates) {
          final section = candidates.single as Map;
          writeChatTool(response, 0, 'read_markdown', {
            'path': 'private.md',
            'offset': section['start_offset_utf16'],
            'end_offset': section['end_offset_utf16'],
          });
        } else if (result['content'] case final String body) {
          readSection = body;
          writeChatTool(response, 0, 'propose_markdown_edit', {
            'path': 'private.md',
            'edits': [
              {'old_text': old, 'new_text': next},
            ],
          });
        } else {
          proposalStatus = result['status'];
          writeChatDelta(response, 'A change is ready.');
          finishChatSse(response);
          return;
        }
        finishChatSse(response, tools: true);
      };
      await type(
        find.byKey(const ValueKey('chatInput')),
        'In $heading replace $old with $next',
      );
      await click(find.byKey(const ValueKey('chatSend')));
      for (var i = 0; i < 20 && chat.sending; i++) {
        await io(() async {});
      }
      expect(
        chat.turns.last.state,
        ChatTurnState.complete,
        reason: chat.turns.last.error.toString(),
      );
      final proposal = chat.turns.last.reply!.proposals.single;
      final disk = await tester.runAsync(
        () async => (await f.store.resolve('private.md')).readAsString(),
      );
      expect(proposal.result, disk!.replaceFirst(old, next));
      expect(readSection, contains(old));
      expect(readSection, isNot(contains('Untouched')));
      expect(proposalStatus, 'queued_for_review');
      expect(server.bodies.length, beforeAudit + 4);
      await click(find.byKey(const ValueKey('review-markdown-private.md')));
      await tap('Close for now');
      await click(find.byTooltip('Remove reference private.md'));
      expect(
        find.textContaining('The authorization or scope changed'),
        findsWidgets,
      );
      expect(proposal.applied, isFalse);
      await capture('audit-revoked');
      expect(tester.takeException(), isNull);
      await io(() => tester.pumpWidget(const SizedBox()));
      await historyStore.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
