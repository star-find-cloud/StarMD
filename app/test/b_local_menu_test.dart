import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/ui/chat_page.dart';

class _Offline extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  ModelConfig? get selected => null;
  @override
  List<ModelConfig> get availableModels => const [];
}

class _Recorder implements ChatResponder {
  final requests = <ChatRequest>[];
  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async {
    requests.add(request);
    return const ChatReply('');
  }
}

void main() {
  for (final count in [1, 0, 2]) {
    testWidgets('B4-07 empty local menu with $count attachments', (
      tester,
    ) async {
      final models = _Offline();
      final responder = _Recorder();
      final chat = ChatSession('synthetic')..updateIndex(['a.md', 'b.md']);
      addTearDown(chat.dispose);
      addTearDown(models.dispose);
      for (final p in ['a.md', 'b.md'].take(count)) {
        chat.attach(p);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatPage(
              session: chat,
              models: models,
              responder: responder,
              configure: () {},
              switchFolder: (_, {composer}) {},
            ),
          ),
        ),
      );
      Future<void> choose() async {
        await tester.tap(find.byKey(const ValueKey('chatContext')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ListTile>(find.widgetWithText(ListTile, 'Semantic check'))
              .onTap,
          isNull,
        );
        await tester.tap(
          find.text('Local cross-reference check · 0 model requests'),
        );
        await tester.pumpAndSettle();
      }

      await choose();
      expect(responder.requests, isEmpty);
      if (count != 1) {
        expect(
          find.textContaining('Choose one document to check.'),
          findsOneWidget,
        );
        expect(chat.turns, isEmpty);
        return;
      }
      expect(find.text('a.md · Full document'), findsOneWidget);
      expect(find.text('Local check · 0 model requests'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(chat.draft.text, isEmpty);
      expect(chat.turns, isEmpty);
      await choose();
      await tester.tap(find.text('Start check'));
      await tester.pumpAndSettle();
      final request = responder.requests.single;
      expect(request.modelOrNull, isNull);
      expect(request.audit!.local, isTrue);
      expect(request.paths, ['a.md']);
      expect(chat.draft.text, isEmpty);
    });
  }
}
