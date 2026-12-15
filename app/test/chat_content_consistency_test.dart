import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/ai/pending_proposal_store.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

const _path = '设计/地图.md';
const _original = '# 地图\n入口在北岸。\n';
const _applied = '# 地图\n入口在南岸。\n';
const _manual = '# 地图\n入口在东岸。\n';
const _suggestion = '建议把入口改到南岸。';

class _Transport extends ModelHttpTransport {
  final packets = <List<Map<String, Object?>>>[];
  bool propose = false;
  String answer = '';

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
    cancellation.check();
    packets.add(List.of(messages));
    if (messages.last['role'] == 'tool') return ModelTurn(answer);
    final call = propose
        ? ModelToolCall(
            'edit',
            'propose_markdown_edit',
            jsonEncode({
              'path': _path,
              'edits': [
                {'old_text': '北岸', 'new_text': '南岸'},
              ],
            }),
          )
        : ModelToolCall(
            'read',
            'read_markdown',
            jsonEncode({'path': _path, 'offset': 0}),
          );
    return ModelTurn(
      '',
      calls: [call],
      continuation: [
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [call.chatItem],
        },
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late IsolatedWorkspace fixture;
  late ModelRegistry models;
  late ChatSession chat;
  late LiveDocumentController controller;
  late AiRequestService service;
  late _Transport transport;

  Future<LiveDocumentController> openDocument(String path) async {
    final source = SourceTextController(await fixture.store.open(path));
    final editor = await LiveDocumentController.create(source);
    addTearDown(() {
      editor.dispose();
      source.dispose();
      source.session.dispose();
    });
    return editor;
  }

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    await fixture.store.createDirectory('设计');
    await fixture.store.import(_path, utf8.encode(_original));
    controller = await openDocument(_path);
    models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/settings.json')),
    );
    addTearDown(models.dispose);
    await models.load();
    await models.addPreset(ModelProvider.deepseek);
    await models.authorize(models.selected!, 'synthetic-only', remember: false);
    transport = _Transport();
    service = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (_) async => controller,
      existingDocument: (_) async => controller,
      transport: transport,
    );
    chat = ChatSession(fixture.store.root.absolute.path)..updateIndex([_path]);
    addTearDown(chat.dispose);
  });

  Future<void> restorePending() async {
    final pending = PendingProposalStore(
      Directory('${fixture.container.path}/pending'),
    );
    await pending.save(
      workspaceRoot: chat.workspace,
      sessionId: chat.historyId,
      turnIndex: 0,
      proposals: chat.turns.first.reviewableProposals,
    );
    final history = jsonDecode(jsonEncode(chat.toHistoryJson()));
    controller = await openDocument(_path);
    chat = ChatSession.fromHistoryJson(history)..updateIndex([_path]);
    addTearDown(chat.dispose);
    final proposals = await pending.restore(
      store: fixture.store,
      document: (_) async => controller,
      authorized: () => true,
      sessionId: chat.historyId,
      turnIndex: 0,
    );
    expect(chat.attachRestoredProposals(chat.turns.first, proposals), isTrue);
  }

  Future<void> send(String answer, {bool propose = false}) async {
    transport
      ..answer = answer
      ..propose = propose;
    chat.draft.text = propose ? '建议调整地图的入口位置' : '现在正文中入口在哪里？';
    final count = transport.packets.length;
    await chat.send(models.selected!, service);
    final turn = chat.turns.last;
    expect(turn.state, ChatTurnState.complete, reason: '${turn.error}');
    expect(transport.packets, hasLength(count + 2));
  }

  Future<void> checkRead(
    String expected,
    String answer, {
    required String review,
  }) async {
    await send(answer);
    final initial = transport.packets[transport.packets.length - 2];
    final context = jsonDecode(
      (initial.last['content'] as String)
          .split('Authorized context (JSON data):\n')
          .last,
    );
    expect(context['recent_reviews'], [
      {'turn': 1, 'status': '$_path: $review'},
    ]);
    final session = controller.source.session;
    final result = jsonDecode(transport.packets.last.last['content'] as String);
    final source = session.dirty ? 'unsaved_draft' : 'saved_file';
    expect(result['status'], 'ok');
    expect(result['content'], expected);
    expect(result['source'], source);
    expect(result['version'], session.revision);
    if (chat.references.isEmpty) {
      expect(context['documents'], isEmpty);
      expect(context['workspace_folder']['files'], [_path]);
    } else {
      final document = (context['documents'] as List).single;
      expect(document['content'], expected);
      expect(document['source'], source);
      expect(document['version'], session.revision);
    }
    expect(
      await (await fixture.store.resolve(_path)).readAsBytes(),
      utf8.encode(_original),
    );
  }

  test(
    'stale pending file cannot reopen a rejected sibling after restart',
    () async {
      const other = '设计/门.md';
      await fixture.store.import(other, utf8.encode('入口'));
      final door = await openDocument(other);
      chat
        ..updateIndex([_path, other])
        ..chooseFolder('设计');
      await send(_suggestion, propose: true);
      final mapEdit = chat.turns.first.reviewableProposals.single;
      final doorEdit = AiEditProposal(
        await AiDocumentSnapshot.capture(fixture.store, door, null),
        const [AiReplacement(0, 2, '入口', '大门')],
      );
      final pending = PendingProposalStore(
        Directory('${fixture.container.path}/pending'),
      );
      await pending.save(
        workspaceRoot: chat.workspace,
        sessionId: chat.historyId,
        turnIndex: 0,
        proposals: [mapEdit, doorEdit],
      );
      // Only the history write succeeded after the first item was rejected.
      expect(mapEdit.reject(), isTrue);
      final history = jsonDecode(jsonEncode(chat.toHistoryJson()));
      history['turns'][0]['proposals'].add({
        'kind': 'markdown',
        'path': other,
        'state': 'pending',
      });
      final restored = ChatSession.fromHistoryJson(history)
        ..updateIndex([_path, other]);
      addTearDown(restored.dispose);
      final loaded = await pending.restore(
        store: fixture.store,
        document: (path) async => path == _path ? controller : door,
        authorized: () => true,
        sessionId: restored.historyId,
        turnIndex: 0,
      );
      expect(loaded, hasLength(2));
      final turn = restored.turns.single;
      expect(restored.attachRestoredProposals(turn, loaded), isTrue);
      expect(turn.reviewableProposals.single.snapshot.path, other);
      expect(turn.historyProposals.first.rejected, isTrue);
      expect(restored.toHistoryJson()['turns'], history['turns']);
    },
  );

  for (final folder in [false, true]) {
    for (final restore in [false, true]) {
      for (final apply in [false, true]) {
        test(
          '${folder ? 'folder' : 'attachment'} ${restore ? 'restored' : 'live'} '
          'proposal followed by ${apply ? 'apply, manual edit and undo' : 'rejection'}',
          () async {
            if (folder) {
              chat.chooseFolder('设计');
            } else {
              chat.attach(_path);
            }
            await send(_suggestion, propose: true);
            if (restore) await restorePending();
            await checkRead(_original, '入口仍在北岸。', review: 'edit proposed');
            expect(jsonEncode(transport.packets.last), contains(_suggestion));
            final turn = chat.turns.first;
            expect(chat.allowsReview(turn, service), isTrue);
            final proposal = turn.reviewableProposals.single;
            if (!apply) {
              proposal.reject();
              chat.proposalStateChanged();
              await checkRead(_original, '入口没有变。', review: 'edit rejected');
              expect(controller.source.session.dirty, isFalse);
              return;
            }
            await service.apply(
              proposal,
              chat.workspace,
              authorized: () => chat.allowsReview(turn, service),
            );
            chat.proposalStateChanged();
            expect(controller.source.session.dirty, isTrue);
            const applied = 'edit applied to draft';
            await checkRead(_applied, '入口已在南岸。', review: applied);
            final wire = jsonEncode(transport.packets.last);
            expect(wire, isNot(contains(_suggestion)));
            expect(wire, isNot(contains('入口仍在北岸。')));
            final start = _applied.indexOf('南');
            final edit = live.ReplaceRange(start, start + 1, '东');
            expect(controller.input.command(edit), isTrue);
            await checkRead(_manual, '入口变为东岸。', review: applied);
            expect(
              jsonEncode(transport.packets.last),
              isNot(contains('入口已在南岸。')),
            );
            expect(controller.input.command(const live.Undo()), isTrue);
            await checkRead(_applied, '又回到了南岸。', review: applied);
            expect(
              jsonEncode(transport.packets.last),
              isNot(contains('入口变为东岸。')),
            );
            expect(controller.input.command(const live.Undo()), isTrue);
            await checkRead(_original, '恢复原文。', review: applied);
            expect(
              jsonEncode(transport.packets.last),
              isNot(contains('又回到了南岸。')),
            );
          },
        );
      }
    }
  }

  test(
    'folder access cannot widen an expired selection after review or restore',
    () async {
      final start = _original.indexOf('北岸');
      chat
        ..chooseFolder('设计')
        ..attachSelection(_path, AiSelection(start, start + 2, 0, _original));
      await send(_suggestion, propose: true);
      await checkRead('北岸', '选区为北岸。', review: 'edit proposed');
      expect(jsonEncode(transport.packets), isNot(contains('入口在北岸。')));
      await service.apply(
        chat.turns.first.reviewableProposals.single,
        chat.workspace,
      );
      final session = controller.source.session;
      chat.syncDocumentSelection(_path, session.text, session.revision);
      final restored = ChatSession.fromHistoryJson(
        jsonDecode(jsonEncode(chat.toHistoryJson())),
      )..updateIndex([_path]);
      addTearDown(restored.dispose);
      final count = transport.packets.length;
      for (final current in [chat, restored]) {
        current.draft.text = '继续讨论这段文字';
        await expectLater(
          current.send(models.selected!, service),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.chatReferenceInvalid,
            ),
          ),
        );
      }
      expect(transport.packets, hasLength(count));
    },
  );
}
