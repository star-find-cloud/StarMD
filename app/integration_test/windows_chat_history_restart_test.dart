import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/ui/chat_page.dart';

import '../test/support/isolated_workspace.dart';

const _first = 'Synthetic first question',
    _second = 'Synthetic second question';
const _draft = 'Unsent synthetic draft',
    _pending = 'Interrupted synthetic request';
const _partial = 'Synthetic partial response', _source = 'doc/design.md';

class _Offline implements ChatResponder {
  _Offline(this.store);
  final DocumentStore store;
  var calls = 0;
  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) emit,
  ) async {
    calls++;
    if (request.prompt == _pending) {
      emit(_partial);
      return Completer<ChatReply>().future;
    }
    if (request.prompt == _second) {
      final controller = await LiveDocumentController.create(
        SourceTextController(await store.open(_source)),
      );
      final snapshot = await AiDocumentSnapshot.capture(
        store,
        controller,
        null,
      );
      return AiChatReply('Synthetic proposed edit', [
        AiEditProposal(snapshot, [const AiReplacement(0, 4, 'BASE', 'NEXT')]),
      ], null);
    }
    return ChatReply('Answer to ${request.prompt}');
  }
}

/// Run in a separate Windows Debug checkout with STARMDS_HISTORY_RESTART
/// pointing to an empty evidence directory under the system temp folder.
/// In phase write, verify the ready.json PID belongs to that checkout's Debug
/// executable before terminating it. Phase read checks crash recovery, changes
/// the draft and runs the regular exit handler. Phase read-clean reopens it.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'HIST-01/03/04 persisted conversation after Windows process termination',
    (tester) async {
      expect(Platform.isWindows, isTrue);
      final evidence = Directory(
        Platform.environment['STARMDS_HISTORY_RESTART']!,
      );
      final phase = Platform.environment['STARMDS_HISTORY_PHASE'];
      expect(phase, anyOf('write', 'read', 'read-clean'));
      expect(
        p.isWithin(Directory.systemTemp.absolute.path, evidence.absolute.path),
        isTrue,
      );
      final target = File(p.join(evidence.path, 'target.txt'));
      late IsolatedWorkspace fixture;
      if (phase == 'write') {
        fixture = await IsolatedWorkspace.create();
        await fixture.store.createDirectory('doc');
        await fixture.store.import(
          _source,
          utf8.encode('BASE synthetic original'),
        );
        await target.writeAsString(fixture.store.root.path, flush: true);
      } else {
        fixture = await IsolatedWorkspace.resume(await target.readAsString());
        await (await fixture.store.resolve(_source))
            .writeAsString('Externally replaced after interruption');
      }
      final offline = _Offline(fixture.store);
      final private = Directory(p.join(fixture.container.path, 'chat-history'));
      await tester.pumpWidget(
        StarMdApp(
          store: fixture.store,
          chatResponder: offline,
          chatHistoryStore: ChatHistoryStore(private),
        ),
      );
      Future<void> until(bool Function() found) async {
        for (var i = 0; i < 160; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (found()) return;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        fail(
          'Timed out waiting for UI. Text: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
        );
      }

      Future<void> click(Finder finder) async {
        await until(() => finder.evaluate().isNotEmpty);
        await tester.ensureVisible(finder.first);
        await tester.tap(finder.first);
        await tester.pump(const Duration(milliseconds: 350));
      }

      await click(find.text('AI').last);
      final chatPage = find.byType(ChatPage);
      await until(() => chatPage.evaluate().isNotEmpty);
      ChatPage page() => tester.widget<ChatPage>(chatPage);
      Future<void> send(String prompt) async {
        page().session.draft.text = prompt;
        await tester.pump();
        final sendButton = find.byKey(const ValueKey('chatSend'));
        await until(
          () => tester.widget<IconButton>(sendButton).onPressed != null,
        );
        await click(sendButton);
        await until(
          () =>
              page().session.turns.isNotEmpty &&
              page().session.turns.last.request.prompt == prompt &&
              (prompt == _pending
                  ? page().session.turns.last.response == _partial
                  : !page().session.sending),
        );
      }

      if (phase == 'write') {
        final models = page().models;
        await models.addPreset(ModelProvider.deepseek);
        await models.authorize(
          models.selected!,
          'synthetic-only',
          remember: false,
        );
        await tester.pump();
        page().switchFolder('doc');
        await until(() => page().session.folder == 'doc');
        await send(_first);
        await send(_second);
        final saved = page().session;
        expect(saved.turns[1].reply!.proposals, hasLength(1));
        page().session.draft.text = _draft;
        await tester.pump();
        await click(
          find.byWidgetPredicate(
            (w) =>
                w is Tooltip &&
                ['Conversation history', '历史会话'].contains(w.message),
          ),
        );
        await click(
          find.descendant(
            of: find.byType(Drawer),
            matching: find.byWidgetPredicate(
              (w) => w is Text && ['New conversation', '新建会话'].contains(w.data),
            ),
          ),
        );
        await until(() => !identical(page().session, saved));
        await send(_pending);
        List<Map<String, dynamic>> records = [];
        for (var i = 0; i < 60; i++) {
          records = await ChatHistoryStore(private).load();
          if (records.length == 2 &&
              records.any((r) => r['draft'] == _draft) &&
              records.any(
                (r) => (r['turns'] as List).any(
                  (t) => t['response'] == _partial && t['state'] == 'pending',
                ),
              )) {
            break;
          }
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(records, hasLength(2));
        expect(records.any((r) => r['draft'] == _draft), isTrue);
        expect(
          records.any(
            (r) => (r['turns'] as List).any(
              (t) => t['state'] == 'pending' && t['response'] == _partial,
            ),
          ),
          isTrue,
        );
        expect(offline.calls, 3);
        await File(p.join(evidence.path, 'ready.json')).writeAsString(
          jsonEncode({
            'pid': pid,
            'workspace': fixture.store.root.path,
            'complete': 2,
            'pending': 1,
            'calls': offline.calls,
          }),
          flush: true,
        );
        await Future<void>.delayed(const Duration(minutes: 2));
        fail('Expected harness to terminate this isolated pending process.');
      }
      Future<void> openChat(String title) async {
        await click(
          find.byWidgetPredicate(
            (w) =>
                w is Tooltip &&
                ['Conversation history', '历史会话'].contains(w.message),
          ),
        );
        await click(
          find.descendant(of: find.byType(Drawer), matching: find.text(title)),
        );
        await until(
          () =>
              page().session.turns.isNotEmpty &&
              page().session.turns.first.request.prompt == title,
        );
      }

      await openChat(_pending);
      final interrupted = page().session.turns.single;
      expect(interrupted.state, ChatTurnState.interrupted);
      expect(interrupted.response, _partial);
      await until(
        () => find
            .byWidgetPredicate(
              (w) =>
                  w is Text &&
                  (w.data?.contains('Interrupted. Any text shown') == true ||
                      w.data?.contains('回复已中断') == true),
            )
            .evaluate()
            .isNotEmpty,
      );
      await openChat(_first);
      final restored = page().session;
      expect(restored.turns.map((t) => t.request.prompt), [_first, _second]);
      expect(restored.turns.map((t) => t.response), [
        'Answer to $_first',
        'Synthetic proposed edit',
      ]);
      expect(
        restored.turns.every((t) => t.displayModelApiId == 'deepseek-flash'),
        isTrue,
      );
      expect(restored.folder, 'doc');
      const cleanDraft = 'Draft saved by the regular exit handler';
      expect(restored.draft.text, phase == 'read-clean' ? cleanDraft : _draft);
      final receipt = restored.turns[1].historyProposals.single;
      expect(receipt.path, _source);
      expect(receipt.applied, isFalse);
      expect(restored.turns[1].reply, isNull);
      expect(
        (await fixture.store.open(_source)).text,
        'Externally replaced after interruption',
      );
      expect(offline.calls, 0);
      final ready = jsonDecode(
        await File(p.join(evidence.path, 'ready.json')).readAsString(),
      );
      expect(ready['pid'], isNot(pid));
      if (phase == 'read') {
        restored.draft.text = cleanDraft;
        expect(
          (await WidgetsBinding.instance.handleRequestAppExit()).name,
          'exit',
        );
        expect(
          (await ChatHistoryStore(
            private,
          ).load()).any((r) => r['draft'] == cleanDraft),
          isTrue,
        );
      } else {
        final normalExit = jsonDecode(
          await File(p.join(evidence.path, 'verified.json')).readAsString(),
        );
        expect(normalExit['pid'], isNot(pid));
      }
      await File(
        p.join(
          evidence.path,
          phase == 'read' ? 'verified.json' : 'verified-clean.json',
        ),
      ).writeAsString(
        jsonEncode({
          'pid': pid,
          'complete': 2,
          'interrupted': 1,
          'preservedPartial': true,
          'preservedDraft': true,
          'folder': 'doc',
          'model': 'deepseek-flash',
          'pendingReceipt': true,
          'sourceUntouched': true,
          'recoveryCalls': offline.calls,
          'exitHandlerFlush': phase == 'read',
        }),
        flush: true,
      );
    },
  );
}
