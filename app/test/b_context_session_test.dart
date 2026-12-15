import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/ui/ai_review_dialogs.dart';
import 'package:starmd/ui/prototype_widgets.dart';

import 'support/isolated_workspace.dart';

const _path = 'manual.md';
const _raw = 'VISIBLE OLD_SOURCE';
const _oldReply = 'OLD_REPLY_SECRET';

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  String? historyIdentityFor(ModelConfig config) => null;
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String keyFor(ModelConfig config) => 'fake';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => 1;
  @override
  Future<String> requestKey(ModelConfig config) async => 'fake';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _Transport extends ModelHttpTransport {
  final requests = <Map<String, Object?>>[];
  bool propose = false;
  bool timeOut = false;
  String answer = 'OK';

  // Ignore system instructions when checking whether a review was transmitted.
  String get sent =>
      jsonEncode((requests.last['messages'] as List).skip(1).toList());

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
    requests.add(
      ModelHttpTransport.wirePayload(model, messages, tools, effort),
    );
    if (timeOut) throw const AppError(AppErrorCode.modelTimeout);
    if (!propose) return ModelTurn(answer);
    propose = false;
    final call = ModelToolCall(
      'edit-1',
      'propose_markdown_edit',
      jsonEncode({
        'path': _path,
        'edits': [
          {'old_text': 'VISIBLE', 'new_text': 'REVISED'},
        ],
      }),
    );
    return ModelTurn(
      '',
      calls: [call],
      continuation: [
        {
          'role': 'assistant',
          'content': '',
          'tool_calls': [call.chatItem],
        },
      ],
    );
  }
}

class _Fixture {
  _Fixture(this.workspace);
  final IsolatedWorkspace workspace;
  final registry = _Registry();
  final transport = _Transport();
  final model = ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.custom,
    name: 'Synthetic',
    model: 'fixture',
    endpoint: 'https://example.invalid/v1',
    protocol: ModelProtocol.chatCompletions,
  );
  late LiveDocumentController document;
  late final chat = newChat();
  late final service = AiRequestService(
    currentStore: () => workspace.store,
    models: registry,
    document: (_) async => document,
    transport: transport,
    budget: const ContextBudget(16384),
  );

  static Future<_Fixture> create() async {
    final fixture = _Fixture(await IsolatedWorkspace.create());
    addTearDown(fixture.workspace.dispose);
    addTearDown(fixture.registry.dispose);
    await fixture.workspace.store.import(_path, utf8.encode(_raw));
    await fixture.open();
    return fixture;
  }

  ChatSession newChat() {
    final result = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex([_path])
      ..attach(_path);
    addTearDown(result.dispose);
    return result;
  }

  Future<void> open() async {
    final source = SourceTextController(await workspace.store.open(_path));
    final current = await LiveDocumentController.create(source);
    document = current;
    addTearDown(() {
      current.dispose();
      source.dispose();
      source.session.dispose();
    });
  }

  Future<String> send(
    String prompt, {
    ChatSession? session,
    String answer = 'OK',
  }) async {
    final owner = session ?? chat;
    owner.draft.text = prompt;
    transport.answer = answer;
    final count = transport.requests.length;
    await owner.send(model, service);
    expect(
      owner.turns.last.state,
      ChatTurnState.complete,
      reason: owner.turns.last.error.toString(),
    );
    expect(transport.requests.length, greaterThan(count));
    return transport.sent;
  }
}

