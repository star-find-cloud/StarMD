import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/chat_reply_view.dart';
import 'package:starmd/ui/prototype_widgets.dart';

import 'chat_session_test.dart' show ControlledChatResponder;

class _OfflineModels extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  ModelConfig? get selected => null;

  @override
  ModelConfig? resolve(ModelConfig expected) => null;

  @override
  List<ModelConfig> get availableModels => const [];
}

void main() {
  testWidgets(
    'tail recall waits for restoration and preserves edits made while waiting',
    (tester) async {
      final models = _OfflineModels();
      addTearDown(models.dispose);
      final responder = ControlledChatResponder();
      var restored = Completer<bool>();
      var restores = 0;
      final chat = ChatSession(
        'workspace',
        restoreTurn: (session, turn) async {
          restores++;
          expect(session.turns.single, same(turn));
          expect(turn.messageId, 'message-1');
          return restored.future;
        },
      );
      addTearDown(chat.dispose);
      const prompt = 'Edit a.md and b.md';
      chat.draft.text = prompt;
      final sent = chat.send(modelPreset(ModelProvider.deepseek), responder);
      final token = responder.cancellations.single;
      token.onAdmission!('message-1');
      token.onApplied!('a.md');
      token.onApplied!('b.md');
      responder.responses.single.complete(const ChatReply('Done'));
      await sent;
      chat.draft.text = 'Unsent';
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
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
      await tester.pumpAndSettle();
      final turn = chat.turns.single;
      expect(find.text('Changes applied\na.md\nb.md'), findsOneWidget);
      expect(find.text('View changes'), findsNothing);
      Future<void> recall() async {
        await tester.longPress(find.text(prompt));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Recall'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(chat.turns.single, same(turn));
        expect(chat.canRecall(turn), isFalse);
        expect(find.byTooltip('Cancel request'), findsNothing);
      }

      await recall();
      expect(restores, 1);
      restored.complete(false);
      await tester.pumpAndSettle();
      expect(chat.turns.single, same(turn));
      expect(chat.draft.text, 'Unsent');

      restored = Completer<bool>();
      await recall();
      expect(restores, 2);
      final input = find.byKey(const ValueKey('chatInput'));
      await tester.enterText(input, 'Updated while restoring');
      restored.complete(true);
      await tester.pumpAndSettle();
      expect(chat.turns, isEmpty);
      expect(chat.draft.text, '$prompt\nUpdated while restoring');
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      expect(responder.requests, hasLength(1));
    },
  );

  testWidgets('message actions copy the source and preserve chat history', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const prompt = 'Compare  these lines\n保留空格';
    const reply = '## Summary\n\n**保留空格**';
    const previousDraft = 'Unsent follow-up';
    final model = modelPreset(ModelProvider.deepseek);
    final models = _OfflineModels();
    final responder = ControlledChatResponder();
    final chat = ChatSession('workspace')
      ..updateIndex(['source.md'])
      ..attach('source.md');
    addTearDown(chat.dispose);
    addTearDown(models.dispose);
    chat.draft.text = prompt;
    final sent = chat.send(model, responder);
    responder.responses.single.complete(const ChatReply(reply));
    await sent;
    final turn = chat.turns.single;
    chat.draft.text = previousDraft;

    final copied = <String>[];
    var failCopy = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (failCopy) throw PlatformException(code: 'clipboard-unavailable');
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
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
    await tester.pumpAndSettle();

    final replyBubble = tester.getRect(
      find.ancestor(
        of: find.byType(ChatReplyView),
        matching: find.byType(PrototypePanel),
      ),
    );
    final copyReply = tester.getRect(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Copy reply',
      ),
    );
    expect(copyReply.left, closeTo(replyBubble.left, 1));
    expect(copyReply.top, greaterThanOrEqualTo(replyBubble.bottom));

    Future<void> copy(String tooltip, String feedback) async {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(find.text(feedback), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    }

    await copy('Copy message', 'Copied');
    await copy('Copy reply', 'Copied');
    failCopy = true;
    await copy('Copy message', 'Copy failed. Try again.');
    expect(copied, [prompt, reply]);
    expect(chat.draft.text, previousDraft);
    expect(chat.turns.single, same(turn));

    final edit = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Edit message',
    );
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final composer = tester.widget<TextField>(
      find.byKey(const ValueKey('chatInput')),
    );
    expect(composer.focusNode!.hasFocus, isTrue);
    expect(chat.draft.text, '$prompt\n$previousDraft');
    expect(
      chat.draft.selection,
      TextSelection.collapsed(offset: prompt.length),
    );
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(chat.draft.text, '$prompt\n$previousDraft');
    expect(chat.references, ['source.md']);
    expect(chat.turns.single, same(turn));
    expect(responder.requests, hasLength(1));

    final pending = chat.send(model, responder);
    await tester.pump();
    expect(chat.sending, isTrue);
    expect(edit, findsNWidgets(2));
    for (final button in tester.widgetList<IconButton>(edit)) {
      expect(button.onPressed, isNull);
    }
    responder.responses.last.complete(const ChatReply('Second reply'));
    await pending;
    await tester.pumpAndSettle();
  });
}
