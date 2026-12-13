import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

const _memo = 'doc/memo.md';
const _wholeQuestion = '通读全文，分析当前阻塞点';

ModelConfig _model({int? contextTokens}) => ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Gateway',
  model: 'unknown-model',
  endpoint: 'https://example.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
  contextTokens: contextTokens,
);

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  /// Window the provider directory would report for this model.
  int? catalogWindow;

  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name, contextTokens: catalogWindow);
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String? historyIdentityFor(ModelConfig config) => null;
  @override
  String keyFor(ModelConfig config) => 'synthetic';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => 1;
  @override
  Future<String> requestKey(ModelConfig config) async => 'synthetic';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _Transport extends ModelHttpTransport {
  final requests = <List<Map<String, Object?>>>[];
  List<ModelTool> offeredTools = [];
  int? outputTokens;
  ModelTurn Function(List<Map<String, Object?>> messages, int round)? next;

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
    requests.add([
      for (final message in messages) Map<String, Object?>.of(message),
    ]);
    offeredTools = tools;
    this.outputTokens = outputTokens;
    return next?.call(messages, requests.length) ?? const ModelTurn('done');
  }
}

List<Map<String, Object?>> _results(List<Map<String, Object?>> messages) => [
  for (final message in messages)
    if (message['role'] == 'tool')
      (jsonDecode(message['content'] as String) as Map).cast(),
];

List<ChatMessage> _history(int pairs, int size) => [
  for (var i = 0; i < pairs; i++) ...[
    ChatMessage(ChatRole.user, 'question $i ${'x' * size}'),
    const ChatMessage(ChatRole.assistant, 'answer'),
  ],
];

ModelTurn _reads(List<(String, int)> reads) {
  final calls = [
    for (final (path, offset) in reads)
      ModelToolCall(
        'read-$path-$offset',
        'read_markdown',
        jsonEncode({'path': path, 'offset': offset}),
      ),
  ];
  return ModelTurn(
    '',
    calls: calls,
    continuation: [
      {
        'role': 'assistant',
        'content': null,
        'tool_calls': [for (final call in calls) call.chatItem],
      },
    ],
  );
}

