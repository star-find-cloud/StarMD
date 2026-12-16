import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/document_audit.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/ai/semantic_audit.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/ui/audit_panel.dart';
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
    if (request.paths.single == 'terms.md') return const ChatReply('');
    if (request.audit?.local == false) {
      final task = request.audit!.semantic!;
      await task.advance(
        (_) async => const ModelTurn(
          '{"start":0,"end":6,"facts":[{}],"pending":[]}',
          inputTokens: 42,
          totalTokens: 60,
        ),
      );
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    if (request.paths.single == 'large.md') {
      throw const AppError(AppErrorCode.aiEditorLimit);
    }
    return const ChatReply('');
  }
}

void main() {
  testWidgets(
    'B5-03 read coverage and provisional summary do not imply a verdict',
    (tester) async {
      final chat = ChatSession('synthetic')
        ..updateIndex(['terms.md'])
        ..attach('terms.md');
      addTearDown(chat.dispose);
      chat.draft.text = 'Check terminology';
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Fixture',
        model: 'fixture',
        endpoint: 'https://example.invalid/v1',
        protocol: ModelProtocol.chatCompletions,
      );
      final task = SemanticAudit(
        'term=alpha\nterm=beta',
        inputLimit: 11,
        estimate: (_) => 1,
      );
      final audit = DocumentAudit(local: false)..semantic = task;
      await task.advance(
        (_) async => const ModelTurn(
          '{"start":0,"end":11,"facts":["term=alpha"],"pending":["Check later terms"]}',
        ),
      );
      await task.advance(
        (_) async => const ModelTurn(
          '{"start":11,"end":20,"facts":["term=beta"],"pending":["Verify beta"],"summary":"More context needed."}',
        ),
      );
      await chat.send(model, _Recorder(), audit: audit);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AuditPanel(turn: chat.turns.single, valid: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Conclusions still need verification'),
        findsOneWidget,
      );
      expect(find.text('Check complete'), findsNothing);
      for (final title in [
        'Semantic check summary',
        'Evidence across sections',
        'New questions (1)',
        'Earlier questions still open (1)',
      ]) {
        final tile = find.text(title);
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
      }
      for (final text in [
        'term=alpha',
        'term=beta',
        'Check later terms',
        'Verify beta',
        'More context needed.',
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.textContaining('Raised in [0, 11)'), findsOneWidget);
      expect(
        find.textContaining('Full text has since been read'),
        findsOneWidget,
      );
      expect(find.textContaining('no verification result'), findsOneWidget);
      expect(find.textContaining('Raised in [11, 20)'), findsOneWidget);
      expect(task.requests, 2);
    },
  );
  testWidgets(
    'B5-03 unsuccessful segment retries the same range with cost warning',
    (tester) async {
      final responder = _Recorder();
      final chat = ChatSession('synthetic')
        ..updateIndex(['a.md'])
        ..attach('a.md');
      addTearDown(chat.dispose);
      chat.draft.text = 'Check consistent terminology';
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Fixture',
        model: 'fixture',
        endpoint: 'https://example.invalid/v1',
        protocol: ModelProtocol.chatCompletions,
      );
      final task = SemanticAudit('source');
      final audit = DocumentAudit(local: false)..semantic = task;
      await chat.send(model, responder, audit: audit);
      final turn = chat.turns.single;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AuditPanel(
                turn: turn,
                valid: true,
                onContinue: () => chat.continueAudit(turn, responder),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Continue to the next section'), findsNothing);
      expect(find.textContaining('42 input and 18 output'), findsOneWidget);
      final retry = find.text('Retry this section · Charges may apply');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(task.nextOffset, 0);
      expect(task.nextEnd, 6);
      expect(task.requests, 2);
      expect(task.inputTokens, 84);
      expect(task.outputTokens, 36);
      expect(task.complete, isFalse);
      expect(chat.turns.single, same(turn));
    },
  );
  testWidgets(
    'B5-04 size rejection preserves only the earlier revoked warning',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final models = _Offline();
      final responder = _Recorder();
      final chat = ChatSession('synthetic')
        ..updateIndex(['a.md', 'large.md'])
        ..attach('a.md');
      addTearDown(chat.dispose);
      addTearDown(models.dispose);
      await chat.send(null, responder, audit: DocumentAudit(local: true));
      chat
        ..detach('a.md')
        ..attach('large.md');
      await chat.send(null, responder, audit: DocumentAudit(local: true));
      expect(chat.turns.last.error, AppErrorCode.aiEditorLimit);
      expect(chat.turns.last.request.audit!.canContinue, isFalse);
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
      await tester.pumpAndSettle();
      final panels = find.byType(AuditPanel);
      expect(panels, findsNWidgets(2));
      final invalid = find.textContaining('Progress is no longer valid');
      expect(
        find.descendant(of: panels.first, matching: invalid),
        findsOneWidget,
      );
      expect(find.descendant(of: panels.last, matching: invalid), findsNothing);
      expect(
        find.textContaining('1 MiB limit for AI processing'),
        findsOneWidget,
      );
      expect(find.text('Check complete'), findsNothing);
      expect(find.text('Continue to the next section'), findsNothing);
      expect(find.text('Local check · 0 model requests'), findsNWidgets(2));
    },
  );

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
        expect(find.textContaining('Git'), findsNothing);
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
