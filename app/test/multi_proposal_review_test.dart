import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/ui/ai_review_dialogs.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/chat_scroll_view.dart';

import 'support/isolated_workspace.dart';
import 'support/widget_chat_history_store.dart';

class _Proposals extends ModelHttpTransport {
  _Proposals(this.map, this.enemy);
  final String map, enemy;
  final statuses = <String>[];
  final timeout = Completer<void>();
  Object? reviews;
  late String requestBeforeTools;
  var reads = <Map<String, dynamic>>[];
  var calls = 0;
  final longChange = List.generate(70, (i) => '地图设计增补 第${i + 1}行').join('\n');

  @override
  Future<ModelTurn> sendTurn({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    ChatGptEvidence? evidence,
    String? effort,
    int? outputTokens,
  }) async {
    calls++;
    if (messages.last['role'] == 'user') {
      requestBeforeTools = jsonEncode(messages);
      final manifest = jsonDecode(
        (messages.last['content'] as String)
            .split('Authorized context (JSON data):\n')
            .last,
      );
      expect(manifest['workspace_folder']['path'], 'doc/设计文档');
      expect(manifest['workspace_folder']['files'], containsAll([map, enemy]));
      expect(model.model, 'deepseek-flash');
      reviews = manifest['recent_reviews'];
      final requests = [
        if (calls == 1)
          for (final (id, path, before, after) in [
            ('map', map, '旧地图规则', longChange),
            ('enemy', enemy, '旧敌怪规则', '幽狼新规则'),
            ('map-duplicate', map, '旧地图规则', longChange),
          ])
            ModelToolCall(
              id,
              'propose_markdown_edit',
              jsonEncode({
                'path': path,
                'edits': [
                  {'old_text': before, 'new_text': after},
                ],
              }),
            )
        else
          for (final (i, path) in [map, enemy].indexed)
            ModelToolCall(
              'read$i',
              'read_markdown',
              jsonEncode({'path': path}),
            ),
      ];
      return ModelTurn(
        '',
        calls: requests,
        continuation: [
          {
            'role': 'assistant',
            'content': null,
            'tool_calls': [for (final call in requests) call.chatItem],
          },
        ],
      );
    }
    final results = [
      for (final item in messages.where((m) => m['role'] == 'tool'))
        jsonDecode(item['content'] as String) as Map<String, dynamic>,
    ];
    if (calls == 2) {
      statuses.addAll(results.map((item) => item['status'] as String));
      return const ModelTurn('已准备地图与敌怪的两份修改。\n请选择：\n1. 确认保存\n2. 暂不保存');
    }
    reads = results;
    if (!timeout.isCompleted) {
      await timeout.future;
      throw const AppError(AppErrorCode.modelTimeout);
    }
    return ModelTurn(
      [
        for (final doc in reads)
          '${(doc['content'] as String).trim()}${doc['source'] == 'unsaved_draft' ? '（草稿）' : ''}',
      ].join('\n\n'),
    );
  }
}

