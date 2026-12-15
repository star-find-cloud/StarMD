import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'chat_session_test.dart' show ControlledChatResponder;
import 'support/isolated_workspace.dart';

class _Authorized extends ControlledChatResponder
    implements ChatHistoryAuthorization, ChatAuthorization {
  String identity = 'opaque-account-one';
  int epoch = 3;
  @override
  String historyIdentityFor(ModelConfig _) => identity;
  @override
  int epochFor(ModelConfig _) => epoch;
}

class _HistoryTransport extends ModelHttpTransport {
  List<Map<String, Object?>> sent = [];
  @override
  Future<ModelTurn> sendTurn({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    String? effort,
    ChatGptEvidence? evidence,
    int? outputTokens,
  }) async {
    sent = messages;
    return const ModelTurn('ok');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final model = modelPreset(ModelProvider.deepseek);
  ChatSession restore(ChatSession chat) => ChatSession.fromHistoryJson(
    jsonDecode(jsonEncode(chat.toHistoryJson())) as Map<String, dynamic>,
  );
  test(
    'known directory moves preserve only the original grant across restarts',
    () async {
      final service = _Authorized();
      final live = ChatSession('workspace')
        ..updateIndex(['doc/old/a.md', 'doc/index.md'])
        ..chooseFolder('doc')
        ..attach('doc/old/a.md');
      addTearDown(live.dispose);
      live.draft.text = '回答用中文';
      final sent = live.send(model, service);
      service.responses.single.complete(const ChatReply('好的'));
      await sent;
      live.renameDirectory('doc/old', 'doc/archive');
      expect(service.requests.single.paths, ['doc/old/a.md']);
      final restored = restore(live)
        ..updateIndex(['doc/archive/a.md', 'doc/index.md']);
      addTearDown(restored.dispose);
      List<ChatMessage> history(ChatSession chat) {
        chat.draft.text = '继续';
        return chat
            .prepareRequest(model, historyIdentity: service.identity)
            .history;
      }

      expect(history(restored), hasLength(2));
      restored.renameDirectory('doc/archive', 'doc/new');
      final again = restore(restored)
        ..updateIndex(['doc/index.md', 'doc/new/a.md']);
      addTearDown(again.dispose);
      expect(again.references, ['doc/new/a.md']);
      expect(history(again), hasLength(2));
      again.updateIndex([
        'doc/index.md',
        'doc/new/a.md',
        'doc/new/unrelated.md',
      ]);
      expect(history(again), isEmpty);
      again.detach('doc/new/a.md');
      again.updateIndex(['doc/index.md', 'doc/new/a.md']);
      again.attach('doc/new/a.md');
      expect(history(again), isEmpty);
    },
  );
  test('HIST-01/02 round trips drafts and revalidates folder, model and durable account', () async {
    final live = ChatSession('workspace')
      ..updateIndex(['doc/a.md'])
      ..chooseFolder('doc');
    addTearDown(live.dispose);
    final service = _Authorized();
    for (final prompt in ['回答用中文', '待办 A：检查链接']) {
      live.draft.text = prompt;
      final sent = live.send(model, service);
      service.responses.last.complete(const ChatReply('已记录'));
      await sent;
    }
    live.draft.text = '未发送草稿';
    final chat = restore(live)..updateIndex(['doc/a.md']);
    addTearDown(chat.dispose);
    expect(chat.historyId, live.historyId);
    expect(chat.folder, 'doc');
    expect(chat.draft.text, '未发送草稿');
    expect(chat.restoredModelId, model.id);
    expect(chat.turns.map((t) => t.displayModelName), [model.name, model.name]);
    expect(chat.turns.map((t) => t.request.prompt), ['回答用中文', '待办 A：检查链接']);
    expect(chat.turns.map((t) => t.response), ['已记录', '已记录']);
    expect(
      chat
          .prepareRequest(model, epoch: 9, historyIdentity: 'other-account')
          .history,
      isEmpty,
    );
    expect(
      chat
          .prepareRequest(
            modelPreset(ModelProvider.deepseek),
            epoch: 9,
            historyIdentity: service.identity,
          )
          .history,
      isEmpty,
    );
    chat.updateIndex(['doc/a.md', 'doc/new.md']);
    expect(
      chat
          .prepareRequest(model, epoch: 9, historyIdentity: service.identity)
          .history,
      isEmpty,
    );
    chat.updateIndex(['doc/a.md']);
    service.epoch = 9;
    expect(service.requests.length, 2);
    final sent = chat.send(model, service);
    expect(service.requests.last.history.map((m) => m.text), [
      '回答用中文',
      '已记录',
      '待办 A：检查链接',
      '已记录',
    ]);
    service.responses.last.complete(const ChatReply('继续'));
    await sent;
    expect(restore(chat).turns.length, 3);
  });

  test('HIST-03 pending saves as inert interrupted text and excludes previous grants', () async {
    final live = ChatSession('workspace')
      ..updateIndex(['a.md'])
      ..attachSelection('a.md', const AiSelection(2, 3, 1, 'SECRET_SOURCE'))
      ..authorizeWiki('SECRET_WIKI_SCOPE')
      ..setIncludeGit(true)
      ..draft.text = '读取';
    addTearDown(live.dispose);
    final service = _Authorized();
    final sent = live.send(model, service);
    service.deltas.single('部分回复');
    final wire = jsonEncode(live.toHistoryJson());
    for (final forbidden in [
      'SECRET_SOURCE',
      'SECRET_WIKI_SCOPE',
      service.identity,
      model.endpoint,
    ]) {
      expect(wire, isNot(contains(forbidden)));
    }
    final chat = restore(live)..updateIndex(['a.md']);
    addTearDown(chat.dispose);
    expect(service.requests.length, 1);
    final turn = chat.turns.single;
    expect(turn.state, ChatTurnState.interrupted);
    expect(turn.response, '部分回复');
    expect(chat.sending, false);
    expect(chat.canRetry(turn, service), false);
    expect(chat.allowsReview(turn, service), false);
    expect(chat.includeGit, false);
    expect(chat.wikiScope, null);
    expect(chat.invalidReferences, ['a.md']);
    chat.draft.text = '核对';
    expect(() => chat.prepareRequest(model), throwsA(anything));
    chat.attachSelection('a.md', const AiSelection(0, 1, 2, 'replacement'));
    expect(chat.prepareRequest(model).selections['a.md']!.end, 1);
    live.cancel();
    await sent;
  });

  test('HIST-04 proposal receipts survive external changes without executable edits or source copies', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    const secret = 'ORIGINAL_SECRET_BODY';
    await fixture.store.import('a.md', utf8.encode(secret));
    final source = SourceTextController(await fixture.store.open('a.md'));
    final controller = await LiveDocumentController.create(source);
    addTearDown(() {
      controller.dispose();
      source.dispose();
      source.session.dispose();
    });
    final snapshot = await AiDocumentSnapshot.capture(
      fixture.store,
      controller,
      null,
    );
    final proposal = AiEditProposal(snapshot, [
      const AiReplacement(0, 3, 'ORI', 'PATCH_SECRET'),
    ]);
    final live = ChatSession(fixture.store.root.path)
      ..updateIndex(['a.md'])
      ..attach('a.md')
      ..draft.text = '修改';
    addTearDown(live.dispose);
    final service = _Authorized();
    final sent = live.send(model, service);
    service.responses.single.complete(AiChatReply('可见摘要', [proposal], null));
    await sent;
    final file = File('${fixture.store.root.path}/a.md');
    final pending = jsonEncode(live.toHistoryJson());
    await snapshot.validate(fixture.store, controller);
    proposal.applyValidatedDraft(controller);
    final accepted = jsonEncode(live.toHistoryJson());
    await file.writeAsString('external replacement');
    for (final (applied, wire) in [(false, pending), (true, accepted)]) {
      expect(wire, isNot(contains(secret)));
      expect(wire, isNot(contains('PATCH_SECRET')));
      final chat = ChatSession.fromHistoryJson(
        jsonDecode(wire) as Map<String, dynamic>,
      );
      final turn = chat.turns.single;
      final receipt = turn.historyProposals.single;
      expect(receipt.kind, HistoryProposalKind.markdown);
      expect(receipt.path, 'a.md');
      expect(receipt.applied, applied);
      expect(turn.reply, null);
      expect(chat.allowsReview(turn, service), false);
      expect(await file.readAsString(), 'external replacement');
      chat.dispose();
    }
  });
  test(
    'HIST-02 unverified historical file evidence stays off the transport',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      await Directory('${fixture.store.root.path}/doc').create();
      const path = 'doc/a.md';
      await fixture.store.import(path, utf8.encode('new source'));
      final live = ChatSession(fixture.store.root.path)
        ..updateIndex([path])
        ..chooseFolder('doc')
        ..draft.text = '分析文件';
      addTearDown(live.dispose);
      final old = _Authorized();
      final done = live.send(model, old);
      old.responses.single.complete(
        AiChatReply(
          'OLD_FILE_BODY',
          [],
          null,
          versions: {path: '0:0:8:${'a' * 64}'},
        ),
      );
      await done;
      final chat = restore(live)
        ..updateIndex([path])
        ..draft.text = '沿用原要求继续';
      addTearDown(chat.dispose);
      final registry = ModelRegistry(
        PreferencesStore(File('${fixture.container.path}/prefs.json')),
      );
      addTearDown(registry.dispose);
      await registry.load();
      await registry.put(model);
      await registry.authorize(model, 'synthetic-only', remember: false);
      final transport = _HistoryTransport();
      final service = AiRequestService(
        models: registry,
        currentStore: () => fixture.store,
        existingDocument: (_) async => null,
        document: (_) => throw StateError(
          'Historical verification must not create an editor',
        ),
        transport: transport,
      );
      final req = chat.prepareRequest(model, historyIdentity: old.identity);
      expect(req.history.last.versions, contains(path));
      await service.respond(req, ChatCancellation(), (_) {});
      final packet = jsonEncode(transport.sent);
      expect(packet, isNot(contains('OLD_FILE_BODY')));
      expect(packet, contains('分析文件'));
      expect(packet, isNot(contains('Earlier answer withheld')));
      expect(packet, isNot(contains('new source')));
    },
  );

  test(
    'unknown record versions and turn states cannot become actionable',
    () async {
      final live = ChatSession('workspace')..draft.text = 'hello';
      addTearDown(live.dispose);
      final service = _Authorized();
      final sent = live.send(model, service);
      service.responses.single.complete(const ChatReply('ok'));
      await sent;
      final record =
          jsonDecode(jsonEncode(live.toHistoryJson())) as Map<String, dynamic>;
      expect(
        () => ChatSession.fromHistoryJson({...record, 'version': 99}),
        throwsFormatException,
      );
      (record['turns'] as List).single['state'] = 'future_executable';
      expect(() => ChatSession.fromHistoryJson(record), throwsFormatException);
    },
  );
}
