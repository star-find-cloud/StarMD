import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/document_audit.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/ai/reference_audit.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

const _path = 'manual.md';
const _question = '核查全文，列出证据和仍未解决的问题';
const _units = 65536;

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  int epoch = 1;
  int keyRequests = 0;
  void switchAccount() {
    epoch++;
    notifyListeners();
  }

  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String keyFor(ModelConfig config) => 'fixture-$epoch';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => epoch;
  @override
  Future<String> requestKey(ModelConfig config) async {
    keyRequests++;
    return keyFor(config);
  }

  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();
  Future<void> wait() async {
    entered.complete();
    await release.future;
  }
}

class _Transport extends ModelHttpTransport {
  final packets = <Map<String, dynamic>>[];
  _Gate? gate;
  bool failNext = false;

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
    expect(wire.containsKey('tools'), isFalse);
    final user = (wire['messages'] as List).singleWhere(
      (item) => item['role'] == 'user',
    ) as Map;
    final content = user['content'] as String;
    const prefix = '$_question\n\nAuthorized data:\n';
    expect(content, startsWith(prefix));
    final packet =
        jsonDecode(content.substring(prefix.length)) as Map<String, dynamic>;
    packets.add(packet);
    final blocker = gate;
    gate = null;
    // Deliberately ignore cancellation once in flight. The owner must reject
    // this otherwise well-formed result before applying its checkpoint.
    if (blocker != null) await blocker.wait();
    if (failNext) {
      failNext = false;
      throw const AppError(AppErrorCode.modelRequestFailed);
    }
    final last = packet['final'] as bool;
    final quote = (packet['text'] as String).split('\n').last;
    final evidence = quote.length <= 5 ? quote : quote.substring(0, 5);
    final answering = last && (packet['pending'] as List).isNotEmpty;
    return ModelTurn(
      jsonEncode({
        'start': packet['start'],
        'end': packet['end'],
        'facts': [...packet['facts'] as List, 'evidence-${packet['start']}'],
        'pending': [if (!last) 'compare with end'],
        if (answering) 'resolved': [evidence],
        if (last) 'summary': 'checked the supplied evidence: $evidence',
      }),
      inputTokens: 100,
      totalTokens: 120,
    );
  }
}

ModelConfig _model() => ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Synthetic',
  model: 'fixture',
  endpoint: 'https://example.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
);

class _Fixture {
  _Fixture(this.workspace, this.raw, this.document);
  final IsolatedWorkspace workspace;
  late IsolatedWorkspace active = workspace;
  final String raw;
  final LiveDocumentController document;
  final registry = _Registry();
  final transport = _Transport();
  final model = _model();
  _Gate? loadGate;
  late final chat = ChatSession(workspace.store.root.absolute.path)
    ..updateIndex([_path])
    ..attach(_path);
  late final service = AiRequestService(
    currentStore: () => active.store,
    models: registry,
    transport: transport,
    budget: const ContextBudget(16384),
    document: (path) async {
      expect(path, _path);
      final blocker = loadGate;
      loadGate = null;
      if (blocker != null) await blocker.wait();
      return document;
    },
  );

  static Future<_Fixture> create(String raw) async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    await workspace.store.import(_path, utf8.encode(raw));
    final source = SourceTextController(await workspace.store.open(_path));
    final document = await LiveDocumentController.create(source);
    final fixture = _Fixture(workspace, raw, document);
    addTearDown(() {
      fixture.chat.dispose();
      fixture.registry.dispose();
      document.dispose();
      source.dispose();
      source.session.dispose();
    });
    return fixture;
  }

  Future<ChatTurn> start({required bool local}) async {
    chat.draft.text = _question;
    await chat.send(model, service, audit: DocumentAudit(local: local));
    final turn = chat.turns.single;
    expect(turn.state, ChatTurnState.complete, reason: turn.error.toString());
    expect(
      turn.request.audit!.canContinue,
      isTrue,
      reason: turn.error.toString(),
    );
    expect(turn.request.audit!.complete, isFalse);
    return turn;
  }

  Future<void> next(ChatTurn turn) async {
    await chat.continueAudit(turn, service);
    expect(chat.turns.single, same(turn));
  }

  Future<void> expectReadOnly() async {
    expect(document.source.session.text, raw);
    expect(document.source.session.dirty, isFalse);
    expect(document.source.session.revision, 0);
    expect(await (await workspace.store.resolve(_path)).readAsString(), raw);
    expect(chat.turns.single.reply?.proposals ?? [], isEmpty);
  }
}