Matcher _failure(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('AG04 estimate', () {
    test('CJK and ASCII text is not over-estimated threefold', () {
      for (final text in [
        'StarMD 是一款 Markdown 编辑器。\n' * 200,
        'plain ascii words and punctuation.\n' * 200,
        '中文' * 2000,
      ]) {
        final payload = {'role': 'user', 'content': text};
        final encoded = jsonEncode(payload);
        var units = 0, wide = 0;
        for (var i = 0; i < encoded.length; i++) {
          units++;
          if (encoded.codeUnitAt(i) >= 0x80) wide++;
        }
        final tokens = const ContextBudget(32768).estimate(payload);
        // ASCII allows three characters per token, every other unit is one.
        expect(tokens, wide + (units - wide + 2) ~/ 3, reason: text);
        final bytes = utf8.encode(encoded).length;
        // The former estimate was one token per UTF-8 byte.
        expect(tokens, lessThan(bytes ~/ 2), reason: text);
        expect(tokens, greaterThanOrEqualTo(bytes ~/ 3 - 1));
      }
    });

    test('the 2 MiB body limit measures real bytes, not estimates', () {
      final cjk = {'role': 'user', 'content': '字' * 800000};
      final encoded = jsonEncode(cjk);
      final bytes = utf8.encode(encoded).length;
      expect(ContextBudget.wireBytes(encoded), bytes);
      final million = ContextBudget.forModel(1000000);
      // The tokens fit a 1M window while the body exceeds the transport cap.
      expect(million.estimate(cjk), lessThan(million.inputTokens));
      expect(
        ContextBudget.wireBytes(encoded),
        greaterThan(ModelHttpTransport.maxRequestBytes),
      );
      final small = {'role': 'user', 'content': 'x' * 1000};
      expect(
        ContextBudget.wireBytes(jsonEncode(small)),
        utf8.encode(jsonEncode(small)).length,
      );
    });
  });

  group('AG04 budget', () {
    test('an unknown model falls back to a 32K window', () {
      expect(ContextBudget.defaultWindowTokens, 32768);
      expect(ContextBudget.forModel(null).windowTokens, 32768);
      expect(ContextBudget.forModel(65536).windowTokens, 65536);
    });

    test('the output reserve scales with the window', () {
      for (final (window, reserve) in [
        (8192, 2048),
        (16384, 2048),
        (32768, 3277),
        (40960, 4096),
        (131072, 4096),
        (1000000, 4096),
      ]) {
        final budget = ContextBudget(window);
        expect(budget.responseTokens, reserve, reason: 'window $window');
        expect(budget.inputTokens, window - reserve);
      }
      final fixed = ContextBudget(16384, outputTokens: 1000);
      expect(fixed.responseTokens, 1000);
      expect(fixed.inputTokens, 15384);
    });
  });

  group('AG04 declared window', () {
    test('contextTokens round-trips and old records stay valid', () {
      final model = _model(contextTokens: 65536);
      expect(model.toJson()['contextTokens'], 65536);
      expect(ModelConfig.fromJson(model.toJson()).contextTokens, 65536);
      final legacy = _model().toJson()..remove('contextTokens');
      expect(legacy, isNot(contains('contextTokens')));
      final restored = ModelConfig.fromJson(legacy);
      expect(restored.contextTokens, isNull);
      expect(restored.toJson(), isNot(contains('contextTokens')));
      for (final valid in [4096, 10000000]) {
        expect(_model(contextTokens: valid).contextTokens, valid);
      }
      for (final invalid in [4095, 10000001, -1]) {
        expect(
          () => _model(contextTokens: invalid),
          throwsA(_failure(AppErrorCode.invalidInput)),
        );
      }
      expect(
        _model(contextTokens: 65536).withCredential(false).contextTokens,
        65536,
      );
      expect(
        _model(contextTokens: 65536).withCredential(true).contextTokens,
        65536,
      );
      expect(
        _model(contextTokens: 65536).withModel('other', 'Other').contextTokens,
        65536,
      );
    });

    test('a declared window survives a reload of the settings file', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final file = File('${fixture.container.path}/settings.json');
      final first = ModelRegistry(PreferencesStore(file));
      await first.load();
      await first.put(_model(contextTokens: 8192));
      first.dispose();
      final second = ModelRegistry(PreferencesStore(file));
      await second.load();
      addTearDown(second.dispose);
      expect(second.value.models.single.contextTokens, 8192);
    });
  });

  late IsolatedWorkspace fixture;
  late _Registry models;
  late _Transport transport;
  final controllers = <String, LiveDocumentController>{};

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    controllers.clear();
    models = _Registry();
    transport = _Transport();
    await fixture.store.createDirectory('doc');
  });

  tearDown(() async {
    for (final controller in controllers.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    models.dispose();
    await fixture.dispose();
  });

  AiRequestService service(ContextBudget? budget) => AiRequestService(
    models: models,
    currentStore: () => fixture.store,
    document: (path) async =>
        controllers[path] ??= await LiveDocumentController.create(
          SourceTextController(await fixture.store.open(path)),
        ),
    transport: transport,
    budget: budget,
  );

  ChatRequest request(
    ModelConfig model,
    List<ChatMessage> history, {
    bool folder = false,
    List<String> files = const [_memo],
    String prompt = '分析当前阻塞点',
  }) => ChatRequest(
    workspace: fixture.store.root.absolute.path,
    model: model,
    paths: folder ? const [] : const ['a.md'],
    folder: folder ? '' : null,
    folderPaths: folder ? files : const [],
    prompt: prompt,
    history: history,
  );

  test(
    'AG04 the window resolves from budget, model, catalog, then default',
    () async {
      await fixture.store.import('a.md', utf8.encode('# 标题\n正文'));
      // About 17K tokens: above a 16K window, below the 32K default.
      final medium = _history(20, 3000);
      // About 34K tokens: above the 32K default, below a large catalog entry.
      final large = _history(20, 6000);
      Future<void> run(
        List<ChatMessage> history,
        ModelConfig model,
        ContextBudget? budget,
      ) async {
        transport.requests.clear();
        await service(budget)
            .respond(request(model, history), ChatCancellation(), (_) {});
        expect(transport.requests, hasLength(1));
      }

      // An unknown model without a declaration uses 32K, not 16K.
      await run(medium, _model(), null);
      expect(
        jsonEncode(transport.requests.single),
        isNot(contains('earlier_turns')),
      );
      expect(transport.outputTokens, 3277);
      // The same history does not fit a 16K window.
      await run(medium, _model(), const ContextBudget(16384));
      expect(jsonEncode(transport.requests.single), contains('earlier_turns'));
      expect(transport.outputTokens, 2048);
      // The default 32K cannot hold the larger history.
      await run(large, _model(), null);
      expect(jsonEncode(transport.requests.single), contains('earlier_turns'));
      // A catalog entry larger than the default holds it.
      models.catalogWindow = 200000;
      await run(large, _model(), null);
      expect(
        jsonEncode(transport.requests.single),
        isNot(contains('earlier_turns')),
      );
      expect(transport.outputTokens, 4096);
      // An owner declaration outranks the catalog.
      await run(medium, _model(contextTokens: 8192), null);
      expect(jsonEncode(transport.requests.single), contains('earlier_turns'));
      expect(transport.outputTokens, 2048);
      // An injected budget outranks the declaration.
      await run(
        medium,
        _model(contextTokens: 8192),
        const ContextBudget(32768),
      );
      expect(
        jsonEncode(transport.requests.single),
        isNot(contains('earlier_turns')),
      );
      expect(transport.outputTokens, 3277);
    },
  );

  test(
    'AG04 wrap-up keeps only the newest body of pages already read',
    () async {
      await fixture.store.import(_memo, utf8.encode('x' * 80000));
      var reads = 0;
      List<Map<String, Object?>>? tooled, finalRequest;
      transport.next = (messages, _) {
        if (transport.offeredTools.isEmpty) {
          finalRequest = messages;
          return const ModelTurn('final answer');
        }
        final results = _results(messages);
        // No page was dropped while tools were still offered.
        expect(
          results.where((r) => r['status'] != 'ok'),
          isEmpty,
          reason: 'round ${transport.requests.length}',
        );
        tooled = messages;
        // The first plain answer is reminded once, the second ends the reads.
        if (reads >= 8) return const ModelTurn('still reading');
        final batch = [for (var i = 0; i < 4; i++) reads * 5000 + i * 10000];
        reads += 4;
        return _reads([for (final offset in batch) (_memo, offset)]);
      };
      final reply = await service(const ContextBudget(32768)).respond(
        request(_model(), const [], folder: true, prompt: _wholeQuestion),
        ChatCancellation(),
        (_) {},
      );
      expect(reply.text, 'final answer');
      expect(_results(tooled!), hasLength(8));
      final results = _results(finalRequest!);
      expect(results, hasLength(8));
      final kept = results.where((r) => r['status'] == 'ok').toList();
      expect(kept, hasLength(1));
      // The newest page keeps its body for the answer.
      expect(kept.single, same(results.last));
      expect(kept.single['content'], startsWith('x'));
      for (final omitted in results.take(7)) {
        expect(omitted['status'], 'page_omitted_for_budget');
        expect(omitted['path'], _memo);
        expect(omitted['offset_utf16'], isA<int>());
        expect(omitted['range_utf16'], [0, 80000]);
        expect(omitted.containsKey('content'), isFalse);
      }
    },
  );

  test(
    'AG04 wrap-up and overflow keep pages the model has not received',
    () async {
      await fixture.store.import(_memo, utf8.encode('x' * 80000));
      final sizes = <int>[];
      List<Map<String, Object?>>? finalRequest;
      transport.next = (messages, _) {
        final results = _results(messages);
        if (results.isNotEmpty) {
          final page = results.last;
          sizes.add((page['content'] as String?)?.length ?? 0);
        }
        if (transport.offeredTools.isEmpty) {
          finalRequest = messages;
          return const ModelTurn('final answer');
        }
        // Two pages per round until the tool rounds are exhausted.
        return _reads([
          for (final n in [0, 50]) (_memo, results.length * 100 + n),
        ]);
      };
      final reply = await service(const ContextBudget(16384)).respond(
        request(_model(), const [], folder: true),
        ChatCancellation(),
        (_) {},
      );
      expect(reply.text, 'final answer');
      final results = _results(finalRequest!);
      // The last batch was never sent before, so both of its pages arrive.
      expect(
        results.sublist(results.length - 2).every((r) => r['status'] == 'ok'),
        isTrue,
      );
      expect(
        (results[results.length - 1]['content'] as String).isNotEmpty,
        isTrue,
      );
      expect(
        results.any((r) => r['status'] == 'page_omitted_for_budget'),
        isTrue,
      );
      // Pages shrink with the room left in the window.
      expect(sizes.toSet().length, greaterThan(1));
    },
  );

  test('AG04 a 1M window still compresses history above the 2 MiB body', () async {
    await fixture.store.import('a.md', utf8.encode('# 标题\n正文'));
    // 2.4M ASCII characters: about 690K tokens, over the transport's byte cap.
    final history = _history(40, 60000);
    await service(const ContextBudget(1000000))
        .respond(request(_model(), history), ChatCancellation(), (_) {});
    final sent = transport.requests.single;
    final encoded = jsonEncode(
      ModelHttpTransport.wirePayload(
        _model(),
        sent,
        transport.offeredTools,
        null,
      ),
    );
    expect(jsonEncode(sent), contains('earlier_turns'));
    expect(
      ContextBudget.wireBytes(encoded),
      lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes),
    );
    expect(
      ContextBudget.estimateJson(encoded),
      lessThanOrEqualTo(const ContextBudget(1000000).inputTokens),
    );
  });

  test('AG04 the 2 MiB body trims old pages before the token window', () async {
    const size = 800000;
    const files = ['doc/a.md', 'doc/b.md', 'doc/c.md'];
    for (final (i, path) in files.indexed) {
      await fixture.store.import(
        path,
        utf8.encode(String.fromCharCode(97 + i) * size),
      );
    }
    const budget = ContextBudget(1000000);
    List<Map<String, Object?>>? before, after;
    transport.next = (messages, round) {
      if (round == 3) before = messages;
      if (round == 4) after = messages;
      if (transport.offeredTools.isEmpty || round > 3) {
        return const ModelTurn('done');
      }
      // Rounds 1 and 2 fill most of the body with two files. Round 3 adds a
      // third file in one batch.
      final offsets = switch (round) {
        1 || 2 => [0, 100000, 500000],
        _ => [0, 100000, 200000, 400000],
      };
      return _reads([for (final o in offsets) (files[round - 1], o)]);
    };
    final reply = await service(budget).respond(
      request(
        _model(),
        const [],
        folder: true,
        files: files,
        prompt: '查一下安装命令',
      ),
      ChatCancellation(),
      (_) {},
    );
    expect(reply.text, 'done');
    expect(transport.requests, hasLength(4));
    String encoded(List<Map<String, Object?>> items) => jsonEncode(
      ModelHttpTransport.wirePayload(
        _model(),
        items,
        transport.offeredTools,
        null,
      ),
    );
    for (final items in transport.requests) {
      expect(
        ContextBudget.wireBytes(encoded(items)),
        lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes),
      );
      expect(
        ContextBudget.estimateJson(encoded(items)),
        lessThanOrEqualTo(budget.inputTokens),
      );
    }
    // Nothing was trimmed until the body, not the token window, overflowed.
    expect(_results(before!).every((r) => r['status'] == 'ok'), isTrue);
    final earlier = before!, later = after!;
    final untrimmed = [...earlier, ...later.skip(earlier.length)];
    expect(
      ContextBudget.estimateJson(encoded(untrimmed)),
      lessThan(budget.inputTokens),
    );
    expect(
      ContextBudget.wireBytes(encoded(untrimmed)),
      greaterThan(ModelHttpTransport.maxRequestBytes),
    );
    // The two files read in earlier rounds keep their locators only.
    for (final page in _results(later).where((r) => r['path'] != files[2])) {
      expect(page['status'], 'page_omitted_for_budget');
      expect(page['offset_utf16'], isA<int>());
      expect(page.containsKey('content'), isFalse);
    }
    // The pages the model has not received yet arrive complete.
    final fresh = _results(later).where((r) => r['path'] == files[2]).toList();
    expect(fresh, hasLength(4));
    for (final page in fresh) {
      expect(page['status'], 'ok');
      expect(page['content'], isNotEmpty);
    }
  });

  test('AG04 32K window shares read budget across 10 and 16 concurrent file reads without overflow', () async {
    const budget = ContextBudget(32768);
    for (final count in [10, 16]) {
      final files = [for (var i = 0; i < count; i++) 'doc/f${count}_$i.md'];
      for (final path in files) {
        await fixture.store.import(path, utf8.encode('a' * 12000));
      }
      transport.requests.clear();
      transport.next = (messages, round) {
        if (round == 1) {
          return _reads([for (final path in files) (path, 0)]);
        }
        if (round == 2) {
          final firstResults = _results(messages);
          expect(firstResults, hasLength(count));
          expect(firstResults.every((r) => r['status'] == 'ok'), isTrue);
          expect(
            firstResults.every((r) => (r['content'] as String).isNotEmpty),
            isTrue,
          );
          final nextBatch = <(String, int)>[
            for (final r in firstResults)
              if ((r['next_offset_utf16'] as int) >= 0)
                (r['path'] as String, r['next_offset_utf16'] as int),
          ];
          if (nextBatch.isNotEmpty) return _reads(nextBatch);
        }
        return const ModelTurn('batch read ok');
      };
      final reply = await service(budget).respond(
        request(
          _model(),
          const [],
          folder: true,
          files: files,
          prompt: '查一下这些文件的开头说明',
        ),
        ChatCancellation(),
        (_) {},
      );
      expect(reply.text, 'batch read ok', reason: '$count files');
      expect(
        transport.requests.length,
        greaterThanOrEqualTo(2),
        reason: '$count files',
      );
      for (final items in transport.requests) {
        final encoded = jsonEncode(
          ModelHttpTransport.wirePayload(
            _model(),
            items,
            transport.offeredTools,
            null,
          ),
        );
        expect(
          ContextBudget.estimateJson(encoded),
          lessThanOrEqualTo(budget.inputTokens),
          reason: '$count files',
        );
        expect(
          ContextBudget.wireBytes(encoded),
          lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes),
          reason: '$count files',
        );
      }
    }
  });
}
