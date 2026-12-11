import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/widget_chat_history_store.dart';

class _Replies implements ChatResponder {
  int calls = 0;

  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async {
    calls++;
    return ChatReply('Answer to ${request.prompt}');
  }
}

void main() {
  testWidgets('HIST-06 cold drawer, transcript and composer with 600 turns', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final reader = await WidgetChatHistoryStore.forFixture(tester, fixture);
    final model = modelPreset(ModelProvider.deepseek);
    final records = <Map<String, dynamic>>[];
    for (var group = 1; group <= 3; group++) {
      final session = ChatSession(fixture.store.root.absolute.path);
      final replies = _Replies();
      for (var i = 1; i <= 200; i++) {
        session.draft.text = 'Group $group question $i';
        await session.send(model, replies);
      }
      expect(replies.calls, 200);
      records.add(session.toHistoryJson());
      session.dispose();
    }
    await tester.runAsync(() async {
      final writer = ChatHistoryStore(reader.directory);
      await writer.load();
      await writer.save(records);
    });
    final transport = _Replies();
    final app = StarMdApp(
      store: fixture.store,
      chatHistoryStore: reader,
      chatResponder: transport,
    );
    Future<void> settleIo() async {
      await tester.runAsync(() async {
        for (var i = 0; i < 5; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
    }

    await tester.runAsync(() => tester.pumpWidget(app));
    await settleIo();
    await tester.tap(find.text('AI').last);
    await settleIo();
    final watch = Stopwatch()..start();
    await tester.tap(find.byTooltip('Conversation history'));
    await tester.pumpAndSettle();
    final listMs = watch.elapsedMilliseconds;
    final choice = find.descendant(
      of: find.byType(Drawer),
      matching: find.text('Group 2 question 1'),
    );
    expect(choice, findsOneWidget);
    watch.reset();
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    final sessionMs = watch.elapsedMilliseconds;
    final page = tester.widget<ChatPage>(find.byType(ChatPage));
    expect(page.session.turns.length, 200);
    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('Group 2 question 1'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Group 2 question 200'),
      1200,
      scrollable: scrollable,
      maxScrolls: 150,
    );
    await tester.enterText(find.byKey(const ValueKey('chatInput')), 'Next');
    expect(page.session.draft.text, 'Next');
    expect(transport.calls, 0);
    debugPrint(
      'HIST-06 host widget 3 x 200: open drawer ${listMs}ms, '
      'open restored conversation ${sessionMs}ms',
    );
    await tester.pumpWidget(const SizedBox());
    await reader.settleWrites(tester);
  });
}
