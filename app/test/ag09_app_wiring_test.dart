import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/ui/ai_review_dialogs.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/widget_chat_history_store.dart';

class _TwoPatchTransport extends ModelHttpTransport {
  _TwoPatchTransport(this.firstPath, this.secondPath);
  final String firstPath, secondPath;
  var calls = 0;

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
    if (calls == 1) {
      final requests = [
        ModelToolCall(
          'p1',
          'propose_markdown_edit',
          jsonEncode({
            'path': firstPath,
            'edits': [
              {'old_text': 'OLD_FIRST_RULE', 'new_text': 'NEW_FIRST_RULE'},
            ],
          }),
        ),
        ModelToolCall(
          'p2',
          'propose_markdown_edit',
          jsonEncode({
            'path': secondPath,
            'edits': [
              {'old_text': 'OLD_SECOND_RULE', 'new_text': 'NEW_SECOND_RULE'},
            ],
          }),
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
    return const ModelTurn('已生成两份修改建议，等待审阅。');
  }
}

void main() {
  testWidgets(
    'AG09 StarMdApp wires pending proposal restart recovery, batch review dialog, and live zero-misalignment selection sync',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const mapPath = 'map.md';
      const enemyPath = 'enemy.md';
      const mapOriginal = '# Map\nSECRET_MAP_BODY\nOLD_FIRST_RULE\nFooter\n';
      const enemyOriginal = '# Enemy\nSECRET_ENEMY_BODY\nOLD_SECOND_RULE\n';

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() async {
        await fixture.store.import(mapPath, utf8.encode(mapOriginal));
        await fixture.store.import(enemyPath, utf8.encode(enemyOriginal));
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
        );
        await registry.load();
        await registry.addPreset(ModelProvider.deepseek);
        await registry.setDisplay(language: 'zh', autoSave: true, dark: false);
        registry.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 55));
          await tester.pump(const Duration(milliseconds: 220));
        });
      }

      Future<void> until(bool Function() ok, String label) async {
        for (var i = 0; i < 90; i++) {
          await settle();
          if (ok()) return;
        }
        fail(label);
      }

      Future<void> tap(Finder finder) async {
        await until(
          () => finder.evaluate().isNotEmpty,
          'Missing target widget',
        );
        await tester.ensureVisible(finder.first);
        await settle();
        await tester.runAsync(
          () => tester.tapAt(tester.getCenter(finder.first)),
        );
        await settle();
      }

      Future<void> inChat() async {
        if (find.byType(ChatPage).evaluate().isNotEmpty) return;
        if (find.text('AI').evaluate().isEmpty) {
          await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
        }
        await tap(find.text('AI'));
      }

      late WidgetChatHistoryStore historyStore;
      Future<void> mount(ModelHttpTransport transport) async {
        historyStore = await WidgetChatHistoryStore.forFixture(tester, fixture);
        await tester.runAsync(() async {
          await tester.pumpWidget(
            StarMdApp(
              store: fixture.store,
              chatHistoryStore: historyStore,
              modelTransport: transport,
            ),
          );
        });
        await inChat();
        await until(() => find.byType(ChatPage).evaluate().isNotEmpty, 'AI');
        final page = tester.widget<ChatPage>(find.byType(ChatPage));
        await tester.runAsync(() async {
          await page.models.authorize(
            page.models.selected!,
            'synthetic-ag09-key',
            remember: false,
          );
        });
        await settle();
      }

      Future<void> unmount() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await historyStore.settleWrites(tester);
      }

      ChatPage page() => tester.widget<ChatPage>(find.byType(ChatPage));

      // --- Part 1: Batch review button in real ChatPage + restart recovery ---
      final transport1 = _TwoPatchTransport(mapPath, enemyPath);
      await mount(transport1);
      page().switchFolder('');
      await until(
        () => page().session.folder == '' && page().enabled,
        'folder ready',
      );
      page().session.draft.text = '更新地图和敌怪规则';
      await settle();
      await tap(find.byKey(const ValueKey('chatSend')));
      await until(
        () => page().session.turns.isNotEmpty && !page().session.sending,
        'proposals created',
      );

      // Batch review button appears alongside per-file review buttons.
      expect(find.byKey(const ValueKey('review-batch-1')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('review-markdown-$mapPath')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('review-markdown-$enemyPath')),
        findsOneWidget,
      );

      // Exit WITHOUT reviewing either proposal -> verify history.json keeps HIST-04
      // receipt-only invariant while PendingProposalStore persists sidecar state.
      await tester.runAsync(() => tester.binding.handleRequestAppExit());
      await unmount();

      final historyFile = File(
        p.join(historyStore.directory.path, 'history.json'),
      );
      final historyRaw = await tester.runAsync(historyFile.readAsString);
      expect(historyRaw, isNot(contains('SECRET_MAP_BODY')));
      expect(historyRaw, isNot(contains('NEW_FIRST_RULE')));

      // Externally modify enemy.md before restart; leave map.md untouched.
      await tester.runAsync(() async {
        await (await fixture.store.resolve(enemyPath))
            .writeAsString('# Enemy\nEXTERNALLY_MODIFIED\n', flush: true);
      });

      // Boot fresh StarMdApp (simulated restart).
      final transport2 = _TwoPatchTransport(mapPath, enemyPath);
      await mount(transport2);
      await until(
        () =>
            page().session.turns.isNotEmpty &&
            page().session.turns.single.hasRestoredProposals,
        'restored untouched proposal in StarMdApp',
      );

      // Untouched map.md is restored as an active reviewable button;
      // modified enemy.md safely remains an inert receipt.
      final mapCard = find.byKey(const ValueKey('review-markdown-$mapPath'));
      expect(mapCard, findsOneWidget);
      expect(tester.widget<TextButton>(mapCard).onPressed, isNotNull);
      expect(
        find.byKey(const ValueKey('review-markdown-$enemyPath')),
        findsNothing,
      );
      expect(find.textContaining('退出时待审阅'), findsOneWidget);
      expect(find.textContaining(enemyPath), findsWidgets);

      // Apply the restored proposal through real AiPatchReviewDialog!
      await tap(mapCard);
      await until(
        () => find.byType(AiPatchReviewDialog).evaluate().length == 1,
        'single review dialog for restored proposal',
      );
      await tap(find.text('应用到草稿'));
      await until(
        () => find.byType(AiPatchReviewDialog).evaluate().isEmpty,
        'restored proposal applied',
      );
      await inChat();
      expect(
        page().session.turns.single.reviewableProposals.single.applied,
        isTrue,
      );
      expect(
        page()
            .session
            .turns
            .single
            .reviewableProposals
            .single
            .snapshot
            .controller
            .source
            .session
            .text,
        contains('NEW_FIRST_RULE'),
      );

      // --- Part 2: Real batch patch review dialog in StarMdApp ---
      // Restore enemy.md original content and start a new turn with 2 proposals.
      await tester.runAsync(() async {
        await (await fixture.store.resolve(mapPath))
            .writeAsString(mapOriginal, flush: true);
        await (await fixture.store.resolve(enemyPath))
            .writeAsString(enemyOriginal, flush: true);
      });
      await unmount();

      final fixture2 = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture2.dispose);
      await tester.runAsync(() async {
        await fixture2.store.import(mapPath, utf8.encode(mapOriginal));
        await fixture2.store.import(enemyPath, utf8.encode(enemyOriginal));
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture2.store).managed.path}/preferences.json',
            ),
          ),
        );
        await registry.load();
        await registry.addPreset(ModelProvider.deepseek);
        await registry.setDisplay(language: 'zh', autoSave: true, dark: false);
        registry.dispose();
      });

      final batchTransport = _TwoPatchTransport(mapPath, enemyPath);
      final historyStore2 = await WidgetChatHistoryStore.forFixture(
        tester,
        fixture2,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          StarMdApp(
            store: fixture2.store,
            chatHistoryStore: historyStore2,
            modelTransport: batchTransport,
          ),
        );
      });
      await inChat();
      await until(() => find.byType(ChatPage).evaluate().isNotEmpty, 'AI 2');
      await tester.runAsync(() async {
        await page().models.authorize(
          page().models.selected!,
          'synthetic-batch-key',
          remember: false,
        );
      });
      page().switchFolder('');
      await until(
        () => page().session.folder == '' && page().enabled,
        'folder ready 2',
      );
      page().session.draft.text = '批量修改两份文件';
      await settle();
      await tap(find.byKey(const ValueKey('chatSend')));
      await until(
        () => page().session.turns.isNotEmpty && !page().session.sending,
        'batch proposals created',
      );

      final turn2 = page().session.turns.single;
      final mapSession =
          turn2.reply!.proposals.first.snapshot.controller.source.session;
      final enemySession =
          turn2.reply!.proposals.last.snapshot.controller.source.session;

      // Open real AiBatchPatchReviewDialog from ChatPage, uncheck map.md, apply enemy.md!
      await tap(find.byKey(const ValueKey('review-batch-1')));
      await until(
        () => find.byType(AiBatchPatchReviewDialog).evaluate().length == 1,
        'batch review dialog opened',
      );
      await tap(
        find.descendant(
          of: find.byType(AiBatchPatchReviewDialog),
          matching: find.text(mapPath),
        ),
      );
      await tap(find.text('应用所选'));
      await until(
        () => find.byType(AiBatchPatchReviewDialog).evaluate().isEmpty,
        'batch review applied',
      );
      expect(mapSession.text, mapOriginal);
      expect(enemySession.text, contains('NEW_SECOND_RULE'));
      expect(turn2.reply!.proposals[0].pending, isTrue);
      expect(turn2.reply!.proposals[1].applied, isTrue);

      // --- Part 3: Live DocumentSession edit sync in StarMdApp ---
      final targetStart = mapSession.text.indexOf('OLD_FIRST_RULE');
      final targetEnd = targetStart + 'OLD_FIRST_RULE'.length;
      page().session.attachSelection(
        mapPath,
        AiSelection(
          targetStart,
          targetEnd,
          mapSession.revision,
          mapSession.text,
        ),
      );
      await settle();

      // Disjoint edit before selection shifts offsets accurately.
      final shifted = mapSession.text.replaceFirst('# Map', '# Updated Map');
      await tester.runAsync(() async => mapSession.edit(shifted));
      await settle();
      final tracked = page().session.selectionFor(mapPath);
      expect(tracked, isNotNull);
      expect(
        mapSession.text.substring(tracked!.start, tracked.end),
        'OLD_FIRST_RULE',
      );

      // Deleting the selected rule immediately expires authorization,
      // and pasting the exact text back NEVER restores it.
      final deleted = mapSession.text.replaceFirst('OLD_FIRST_RULE', '');
      await tester.runAsync(() async => mapSession.edit(deleted));
      await settle();
      expect(page().session.selectionFor(mapPath), isNull);
      expect(page().session.invalidReferences, contains(mapPath));

      await tester.runAsync(() async => mapSession.edit(shifted));
      await settle();
      expect(page().session.selectionFor(mapPath), isNull);
      expect(page().session.invalidReferences, contains(mapPath));

      await tester.runAsync(() => tester.binding.handleRequestAppExit());
      await tester.pumpWidget(const SizedBox.shrink());
      await historyStore2.settleWrites(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
  );
}
