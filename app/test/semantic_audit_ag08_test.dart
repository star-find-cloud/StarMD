import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';

import 'support/chat_runtime_fixture.dart';

import 'package:starmd/ai/audit_checkpoint_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/document_audit.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/ai/semantic_audit.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String keyFor(ModelConfig config) => 'synthetic-secret-key';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => 1;
  @override
  Future<String> requestKey(ModelConfig config) async => keyFor(config);
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _ScriptedTransport extends ModelHttpTransport {
  _ScriptedTransport(this.handler);
  final Future<ModelTurn> Function(Map<String, dynamic> packet, int call)
  handler;
  final packets = <Map<String, dynamic>>[];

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
    final user = (wire['messages'] as List).singleWhere(
      (m) => m['role'] == 'user',
    ) as Map;
    final content = user['content'] as String;
    final marker = '\n\nAuthorized data:\n';
    final json = content.substring(content.indexOf(marker) + marker.length);
    final packet = jsonDecode(json) as Map<String, dynamic>;
    packets.add(packet);
    return handler(packet, packets.length);
  }
}

ModelTurn _okReply(Map<String, dynamic> packet, {int? input, int? total}) {
  final last = packet['final'] as bool;
  return ModelTurn(
    jsonEncode({
      'start': packet['start'],
      'end': packet['end'],
      'facts': ['checked-${packet['start']}'],
      'pending': const <String>[],
      'resolved': const <String>[],
      if (last) 'summary': 'all verified up to ${packet['end']}',
    }),
    inputTokens: input,
    totalTokens: total,
  );
}

ModelConfig _model() => ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Synthetic',
  model: 'fixture',
  endpoint: 'https://example.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
);