void main() {
  final localText =
      '# 概览\n[安装](#install) [旧版](#legacy) [帮助][help] REF=rule\n'
      '${'x' * _units}\n# 安装\n<a id="install"></a>\n'
      '${'y' * _units}\n# 附录\n[help]: #install\nID=rule\n';
  final semanticText =
      '# First\n${'a' * 15000}\n# Middle\n${'b' * 15000}\n# End\n${'c' * 12000}';

  test('B4-07 blank prompt is reserved for explicit offline checks', () async {
    final f = await _Fixture.create(localText);
    f.chat.draft.text = '  ';
    for (final audit in [null, DocumentAudit(local: false)]) {
      await expectLater(
        f.chat.send(f.model, f.service, audit: audit),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.invalidInput,
          ),
        ),
      );
    }
    expect(f.chat.turns, isEmpty);
    await f.chat.send(null, f.service, audit: DocumentAudit(local: true));
    final turn = f.chat.turns.single;
    expect(turn.request.prompt, isEmpty);
    await f.next(turn);
    await f.next(turn);
    expect(turn.request.audit!.complete, isTrue);
    expect(f.transport.packets, isEmpty);
    expect(f.registry.keyRequests, 0);
    await f.expectReadOnly();
  });

  test('B5-03 offline reference check needs neither model nor key', () async {
    final f = await _Fixture.create(localText);
    f.chat.draft.text = '检查全文所有交叉引用';
    await f.chat.send(null, f.service, audit: DocumentAudit(local: true));
    final turn = f.chat.turns.single;
    expect(turn.request.modelOrNull, isNull);
    await f.next(turn);
    await f.next(turn);
    expect(turn.request.audit!.complete, isTrue);
    expect(f.transport.packets, isEmpty);
    expect(f.registry.keyRequests, 0);
    f.chat.draft.text = 'remote';
    await expectLater(f.chat.send(null, f.service), throwsA(isA<AppError>()));
    await f.expectReadOnly();
  });

  test('B4-01/03 one local range per action, cancel before snapshot and resume without model or writes', () async {
    final f = await _Fixture.create(localText);
    final turn = await f.start(local: true);
    final audit = turn.request.audit!;
    final refs = audit.references!;
    expect(refs.coveredUnits, _units);
    expect(refs.pendingCount, 4);
    expect(
      refs.findings.every((item) => item.status == ReferenceStatus.pending),
      isTrue,
    );
    final gate = f.loadGate = _Gate();
    final blocked = f.next(turn);
    await gate.entered.future.timeout(const Duration(seconds: 5));
    f.chat.cancel();
    gate.release.complete();
    await blocked;
    await Future<void>.delayed(Duration.zero);
    expect(refs.coveredUnits, _units);
    expect(audit.canContinue, isTrue);
    await Future.wait([f.next(turn), f.next(turn)]);
    expect(refs.coveredUnits, 2 * _units);
    expect(refs.segments, 2);
    expect(audit.complete, isFalse);
    await f.next(turn);
    expect(refs.coveredUnits, localText.length);
    expect(refs.segments, 3);
    expect(refs.repeatedUnits, 0);
    expect(refs.gaps, isEmpty);
    expect(audit.complete, isTrue);
    expect(audit.canContinue, isFalse);
    expect(refs.findings.map((item) => item.status), [
      ReferenceStatus.resolved,
      ReferenceStatus.missing,
      ReferenceStatus.resolved,
      ReferenceStatus.resolved,
    ]);
    expect(f.transport.packets, isEmpty);
    expect(f.registry.keyRequests, 0);
    await f.expectReadOnly();
  });

  test('B4-03 a late answer costs a request but covers nothing, concurrent resume sends once', () async {
    final f = await _Fixture.create(semanticText);
    final turn = await f.start(local: false);
    final audit = turn.request.audit!;
    final semantic = audit.semantic!;
    final packets = f.transport.packets;
    expect(packets, hasLength(1));
    final offset = semantic.nextOffset;
    expect(offset, greaterThan(0));
    expect(semantic.facts, ['evidence-0']);
    final gate = f.transport.gate = _Gate();
    final blocked = f.next(turn);
    await gate.entered.future.timeout(const Duration(seconds: 5));
    expect(packets, hasLength(2));
    f.chat.cancel();
    gate.release.complete();
    await blocked;
    for (var i = 0; i < 100 && semantic.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(semantic.busy, isFalse);
    expect(audit.canContinue, isTrue);
    expect(semantic.nextOffset, offset);
    expect(semantic.facts, ['evidence-0']);
    expect(semantic.requests, 2);
    await Future.wait([f.next(turn), f.next(turn)]);
    expect(packets, hasLength(3));
    expect(packets[2], packets[1]);
    expect(packets[2]['start'], offset);
    expect(packets[2]['facts'], ['evidence-0']);
    expect(packets[2]['pending'], ['compare with end']);
    expect(semantic.nextOffset, packets[2]['end']);
    while (!audit.complete && packets.length < 10) {
      final before = packets.length;
      await f.next(turn);
      expect(packets, hasLength(before + 1));
    }
    expect(audit.complete, isTrue);
    expect(semantic.summary, startsWith('checked the supplied evidence'));
    expect(semantic.nextOffset, semanticText.length);
    expect(semantic.requests, packets.length);
    expect(semantic.unknownUsage, 1);
    expect(semantic.inputTokens, 100 * (packets.length - 1));
    expect(semantic.outputTokens, 20 * (packets.length - 1));
    expect(
      [
        for (final (i, packet) in packets.indexed)
          if (i != 1) packet['text'],
      ].join(),
      semanticText,
    );
    await f.expectReadOnly();
  });

  test('B4-05 release keeps billed progress but blocks old actions', () async {
    final f = await _Fixture.create(semanticText);
    final turn = await f.start(local: false);
    final audit = turn.request.audit!;
    final offset = audit.semantic!.nextOffset;
    final keys = f.registry.keyRequests;
    f.chat.releaseWorkspace();
    expect(audit.invalid, isTrue);
    expect(audit.canContinue, isFalse);
    await f.next(turn);
    expect(f.registry.keyRequests, keys);
    expect(f.transport.packets, hasLength(1));
    expect(audit.semantic!.nextOffset, offset);
    expect(audit.semantic!.requests, 1);
    await f.expectReadOnly();
  });

  test('B4-05 release during first load cannot resume on a new root', () async {
    final f = await _Fixture.create(localText);
    final gate = f.loadGate = _Gate();
    final audit = DocumentAudit(local: true);
    final sending = f.chat.send(null, f.service, audit: audit);
    await gate.entered.future.timeout(const Duration(seconds: 5));
    f.chat.releaseWorkspace();
    gate.release.complete();
    await sending;
    await Future<void>.delayed(Duration.zero);
    final turn = f.chat.turns.single;
    expect(turn.state, ChatTurnState.cancelled);
    expect(audit.invalid, isTrue);
    expect(audit.canContinue, isFalse);
    await f.next(turn);
    expect(audit.references?.coveredUnits ?? 0, 0);
    expect(f.registry.keyRequests, 0);
    expect(f.transport.packets, isEmpty);
    await f.expectReadOnly();
  });

  test(
    'B4-06 network failure preserves the gap without consuming segment budget',
    () async {
      final f = await _Fixture.create(semanticText);
      final turn = await f.start(local: false);
      final semantic = turn.request.audit!.semantic!;
      final offset = semantic.nextOffset;
      f.transport.failNext = true;
      await f.next(turn);
      expect(semantic.nextOffset, offset);
      expect(semantic.requests, 1);
      expect(semantic.transientRetries, 1);
      expect(semantic.segmentRetries, 1);
      expect(semantic.unknownUsage, 0);
      expect(turn.request.audit!.canContinue, isTrue);
      await f.next(turn);
      expect(f.transport.packets[2], f.transport.packets[1]);
      expect(semantic.nextOffset, greaterThan(offset));
      expect(semantic.requests, 2);
      expect(semantic.segmentRetries, 0);
      expect(semantic.unknownUsage, 0);
    },
  );

  test('B4-05 selected snapshot never carries adjoining text and cannot resume after reselection', () async {
    const prefix = 'OUTSIDE_BEFORE';
    final raw = '$prefix${semanticText}OUTSIDE_AFTER';
    final f = await _Fixture.create(raw);
    final end = prefix.length + semanticText.length;
    f.chat.attachSelection(_path, AiSelection(prefix.length, end, 0, raw));
    final turn = await f.start(local: false);
    final packet = f.transport.packets.single;
    expect(packet['start'], 0);
    expect(packet['total'], semanticText.length);
    expect(packet['text'], semanticText.substring(0, packet['end'] as int));
    expect(jsonEncode(packet), isNot(contains('OUTSIDE_')));
    f.chat.attachSelection(_path, AiSelection(prefix.length + 1, end, 0, raw));
    await f.next(turn);
    expect(turn.request.audit!.invalid, isTrue);
    expect(f.transport.packets, hasLength(1));
    await f.expectReadOnly();
  });

  for (final change in [
    'detach',
    'edit',
    'account',
    'selection',
    'model',
    'disk',
    'workspace',
  ]) {
    test(
      'B4-05 $change invalidates progress before another dispatch',
      () async {
        final f = await _Fixture.create(semanticText);
        final turn = await f.start(local: false);
        final audit = turn.request.audit!;
        expect(f.transport.packets, hasLength(1));
        switch (change) {
          case 'detach':
            f.chat.detach(_path);
            f.chat.attach(_path);
          case 'edit':
            f.document.applyReviewedText('changed', expectedRevision: 0);
          case 'account':
            f.registry.switchAccount();
          case 'selection':
            f.chat.attachSelection(_path, AiSelection(0, 7, 0, semanticText));
          case 'model':
            f.chat.chooseModel(_model(), null);
          case 'disk':
            await (await f.workspace.store.resolve(_path))
                .writeAsString('replaced', flush: true);
          case 'workspace':
            f.active = await IsolatedWorkspace.create();
            addTearDown(f.active.dispose);
        }
        await f.next(turn);
        expect(audit.invalid, isTrue);
        expect(audit.canContinue, isFalse);
        expect(f.transport.packets, hasLength(1));
      },
    );
  }
}