void main() {
  test(
    'ordinary chat prioritizes current content and keeps review local',
    () async {
      final f = await _Fixture.create();
      await f.send('请调整这段正文');
      final messages = f.transport.requests.first['messages'] as List;
      final system = messages.first['content'] as String;
      expect(system, contains('current authorized text'));
      expect(
        system,
        contains('Git, Wiki or index maintenance only on request'),
      );
      expect(system, contains('never ask for approval or saving in chat'));
      expect(system, contains('concrete content or target'));
    },
  );

  for (final apply in [true, false]) {
    test(
      'retry updates only the original review after timeout (apply $apply)',
      () async {
        final f = await _Fixture.create();
        f.transport.propose = true;
        await f.send('调整描述', answer: _oldReply);
        final proposal = f.chat.turns.single.reply!.proposals.single;
        f.transport.timeOut = true;
        f.chat.draft.text = '现在正文怎么写的？';
        await f.chat.send(f.model, f.service);
        final failed = f.chat.turns.last;
        expect(failed.error, AppErrorCode.modelTimeout);
        expect(f.transport.sent, contains('edit proposed'));
        expect(proposal.pending, isTrue);
        if (apply) {
          await f.service.apply(proposal, f.chat.workspace);
        } else {
          expect(proposal.reject(), isTrue);
        }
        f.transport.timeOut = false;
        await f.send('LATER_QUESTION', answer: 'LATER_ANSWER');
        f.chat.draft.text = '未发送的内容';
        await f.chat.retry(failed, f.service);
        expect(f.chat.turns.last.state, ChatTurnState.complete);
        expect(
          f.chat.turns.last.request.submissionId,
          same(failed.request.submissionId),
        );
        final sent = f.transport.sent;
        expect(
          sent,
          contains(apply ? 'edit applied to draft' : 'edit rejected'),
        );
        expect(sent, isNot(contains('edit proposed')));
        expect(sent, isNot(contains('LATER_')));
        expect(sent, contains(apply ? 'REVISED OLD_SOURCE' : _raw));
        if (apply) expect(sent, isNot(contains(_oldReply)));
        expect(f.chat.draft.text, '未发送的内容');
        expect(f.document.source.session.revision, apply ? 1 : 0);
        expect(
          await (await f.workspace.store.resolve(_path)).readAsString(),
          _raw,
        );
      },
    );
  }

  testWidgets(
    'B3-03 cancel stays pending, apply records draft only, new session carries no review',
    (tester) async {
      late _Fixture fixture;
      await tester.runAsync(() async {
        fixture = await _Fixture.create();
        fixture.transport.propose = true;
        await fixture.send('决定保留脚注 DECISION_FIRST', answer: 'review ready');
        expect(fixture.transport.requests, hasLength(2));
        expect(await fixture.send('已经做了什么？'), contains('edit proposed'));
      });
      expect(tester.takeException(), isNull);
      final proposal = fixture.chat.turns.first.reply!.proposals.single;
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showPanelDialog<bool>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => AiPatchReviewDialog(
                      proposal: proposal,
                      reject: () => fail('closing must not reject'),
                      apply: () async => fail('cancel must not apply'),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(Strings(false).get('aiReviewClose')));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(proposal.applied, isFalse);
      await tester.runAsync(() async {
        final cancelled = await fixture.send('取消审阅后呢？');
        expect(cancelled, contains('edit proposed'));
        expect(cancelled, isNot(contains('edit applied to draft')));
        await fixture.service.apply(proposal, fixture.chat.workspace);
        final applied = await fixture.send('现在已经做了什么？');
        expect(applied, contains('edit applied to draft'));
        expect(applied, isNot(contains('edit proposed')));
        expect(fixture.document.source.session.dirty, isTrue);
        expect(
          await (await fixture.workspace.store.resolve(_path)).readAsString(),
          _raw,
        );
        final fresh = await fixture.send(
          '现在已经做了什么？',
          session: fixture.newChat(),
        );
        expect(fresh, contains('REVISED'));
        expect(fresh, isNot(contains('edit applied to draft')));
        expect(fresh, isNot(contains('DECISION_FIRST')));
      });
      expect(tester.takeException(), isNull);
    },
  );

  test('B3-04 same path, revision and length after external replacement cannot restore old evidence', () async {
    final fixture = await _Fixture.create();
    await fixture.send('请引用末段', answer: _oldReply);
    expect(await fixture.send('复核'), contains(_oldReply));
    final oldRevision = fixture.document.source.session.revision;
    final file = await fixture.workspace.store.resolve(_path);
    await file.writeAsString('VISIBLE NEW_SOURCE', flush: true);
    await fixture.open();
    expect(fixture.document.source.session.revision, oldRevision);
    final wire = await fixture.send('请核对当前末段');
    expect(wire, contains('NEW_SOURCE'));
    expect(wire, isNot(contains('OLD_SOURCE')));
    expect(wire, isNot(contains(_oldReply)));
  });

  test(
    'B3-04 detach, replace and reattach never revives a revoked grant',
    () async {
      final fixture = await _Fixture.create();
      await fixture.send('决定保留 OLD_INSTRUCTION', answer: _oldReply);
      fixture.chat.detach(_path);
      await (await fixture.workspace.store.resolve(_path))
          .writeAsString('VISIBLE NEW_SOURCE');
      await fixture.open();
      fixture.chat.attach(_path);
      final wire = await fixture.send('请核对当前范围');
      expect(wire, contains('NEW_SOURCE'));
      for (final marker in ['OLD_SOURCE', 'OLD_INSTRUCTION', _oldReply]) {
        expect(wire, isNot(contains(marker)));
      }
    },
  );

  for (final selection in [false, true]) {
    test(
      'B3-04 ${selection ? "narrow selection" : "detach"} excludes historical text and source',
      () async {
        final fixture = await _Fixture.create();
        await fixture.send('决定保留 OLD_INSTRUCTION', answer: _oldReply);
        if (selection) {
          fixture.chat.attachSelection(_path, const AiSelection(0, 7, 0, _raw));
        } else {
          fixture.chat.detach(_path);
        }
        final wire = await fixture.send('请核对当前范围');
        expect(wire.contains('VISIBLE'), selection);
        for (final marker in ['OLD_SOURCE', 'OLD_INSTRUCTION', _oldReply]) {
          expect(wire, isNot(contains(marker)));
        }
      },
    );
  }

  test('B3-02 recalling the tail preserves previous constraints and removes both messages', () async {
    final fixture = await _Fixture.create();
    await fixture.send('决定保留命令原样');
    await fixture.send('改用法语', answer: _oldReply);
    fixture.chat.draft.text = '已有草稿';
    expect(fixture.chat.recall(fixture.chat.turns.last), isTrue);
    expect(fixture.chat.draft.text, '改用法语\n已有草稿');
    fixture.chat.draft.clear();
    final wire = await fixture.send('请列出约定');
    expect(wire, contains('决定保留命令原样'));
    expect(wire, isNot(contains('改用法语')));
    expect(wire, isNot(contains(_oldReply)));
  });
}
