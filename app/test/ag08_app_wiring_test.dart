import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/widget_chat_history_store.dart';

class _SemanticTransport extends ModelHttpTransport {
  final packets = <Map<String, dynamic>>[];

  @override
  Future<ModelTurn> sendTurn({
    String? effort,
    ChatGptEvidence? evidence,
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    int? outputTokens,
  }) async {
    cancellation.check();
    final wire = ModelHttpTransport.wirePayload(model, messages, tools, effort);
    final user = (wire['messages'] as List).singleWhere(
      (m) => m['role'] == 'user',
    ) as Map;
    final content = user['content'] as String;
    const marker = '\n\nAuthorized data:\n';
    final packet = jsonDecode(
      content.substring(content.indexOf(marker) + marker.length),
    ) as Map<String, dynamic>;
    packets.add(packet);
    final last = packet['final'] as bool;
    return ModelTurn(
      jsonEncode({
        'start': packet['start'],
        'end': packet['end'],
        'facts': ['verified-${packet['start']}-${packet['end']}'],
        'pending': const <String>[],
        'resolved': const <String>[],
        if (last) 'summary': 'All sections checked through ${packet['end']}',
      }),
      inputTokens: 900,
      totalTokens: 1100,
    );
  }
}

void main() {
  testWidgets(
    'AG08 StarMdApp persists semantic audit checkpoints across restart and supports auto-continue UI',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const path = 'manual.md';
      final body = List.generate(
        260,
        (i) => 'Section $i: ${'alpha beta gamma delta ' * 4}',
      ).join('\n');
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      late ModelConfig config;
      await tester.runAsync(() async {
        await fixture.store.import(path, utf8.encode(body));
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
        );
        await registry.load();
        config = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Audit Model',
          model: 'audit-4k',
          endpoint: 'https://api.example.invalid/v1',
          protocol: ModelProtocol.chatCompletions,
          contextTokens: 4096,
        );
        await registry.put(config);
        await registry.setDisplay(language: 'zh', autoSave: true, dark: false);
        registry.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump(const Duration(milliseconds: 200));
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
        await until(() => finder.evaluate().isNotEmpty, 'Missing $finder');
        await tester.ensureVisible(finder.first);
        await settle();
        await tester.runAsync(
          () => tester.tapAt(tester.getCenter(finder.first)),
        );
        await settle();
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
        await tap(find.text('AI').last);
        await until(() => find.byType(ChatPage).evaluate().isNotEmpty, 'AI');
        final page = tester.widget<ChatPage>(find.byType(ChatPage));
        await tester.runAsync(() async {
          await page.models.authorize(
            page.models.selected!,
            'synthetic-audit-key',
            remember: false,
          );
        });
        await settle();
      }

      Future<void> unmount() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await historyStore.settleWrites(tester);
      }

      // 1) First app session: run step 1 through the real ChatPage UI.
      final firstTransport = _SemanticTransport();
      await mount(firstTransport);
      final firstPage = tester.widget<ChatPage>(find.byType(ChatPage));
      firstPage.session
        ..attach(path)
        ..draft.text = '核查全部章节';
      await settle();

      await tap(find.byIcon(Icons.add).first);
      await tap(find.text('语义核查'));
      expect(
        find.byKey(const ValueKey('audit-auto-continue-checkbox')),
        findsOneWidget,
      );
      expect(find.textContaining('按文档指纹保存断点'), findsOneWidget);
      await tap(find.text('开始核查'));

      await until(
        () => firstTransport.packets.length == 1 && !firstPage.session.sending,
        'first semantic audit segment',
      );
      final firstEnd = firstTransport.packets.single['end'] as int;
      expect(firstTransport.packets.single['start'], 0);
      expect(firstEnd, lessThan(body.length));
      // AuditPanel exposes the opt-in auto-continue button for remaining segments.
      expect(
        find.byKey(const ValueKey('audit-auto-continue-btn')),
        findsOneWidget,
      );

      final checkpointDir = Directory(
        p.join(
          WorkspaceManager(fixture.store).managed.path,
          'audit-checkpoints',
        ),
      );
      final savedCheckpoints = await tester.runAsync(
        () async => checkpointDir.existsSync()
            ? checkpointDir
                  .listSync()
                  .whereType<File>()
                  .where((f) => f.path.endsWith('.json'))
                  .toList()
            : <File>[],
      );
      expect(savedCheckpoints, isNotEmpty);

      // Simulate real app restart.
      await unmount();

      // 2) Second app session: start semantic audit with auto-continue checked;
      //    real StarMdApp wires AuditCheckpointStore so it resumes at firstEnd
      //    and finishes all remaining segments in one action.
      final secondTransport = _SemanticTransport();
      await mount(secondTransport);
      final secondPage = tester.widget<ChatPage>(find.byType(ChatPage));
      secondPage.session
        ..attach(path)
        ..draft.text = '核查全部章节';
      await settle();

      await tap(find.byIcon(Icons.add).first);
      await tap(find.text('语义核查'));
      await tap(find.byKey(const ValueKey('audit-auto-continue-checkbox')));
      await tap(find.text('开始核查'));

      await until(
        () =>
            secondPage.session.turns.isNotEmpty &&
            secondPage.session.turns.last.request.audit?.complete == true &&
            !secondPage.session.sending,
        'resumed auto-continue audit completion',
      );
      expect(secondTransport.packets, isNotEmpty);
      expect(secondTransport.packets.first['start'], firstEnd);
      expect(secondTransport.packets.last['final'], isTrue);
      expect(
        secondPage.session.turns.last.request.audit!.semantic!.summary,
        'All sections checked through ${body.length}',
      );
      await tap(find.text('语义核查汇总'));
      expect(
        find.textContaining('All sections checked through ${body.length}'),
        findsOneWidget,
      );
      final remainingCheckpoints = await tester.runAsync(
        () async => checkpointDir.existsSync()
            ? checkpointDir
                  .listSync()
                  .whereType<File>()
                  .where((f) => f.path.endsWith('.json'))
                  .toList()
            : <File>[],
      );
      expect(remainingCheckpoints, isEmpty);

      // 3) Start fresh single-step audit and click AuditPanel's auto-continue button.
      final thirdTransport = _SemanticTransport();
      await unmount();
      await mount(thirdTransport);
      final thirdPage = tester.widget<ChatPage>(find.byType(ChatPage));
      thirdPage.session
        ..attach(path)
        ..draft.text = '从面板自动推进剩余段';
      await settle();

      await tap(find.byIcon(Icons.add).first);
      await tap(find.text('语义核查'));
      await tap(find.text('开始核查'));
      await until(
        () => thirdTransport.packets.length == 1 && !thirdPage.session.sending,
        'single step before panel auto-continue',
      );
      await tap(find.byKey(const ValueKey('audit-auto-continue-btn')));
      await until(
        () =>
            thirdPage.session.turns.last.request.audit?.complete == true &&
            !thirdPage.session.sending,
        'panel auto-continue completion',
      );
      expect(thirdTransport.packets.length, greaterThanOrEqualTo(2));
      expect(thirdTransport.packets.last['final'], isTrue);

      await unmount();
    },
  );
}