void main() {
  for (final official in [true, false]) {
    test(
      'explicit audit retains the model budget and records denied credentials (official=$official)',
      () async {
        final workspace = await IsolatedWorkspace.create();
        addTearDown(workspace.dispose);
        await workspace.store.import(
          'doc.md',
          utf8.encode('# Note\nKnown text'),
        );
        final source = SourceTextController(
          await workspace.store.open('doc.md'),
        );
        final doc = await LiveDocumentController.create(source);
        addTearDown(() {
          doc.dispose();
          source.dispose();
          source.session.dispose();
        });
        final registry = ModelRegistry(
          PreferencesStore(File('${workspace.container.path}/prefs.json')),
        );
        addTearDown(registry.dispose);
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.deepseek,
          name: 'Audit fixture',
          model: 'deepseek-flash',
          endpoint: official
              ? 'https://api.deepseek.com/'
              : 'https://fixture.invalid/v1',
          protocol: ModelProtocol.chatCompletions,
        );
        await registry.load();
        await registry.put(model);
        await registry.authorize(model, 'fixture', remember: false);
        registry.recordResult(model, 'fixture', success: true);
        expect(registry.connection(model), ModelConnection.ready);
        final transport = _ScriptedTransport(
          (_, _) async =>
              throw const AppError(AppErrorCode.modelAuthenticationFailed),
        );
        final service = fixtureChatService(
          models: registry,
          currentStore: () => workspace.store,
          document: (_) async => doc,
          transport: transport,
        );
        final chat = ChatSession(workspace.store.root.absolute.path)
          ..updateIndex(['doc.md'])
          ..attach('doc.md')
          ..draft.text = 'Review this document';
        addTearDown(chat.dispose);
        final audit = DocumentAudit(local: false);
        await chat.send(model, service, audit: audit);
        expect(chat.turns.single.error, AppErrorCode.modelAuthenticationFailed);
        expect(registry.connection(model), ModelConnection.failed);
        expect(transport.packets, hasLength(1));
        expect(
          audit.semantic!.inputLimit,
          ContextBudget.forModel(official ? 1000000 : null).inputTokens,
        );
      },
    );
  }

  test('AG08 unknown totalTokens charges estimated output instead of full 4096 reserve', () async {
    final audit = SemanticAudit(
      'alpha\nbeta',
      inputLimit: 12288,
      outputReserve: 2048,
    );
    await audit.advance((data) async {
      final packet = jsonDecode(data) as Map<String, dynamic>;
      return _okReply(packet);
    });
    expect(audit.complete, isTrue);
    expect(audit.unknownUsage, 1);
    expect(audit.chargedOutputTokens, greaterThan(0));
    expect(audit.chargedOutputTokens, lessThan(200));
  });

  test('AG08 transient transport retries do not spend the 32-segment budget and stall after cap', () async {
    final audit = SemanticAudit('${'a' * 30000}\n${'b' * 30000}');
    for (final code in [
      AppErrorCode.modelTimeout,
      AppErrorCode.modelRateLimited,
    ]) {
      await expectLater(
        audit.advance((_) async => throw AppError(code)),
        throwsA(isA<AppError>().having((e) => e.code, 'code', code)),
      );
    }
    expect(audit.requests, 0);
    expect(audit.transientRetries, 2);
    expect(audit.segmentRetries, 2);
    expect(audit.canContinue, isTrue);

    // A successful segment resets the per-segment retry counter.
    expect(
      await audit.advance((data) async {
        final packet = jsonDecode(data) as Map<String, dynamic>;
        return _okReply(packet, input: 100, total: 140);
      }),
      isTrue,
    );
    expect(audit.requests, 1);
    expect(audit.segmentRetries, 0);
    expect(audit.transientRetries, 2);

    // Hitting maxSegmentRetries consecutively stalls safely.
    for (var i = 0; i < SemanticAudit.maxSegmentRetries; i++) {
      await expectLater(
        audit.advance(
          (_) async => throw const AppError(AppErrorCode.modelRequestFailed),
        ),
        throwsA(isA<AppError>()),
      );
    }
    expect(audit.requests, 1);
    expect(audit.segmentRetries, SemanticAudit.maxSegmentRetries);
    expect(audit.noProgress, isTrue);
    expect(audit.canContinue, isFalse);
  });

  test('AG08 autoContinue advances all segments with transient retry and honors cancel', () async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    final raw =
        '# One\n${'a' * 15000}\n# Two\n${'b' * 15000}\n# Three\n${'c' * 12000}';
    await workspace.store.import('doc.md', utf8.encode(raw));
    final source = SourceTextController(await workspace.store.open('doc.md'));
    final doc = await LiveDocumentController.create(source);
    final registry = _Registry();
    final model = _model();
    final chat = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['doc.md'])
      ..attach('doc.md');
    addTearDown(() {
      chat.dispose();
      registry.dispose();
      doc.dispose();
      source.dispose();
      source.session.dispose();
    });

    var injectedFailure = false;
    final transport = _ScriptedTransport((packet, call) async {
      if (call == 2 && !injectedFailure) {
        injectedFailure = true;
        throw const AppError(AppErrorCode.modelTimeout);
      }
      return _okReply(packet, input: 120, total: 160);
    });
    final service = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport,
      budget: const ContextBudget(16384),
    );

    chat.draft.text = '核查全文';
    final audit = DocumentAudit(local: false, autoContinue: true);
    await chat.send(model, service, audit: audit);
    expect(audit.complete, isTrue);
    expect(audit.semantic!.nextOffset, raw.length);
    expect(audit.semantic!.transientRetries, 1);
    expect(audit.semantic!.requests, transport.packets.length - 1);

    // Verify cancellation stops mid-run while keeping completed progress.
    final cancelChat = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['doc.md'])
      ..attach('doc.md');
    addTearDown(cancelChat.dispose);
    final cancelTransport = _ScriptedTransport((packet, call) async {
      final turn = _okReply(packet, input: 100, total: 130);
      if (call == 2) cancelChat.cancel();
      return turn;
    });
    final cancelService = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: cancelTransport,
      budget: const ContextBudget(16384),
    );
    cancelChat.draft.text = '核查全文';
    final partialAudit = DocumentAudit(local: false, autoContinue: true);
    await cancelChat.send(model, cancelService, audit: partialAudit);
    expect(cancelChat.turns.single.state, ChatTurnState.cancelled);
    expect(cancelTransport.packets, hasLength(2));
    expect(partialAudit.complete, isFalse);
    expect(partialAudit.semantic!.nextOffset, greaterThan(0));
    expect(partialAudit.semantic!.nextOffset, lessThan(raw.length));
  });

  test('AG08 checkpoint persists atomically, resumes across restart without source or secrets, and rejects edits or corruption', () async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    final checkpointDir = Directory(
      '${workspace.container.path}/audit-checkpoints',
    );
    final raw =
        'UNIQUE_SOURCE_SENTINEL\n${'a' * 15000}\n# Two\n${'b' * 15000}\n# Three\n${'c' * 12000}';
    await workspace.store.import('manual.md', utf8.encode(raw));
    final source = SourceTextController(
      await workspace.store.open('manual.md'),
    );
    final doc = await LiveDocumentController.create(source);
    final registry = _Registry();
    final model = _model();
    addTearDown(() {
      registry.dispose();
      doc.dispose();
      source.dispose();
      source.session.dispose();
    });

    // Process 1: run 1 step, checkpoint saved to disk.
    final store1 = AuditCheckpointStore(checkpointDir);
    final transport1 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service1 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport1,
      budget: const ContextBudget(16384),
      auditCheckpoints: store1,
    );
    final chat1 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '核查全文';
    addTearDown(chat1.dispose);
    final audit1 = DocumentAudit(local: false);
    await chat1.send(model, service1, audit: audit1);
    final savedOffset = audit1.semantic!.nextOffset;
    expect(savedOffset, greaterThan(0));
    expect(audit1.complete, isFalse);

    // Verify on-disk checkpoint contains neither raw source text nor key.
    final key = AuditCheckpointStore.keyFor(
      workspaceRoot: workspace.store.root.absolute.path,
      relativePath: 'manual.md',
      start: 0,
      end: raw.length,
      prompt: '核查全文',
    );
    final diskFile = File('${checkpointDir.path}/$key.json');
    expect(await diskFile.exists(), isTrue);
    final diskRaw = await diskFile.readAsString();
    expect(diskRaw, isNot(contains('UNIQUE_SOURCE_SENTINEL')));
    expect(diskRaw, isNot(contains('synthetic-secret-key')));

    // Process 2: fresh store, fresh audit, auto-continue resumes at savedOffset.
    final store2 = AuditCheckpointStore(checkpointDir);
    final transport2 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service2 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport2,
      budget: const ContextBudget(16384),
      auditCheckpoints: store2,
    );
    final chat2 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '核查全文';
    addTearDown(chat2.dispose);
    final audit2 = DocumentAudit(local: false, autoContinue: true);
    await chat2.send(model, service2, audit: audit2);
    expect(transport2.packets.first['start'], savedOffset);
    expect(audit2.complete, isTrue);
    expect(audit2.semantic!.facts, contains('checked-0'));
    expect(audit2.semantic!.nextOffset, raw.length);
    // Checkpoint is deleted after completion.
    expect(await diskFile.exists(), isFalse);

    // Corrupted checksum or modified content is safely ignored.
    final hash = sha256.convert(utf8.encode(raw)).toString();
    final pHash = AuditCheckpointStore.promptHash('核查全文');
    await store2.save(
      key,
      audit1.semantic!.toCheckpointJson(
        path: 'manual.md',
        contentHash: hash,
        promptHash: pHash,
      ),
    );
    expect(
      SemanticAudit.fromCheckpointJson(
        (await store2.load(key))!,
        text: '${raw}EDITED',
        path: 'manual.md',
        contentHash: sha256.convert(utf8.encode('${raw}EDITED')).toString(),
        promptHash: pHash,
      ),
      isNull,
    );
    expect(
      SemanticAudit.fromCheckpointJson(
        (await store2.load(key))!,
        text: raw,
        path: 'manual.md',
        contentHash: hash,
        promptHash: AuditCheckpointStore.promptHash('检查另一个问题'),
      ),
      isNull,
    );
    await diskFile.writeAsString(
      '{"version":1,"sha256":"bad","checkpoint":{}}',
    );
    expect(await store2.load(key), isNull);
  });

  test('AG08 different semantic audit question starts from 0 instead of reusing another task checkpoint', () async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    final checkpointDir = Directory(
      '${workspace.container.path}/audit-checkpoints-task-isolation',
    );
    final raw =
        '# One\n${'a' * 15000}\n# Two\n${'b' * 15000}\n# Three\n${'c' * 12000}';
    await workspace.store.import('manual.md', utf8.encode(raw));
    final source = SourceTextController(
      await workspace.store.open('manual.md'),
    );
    final doc = await LiveDocumentController.create(source);
    final registry = _Registry();
    final model = _model();
    addTearDown(() {
      registry.dispose();
      doc.dispose();
      source.dispose();
      source.session.dispose();
    });

    // Task 1: check amounts, run 1 step and save checkpoint.
    final store = AuditCheckpointStore(checkpointDir);
    final transport1 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service1 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport1,
      budget: const ContextBudget(16384),
      auditCheckpoints: store,
    );
    final chat1 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '检查金额';
    addTearDown(chat1.dispose);
    final audit1 = DocumentAudit(local: false);
    await chat1.send(model, service1, audit: audit1);
    final firstEnd = audit1.semantic!.nextOffset;
    expect(firstEnd, greaterThan(0));
    expect(firstEnd, lessThan(raw.length));

    // Task 2: new question on same unchanged file MUST start from 0.
    final transport2 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service2 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport2,
      budget: const ContextBudget(16384),
      auditCheckpoints: AuditCheckpointStore(checkpointDir),
    );
    final chat2 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '检查第一节日期';
    addTearDown(chat2.dispose);
    final audit2 = DocumentAudit(local: false);
    await chat2.send(model, service2, audit: audit2);
    expect(transport2.packets.first['start'], 0);

    // Task 1 resumed with normalized whitespace STILL resumes from firstEnd.
    final transport3 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service3 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport3,
      budget: const ContextBudget(16384),
      auditCheckpoints: AuditCheckpointStore(checkpointDir),
    );
    final chat3 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '  检查金额  ';
    addTearDown(chat3.dispose);
    final audit3 = DocumentAudit(local: false, autoContinue: true);
    await chat3.send(model, service3, audit: audit3);
    expect(transport3.packets.first['start'], firstEnd);
    expect(audit3.complete, isTrue);
  });

  test('AG08 stalled audit does not persist a dead checkpoint and restarts cleanly from 0', () async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    final checkpointDir = Directory(
      '${workspace.container.path}/audit-checkpoints-stalled',
    );
    final raw =
        '# One\n${'a' * 15000}\n# Two\n${'b' * 15000}\n# Three\n${'c' * 12000}';
    await workspace.store.import('manual.md', utf8.encode(raw));
    final source = SourceTextController(
      await workspace.store.open('manual.md'),
    );
    final doc = await LiveDocumentController.create(source);
    final registry = _Registry();
    final model = _model();
    addTearDown(() {
      registry.dispose();
      doc.dispose();
      source.dispose();
      source.session.dispose();
    });

    // Run 1: invalid range reply stalls the audit.
    final badTransport = _ScriptedTransport(
      (packet, _) async => ModelTurn(
        jsonEncode({
          'start': 999,
          'end': 1000,
          'facts': ['wrong range'],
          'pending': const <String>[],
          'resolved': const <String>[],
        }),
        inputTokens: 100,
        totalTokens: 130,
      ),
    );
    final service1 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: badTransport,
      budget: const ContextBudget(16384),
      auditCheckpoints: AuditCheckpointStore(checkpointDir),
    );
    final chat1 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '核查全文';
    addTearDown(chat1.dispose);
    final audit1 = DocumentAudit(local: false);
    await chat1.send(model, service1, audit: audit1);
    expect(audit1.stalled, isTrue);
    expect(audit1.canContinue, isFalse);

    // Run 2 after restart: starts cleanly from 0 and dispatches requests.
    final okTransport = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service2 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: okTransport,
      budget: const ContextBudget(16384),
      auditCheckpoints: AuditCheckpointStore(checkpointDir),
    );
    final chat2 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '核查全文';
    addTearDown(chat2.dispose);
    final audit2 = DocumentAudit(local: false, autoContinue: true);
    await chat2.send(model, service2, audit: audit2);
    expect(okTransport.packets, isNotEmpty);
    expect(okTransport.packets.first['start'], 0);
    expect(audit2.stalled, isFalse);
    expect(audit2.complete, isTrue);

    // Even if a stalled checkpoint is already on disk, loading discards it.
    final store = AuditCheckpointStore(checkpointDir);
    final key = AuditCheckpointStore.keyFor(
      workspaceRoot: workspace.store.root.absolute.path,
      relativePath: 'manual.md',
      start: 0,
      end: raw.length,
      prompt: '核查全文',
    );
    final hash = sha256.convert(utf8.encode(raw)).toString();
    await store.save(
      key,
      audit1.semantic!.toCheckpointJson(
        path: 'manual.md',
        contentHash: hash,
        promptHash: AuditCheckpointStore.promptHash('核查全文'),
      ),
    );
    final transport3 = _ScriptedTransport(
      (packet, _) async => _okReply(packet, input: 100, total: 140),
    );
    final service3 = fixtureChatService(
      models: registry,
      currentStore: () => workspace.store,
      document: (_) async => doc,
      transport: transport3,
      budget: const ContextBudget(16384),
      auditCheckpoints: store,
    );
    final chat3 = ChatSession(workspace.store.root.absolute.path)
      ..updateIndex(['manual.md'])
      ..attach('manual.md')
      ..draft.text = '核查全文';
    addTearDown(chat3.dispose);
    final audit3 = DocumentAudit(local: false, autoContinue: true);
    await chat3.send(model, service3, audit: audit3);
    expect(transport3.packets, isNotEmpty);
    expect(transport3.packets.first['start'], 0);
    expect(audit3.complete, isTrue);
  });
}