void multiProposalTests() {
  for (final applyFirst in [false, true]) {
    testWidgets('AND-AI-05 390px two patches, apply first $applyFirst', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      const folder = 'doc/设计文档';
      final map = applyFirst ? '$folder/地图.md' : '$folder/地图/条目.md';
      final enemy = applyFirst ? '$folder/敌怪.md' : '$folder/敌怪/条目.md';
      final originals = {map: '# 地图\n旧地图规则\n', enemy: '# 敌怪\n旧敌怪规则\n'};
      final transport = _Proposals(map, enemy);
      final captureKey = GlobalKey();
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final repository = RepositoryService(fixture.store);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('doc');
        await fixture.store.createDirectory(folder);
        if (!applyFirst) {
          await fixture.store.createDirectory('$folder/地图');
          await fixture.store.createDirectory('$folder/敌怪');
        }
        await repository.execute(RepositoryCommand.init);
        for (final entry in originals.entries) {
          await fixture.store.import(entry.key, utf8.encode(entry.value));
          await repository.execute(RepositoryCommand.stage, path: entry.key);
        }
        await repository.execute(
          RepositoryCommand.commit,
          name: 'Synthetic',
          email: 'synthetic@example.invalid',
          message: 'Synthetic baseline',
        );
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
        );
        await registry.load();
        await registry.addPreset(ModelProvider.deepseek);
        await registry.setDisplay(
          language: 'zh',
          autoSave: true,
          dark: applyFirst,
        );
        registry.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 65));
          await tester.pump(const Duration(milliseconds: 250));
        });
      }

      Future<void> until(bool Function() ok, String label) async {
        for (var i = 0; i < 90; i++) {
          await settle();
          if (ok()) return;
        }
        fail(
          '$label; ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).whereType<String>().take(30).join(" | ")}',
        );
      }

      Future<void> tap(Finder finder, {bool twice = false}) async {
        await until(() => finder.evaluate().isNotEmpty, 'Missing $finder');
        await tester.ensureVisible(finder.first);
        await settle();
        final point = tester.getCenter(finder.first);
        await tester.runAsync(() async {
          await tester.tapAt(point);
          if (twice) await tester.tapAt(point);
        });
        await settle();
      }

      late WidgetChatHistoryStore historyStore;
      Future<void> mount() async {
        historyStore = await WidgetChatHistoryStore.forFixture(tester, fixture);
        await tester.runAsync(() async {
          await tester.pumpWidget(
            Center(
              child: SizedBox(
                width: 390,
                height: 800,
                child: RepaintBoundary(
                  key: captureKey,
                  child: StarMdApp(
                    store: fixture.store,
                    chatHistoryStore: historyStore,
                    modelTransport: transport,
                  ),
                ),
              ),
            ),
          );
        });
        await tap(find.text('AI').last);
        await until(
          () => find.byType(ChatPage).evaluate().isNotEmpty,
          'AI page',
        );
      }

      Future<void> unmount() async {
        await tester.pumpWidget(const SizedBox());
        await historyStore.settleWrites(tester);
      }

      Future<void> capture(String name) async {
        final evidence =
            Platform.environment['STARMDS_PATCH_EVIDENCE'] ??
            Platform.environment['STARMDS_EVIDENCE'];
        if (evidence == null) return;
        await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('$evidence/${applyFirst ? "dark" : "light"}-$name.png')
                .writeAsBytes(png!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      ChatPage page() => tester.widget<ChatPage>(find.byType(ChatPage));
      void expectDiscussion() {
        expect(
          find.byKey(const ValueKey('chatInput')).hitTestable(),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chatChoiceSubmit')), findsNothing);
        expect(find.byKey(const ValueKey('chatChoice-0')), findsNothing);
        expect(find.text('打开 Git 审阅并提交'), findsNothing);
        expect(find.textContaining('未检查更新'), findsNothing);
        expect(find.textContaining('当前目录中没有 Git 仓库'), findsNothing);
        expect(find.textContaining('Ctrl+S'), findsNothing);
      }

      await mount();
      await tester.runAsync(() async {
        await page().models.authorize(
          page().models.selected!,
          'synthetic-offline',
          remember: false,
        );
        page().switchFolder(folder);
      });
      await until(
        () => page().session.folder == folder && page().enabled,
        'Ready folder',
      );
      final chat = page().session;
      final input = find.byKey(const ValueKey('chatInput'));
      final send = find.byKey(const ValueKey('chatSend'));
      Future<void> sendDraft() async {
        await until(
          () => tester.widget<IconButton>(send).onPressed != null,
          'Send enabled',
        );
        await tap(send);
      }

      chat.draft.text = '分别调整地图和敌怪设计';
      await sendDraft();
      await until(
        () => page().session.turns.isNotEmpty && !page().session.sending,
        'Tool turn complete',
      );
      expect(
        tester.getSize(find.byType(ChatPage)).width,
        lessThanOrEqualTo(390),
      );
      final turn = page().session.turns.single;
      expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
      expect(transport.calls, 2);
      final patches = turn.reply!.proposals;
      expect(patches.map((v) => v.snapshot.path), [map, enemy]);
      expect(transport.statuses, [
        'queued_for_review',
        'queued_for_review',
        'proposal_already_queued',
      ]);
      final mapDraft = patches.first.snapshot.controller.source.session;
      final enemyDraft = patches.last.snapshot.controller.source.session;
      final mapRev = mapDraft.revision, enemyRev = enemyDraft.revision;
      final initial = (await tester.runAsync(
        () => repository.execute(RepositoryCommand.status),
      ))!;
      Future<void> filesIntact() async {
        await tester.runAsync(() async {
          for (final entry in originals.entries) {
            expect(
              await (await fixture.store.resolve(entry.key)).readAsBytes(),
              utf8.encode(entry.value),
            );
          }
          final status = await repository.execute(RepositoryCommand.status);
          expect(status.headOid, initial.headOid);
          expect(status.staged, isEmpty);
          expect(status.unstaged, isEmpty);
        });
      }

      Finder card(String path) => find.byKey(ValueKey('review-markdown-$path'));
      expectDiscussion();
      for (final path in [map, enemy]) {
        expect(
          find.descendant(
            of: card(path),
            matching: find.text(path.split('/').last),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card(path), matching: find.text('查看修改')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card(path), matching: find.text(path)),
          findsOneWidget,
          reason:
              'Full relative path must identify this proposal before opening.',
        );
      }
      await capture('targets');
      Future<void> open(String path, {bool twice = false}) async {
        await tap(card(path), twice: twice);
        final dialog = find.byType(AiPatchReviewDialog);
        await until(() => dialog.evaluate().length == 1, 'One review dialog');
        expect(
          find.descendant(of: dialog, matching: find.text(path)),
          findsOneWidget,
        );
        final diff = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: dialog,
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.data)
            .whereType<String>()
            .join('\n');
        expect(diff, contains(path == map ? '- 旧地图规则' : '- 旧敌怪规则'));
        expect(diff, contains(path == map ? '+ 地图设计增补 第70行' : '+ 幽狼新规则'));
        expect(find.text('驳回此修改').hitTestable(), findsOneWidget);
      }

      await open(map, twice: true);
      await capture('long-diff');
      await tap(find.text('暂时关闭'));
      await until(
        () => find.byType(AiPatchReviewDialog).evaluate().isEmpty,
        'Closed review',
      );
      expect(mapDraft.text, originals[map]);
      expect(enemyDraft.text, originals[enemy]);

      void expectContext({required bool pending}) {
        expect(transport.reviews, [
          {
            'turn': 1,
            'status': pending
                ? '$map: edit proposed, $enemy: edit proposed'
                : '$map: edit rejected, $enemy: edit applied to draft',
          },
        ]);
        expect(
          transport.reads.map(
            (doc) =>
                (doc['path'], doc['content'], doc['source'], doc['version']),
          ),
          [
            for (final draft in [mapDraft, enemyDraft])
              (
                draft.path,
                draft.text,
                draft.dirty ? 'unsaved_draft' : 'saved_file',
                draft.revision,
              ),
          ],
        );
      }

      const followUp = '地图和敌怪现在分别是什么规则？';
      const nextDraft = '继续讨论地图和敌怪，请再核对当前正文。';
      await tester.enterText(input, followUp);
      await sendDraft();
      await until(() => transport.reads.isNotEmpty, 'Pending proposal reads');
      await tester.enterText(input, nextDraft);
      transport.timeout.complete();
      await until(() => !chat.sending, 'Timed out follow-up');
      final failed = chat.turns.last;
      expect(failed.error, AppErrorCode.modelTimeout);
      expect(failed.reply, isNull);
      expect(chat.draft.text, nextDraft);
      expect(turn.reviewableProposals, patches);
      expect(patches.every((patch) => patch.pending), isTrue);
      expect(mapDraft.text, originals[map]);
      expect(enemyDraft.text, originals[enemy]);
      expectContext(pending: true);
      expectDiscussion();
      final retry = find.text('重试此请求');
      expect(retry, findsOneWidget);
      await capture('timeout');
      await filesIntact();

      for (final apply in [applyFirst, !applyFirst]) {
        final path = apply ? enemy : map;
        await open(path);
        await tap(find.text(apply ? '应用到草稿' : '驳回此修改'), twice: true);
        await until(
          () => find.byType(AiPatchReviewDialog).evaluate().isEmpty,
          'Reviewed patch',
        );
        expectDiscussion();
        expect(
          find.descendant(
            of: card(path),
            matching: find.text(apply ? '已应用到草稿' : '已驳回'),
          ),
          findsOneWidget,
        );
        expect(mapDraft.text, originals[map]);
        expect(mapDraft.revision, mapRev);
        final changedEnemy = apply || applyFirst;
        expect(
          enemyDraft.text,
          changedEnemy
              ? originals[enemy]!.replaceFirst('旧敌怪规则', '幽狼新规则')
              : originals[enemy],
        );
        expect(enemyDraft.revision, enemyRev + (changedEnemy ? 1 : 0));
        final button = tester.widget<TextButton>(card(path));
        expect(button.onPressed, isNull);
        await filesIntact();
      }
      await capture('resolved');
      await until(
        () => tester.widget<IconButton>(send).onPressed != null,
        'Follow-up enabled',
      );
      await tap(find.text('MD').last);
      await tap(find.text('AI').last);
      expectDiscussion();
      expect(page().session.draft.text, nextDraft);
      expect(tester.widget<TextButton>(card(map)).onPressed, isNull);
      expect(
        find.descendant(of: card(map), matching: find.textContaining('已驳回')),
        findsOneWidget,
      );
      await tap(retry);
      await until(() => chat.turns.length == 3 && !chat.sending, 'Retry');
      final retried = chat.turns.last;
      expect(retried.request.submissionId, same(failed.request.submissionId));
      expect(retried.request.prompt, followUp);
      expect(
        retried.state,
        ChatTurnState.complete,
        reason: retried.error?.name,
      );
      expect(retried.reply!.proposals, isEmpty);
      expect(retried.response, contains('幽狼新规则（草稿）'));
      expect(retried.response, contains('旧地图规则'));
      expect(chat.draft.text, nextDraft);
      expect(retry, findsNothing);
      expect(mapDraft.revision, mapRev);
      expect(enemyDraft.revision, enemyRev + 1);
      expect(enemyDraft.dirty, isTrue);
      expectContext(pending: false);
      expectDiscussion();
      await capture('draft-reply');
      await filesIntact();

      final editor = patches.last.snapshot.controller.input;
      await tester.runAsync(() async {
        expect(editor.command(const live.Undo()), isTrue);
      });
      expect(enemyDraft.text, originals[enemy]);
      expect(enemyDraft.dirty, isFalse);
      await sendDraft();
      await until(() => chat.turns.length == 4 && !chat.sending, 'After undo');
      final afterUndo = chat.turns.last;
      expect(
        afterUndo.state,
        ChatTurnState.complete,
        reason: afterUndo.error?.name,
      );
      expect(afterUndo.reply!.proposals, isEmpty);
      expect(transport.requestBeforeTools, isNot(contains('幽狼新规则')));
      expect(afterUndo.response, contains('旧敌怪规则'));
      expect(afterUndo.response, isNot(contains('幽狼新规则')));
      expectContext(pending: false);
      expectDiscussion();
      await capture('undo-reply');
      await filesIntact();

      // Restore the reviewed, unsaved draft for the original restart check.
      await tester.runAsync(() async {
        expect(editor.command(const live.Redo()), isTrue);
        expect(enemyDraft.dirty, isTrue);
        await tester.binding.handleRequestAppExit();
      });
      await unmount();
      await mount();
      await until(
        () => page().session.turns.isNotEmpty,
        'Restored conversation',
      );
      final restoredTurns = page().session.turns;
      expect(restoredTurns, hasLength(4));
      final restored = restoredTurns.first;
      expect(restored.reply, isNull);
      expect(restored.historyProposals.map((p) => p.path), [map, enemy]);
      expect(restoredTurns.skip(1).expand((t) => t.historyProposals), isEmpty);
      tester
          .widget<ChatScrollView>(find.byType(ChatScrollView))
          .controller
          .jumpTo(0);
      await settle();
      expect(find.textContaining('已驳回 · $map'), findsOneWidget);
      expect(find.textContaining('已应用到草稿 · $enemy'), findsOneWidget);
      expectDiscussion();
      expect(find.textContaining('退出时待审阅'), findsNothing);
      expect(find.byType(AiPatchReviewDialog), findsNothing);
      expect(transport.calls, 8);
      await filesIntact();
      await unmount();
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }
}

void main() => multiProposalTests();
