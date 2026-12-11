import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'chat_session_test.dart' show ControlledChatResponder;
import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const path = 'map.md', original = 'forest lake moon';
  late IsolatedWorkspace fixture;
  late LiveDocumentController editor;
  late AiDocumentSnapshot snapshot;
  late AiRequestService service;
  late ModelRegistry models;
  late Future<LiveDocumentController> Function(String) resolve;
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    await fixture.store.import(path, utf8.encode(original));
    editor = await LiveDocumentController.create(
      SourceTextController(await fixture.store.open(path)),
    );
    snapshot = await AiDocumentSnapshot.capture(fixture.store, editor, null);
    models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/prefs.json')),
    );
    resolve = (_) async => editor;
    service = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (p) => resolve(p),
    );
  });
  tearDown(() async {
    final source = editor.source;
    editor.dispose();
    source.dispose();
    source.session.dispose();
    models.dispose();
    await fixture.dispose();
  });
  Map<String, String> edit(String before, String after) => {
    'path': path,
    'old_text': before,
    'new_text': after,
  };
  AiEditProposal propose(List<Map<String, String>> edits) =>
      AiEditProposal.validateEdits(edits, [snapshot]).single;

  test('AND-AI-05 exact edits coalesce and incompatible overlaps leave the existing review intact', () {
    final forest = edit('forest', 'grove'), lake = edit('lake', 'pond');
    final reviews = <AiEditProposal>[];
    expect(propose([forest, forest]).queueInto(reviews), true);
    expect(propose([forest]).queueInto(reviews), false);
    expect(propose([forest, lake]).queueInto(reviews), true);
    expect(reviews.single.result, 'grove pond moon');
    expect(
      () =>
          propose([edit('moon', 'sun'), edit('lake', 'sea')])
              .queueInto(reviews),
      throwsA(isA<AppError>()),
    );
    expect(reviews.single.result, 'grove pond moon');
    expect(
      () => propose([forest, edit('fore', 'new')]),
      throwsA(isA<AppError>()),
    );
  });

  test('AND-AI-05 rejecting during asynchronous validation prevents the draft write', () async {
    final review = propose([edit('lake', 'pond')]);
    final waiting = Completer<void>(), release = Completer<void>();
    resolve = (_) async {
      waiting.complete();
      await release.future;
      return editor;
    };
    final applied = service.apply(review, fixture.store.root.path);
    await waiting.future;
    expect(review.reject(), true);
    expect(review.reject(), false);
    final failed = expectLater(
      applied,
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.aiContextChanged,
        ),
      ),
    );
    release.complete();
    await failed;
    expect(review.rejected, true);
    expect(editor.source.session.text, original);
    expect(await (await fixture.store.resolve(path)).readAsString(), original);
  });

  test(
    'AND-AI-05 two queued confirmations change the draft only once',
    () async {
      final review = propose([edit('lake', 'pond')]);
      final revision = editor.source.session.revision;
      final first = service.apply(review, fixture.store.root.path);
      final duplicate = expectLater(
        service.apply(review, fixture.store.root.path),
        throwsA(isA<AppError>()),
      );
      await Future.wait([first, duplicate]);
      expect(review.applied, true);
      expect(review.reject(), false);
      expect(editor.source.session.revision, revision + 1);
      expect(editor.source.session.text, 'forest pond moon');
      expect(
        await (await fixture.store.resolve(path)).readAsString(),
        original,
      );
    },
  );

  test(
    'AND-AI-05 rejected receipts stay read-only and v1 applied flags migrate',
    () async {
      final review = propose([edit('lake', 'pond')]);
      final chat = ChatSession(fixture.store.root.path)..draft.text = '设计';
      addTearDown(chat.dispose);
      final responder = ControlledChatResponder();
      final sent = chat.send(modelPreset(ModelProvider.deepseek), responder);
      responder.responses.single.complete(AiChatReply('可审阅', [review], null));
      await sent;
      expect(review.reject(), true);
      final record =
          jsonDecode(jsonEncode(chat.toHistoryJson())) as Map<String, dynamic>;
      expect(record['version'], 2);
      final receipt =
          record['turns'][0]['proposals'][0] as Map<String, dynamic>;
      expect(receipt['state'], 'rejected');
      final restored = ChatSession.fromHistoryJson(record);
      expect(restored.turns.single.historyProposals.single.rejected, true);
      expect(restored.turns.single.reply, null);
      restored.dispose();
      receipt['state'] = 'future_state';
      expect(() => ChatSession.fromHistoryJson(record), throwsFormatException);
      record['version'] = 1;
      receipt.remove('state');
      for (final applied in [false, true]) {
        receipt['applied'] = applied;
        final old = ChatSession.fromHistoryJson(record);
        final display = old.turns.single.historyProposals.single;
        expect(display.applied, applied);
        expect(display.rejected, false);
        expect(old.toHistoryJson()['version'], 2);
        old.dispose();
      }
    },
  );
}
