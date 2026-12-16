import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/chat_runtime_fixture.dart';

import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/token_usage.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

class _Interrupted implements ChatResponder {
  final started = Completer<void>();
  int attempts = 0;

  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) emit,
  ) async {
    final report = cancel.beginUsage(230);
    if (++attempts == 1) {
      started.complete();
      await cancel.whenCancelled;
      cancel.check();
    }
    report({'input_tokens': 20, 'output_tokens': 4, 'total_tokens': 24});
    if (attempts == 2) throw const AppError(AppErrorCode.modelOutputLimit);
    return const ChatReply('OK');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fresh = TokenUsage(at: DateTime(2026, 12, 16), bytes: 123);
  const deepseek = {
    'prompt_tokens': 100,
    'prompt_cache_hit_tokens': 70,
    'completion_tokens': 20,
    'completion_tokens_details': {'reasoning_tokens': 12},
    'total_tokens': 120,
  };

  test('usage is a snapshot, not a delta, with subsets counted once', () {
    final chat = fresh
        .reported(deepseek)
        .reported(deepseek)
        .reported({'prompt_tokens': 100, 'completion_tokens': 20})
        .reported({'total_tokens': 120});
    final responses = fresh.reported({
      'input_tokens': 80,
      'input_tokens_details': {'cached_tokens': 15},
      'output_tokens': 12,
      'output_tokens_details': {'reasoning_tokens': 10},
    });
    final totals = UsageTotals([chat, responses]);
    expect(totals.requests, 2);
    expect(totals.input, 180);
    expect(totals.output, 32);
    expect(totals.total, 212);
    expect(totals.cached, 85);
    expect(totals.reasoning, 22);
    expect(
      totals.estimate(inputRate: 2, outputRate: 4, cachedRate: 1),
      closeTo(403 / 1000000, 1e-12),
    );
    expect(TokenUsage.restore(chat.toJson())!.toJson(), chat.toJson());
  });

  test(
    'explicit zero differs from missing usage and bad cache cannot reduce cost',
    () {
      final zero = fresh.reported({
        'prompt_tokens': 0,
        'completion_tokens': 0,
        'total_tokens': 0,
      });
      expect(zero.total, 0);
      expect(UsageTotals([zero, fresh]).unknown, 1);
      final bad = TokenUsage.restore({
        ...fresh.reported(deepseek).toJson(),
        'cached': 1000,
      })!;
      expect(bad.cached, isNull);
      expect(
        UsageTotals([bad]).estimate(inputRate: 1, cachedRate: 0, outputRate: 1),
        isNull,
      );
    },
  );

  test('unknowns, malformed usage and missing cache do not invent savings', () {
    final noCache = fresh.reported({'prompt_tokens': 10, 'total_tokens': 15});
    expect(noCache.output, 5);
    final known = UsageTotals([noCache]);
    expect(known.cached, isNull);
    expect(known.estimate(inputRate: 1, outputRate: 2, cachedRate: .5), isNull);
    expect(
      known.estimate(inputRate: 1, outputRate: 2, cachedRate: 1),
      20 / 1000000,
    );
    final partial = UsageTotals([
      noCache,
      fresh.reported({'prompt_tokens': 7, 'total_tokens': 2}),
      fresh.reported({'prompt_tokens': 'oops', 'total_tokens': null}),
      fresh.reported({'input_tokens': 17}),
    ]);
    expect(partial.unknown, 3);
    expect(partial.missingInput, 2);
    expect(partial.missingOutput, 3);
    expect(partial.input, 27);
    expect(partial.total, 15);
    expect(
      partial.estimate(inputRate: 1, outputRate: 2, cachedRate: 1),
      isNull,
    );
    expect(UsageTotals([fresh]).total, isNull);
  });

  test('cancellation, failed output and retry remain distinct, including after restart', () async {
    final chat = ChatSession('workspace');
    addTearDown(chat.dispose);
    final responder = _Interrupted();
    chat.draft.text = '继续';
    final send = chat.send(modelPreset(ModelProvider.deepseek), responder);
    await responder.started.future;
    chat.cancel();
    await send;
    expect(chat.turns.single.state, ChatTurnState.cancelled);
    await chat.retry(chat.turns.last, responder);
    expect(chat.turns.last.error, AppErrorCode.modelOutputLimit);
    await chat.retry(chat.turns.last, responder);
    expect(chat.turns.last.state, ChatTurnState.complete);
    expect(chat.turns.map((t) => t.usage.single.total), [null, 24, 24]);
    final saved = jsonDecode(jsonEncode(chat.toHistoryJson()));
    final restored = ChatSession.fromHistoryJson(saved);
    addTearDown(restored.dispose);
    final totals = UsageTotals(restored.turns.expand((t) => t.usage));
    expect((totals.requests, totals.unknown, totals.total), (3, 1, 48));
    expect(restored.turns.last.usageModelKey, chat.turns.first.usageModelKey);
    expect(restored.turns.last.attempt, 3);
    expect(restored.recall(restored.turns.last), isTrue);
    expect(UsageTotals(restored.turns.expand((t) => t.usage)).total, 24);
    saved['turns'][0].remove('usage');
    saved['turns'][1]['usage'] = [
      null,
      'bad',
      {'at': '??'},
    ];
    final legacy = ChatSession.fromHistoryJson(saved);
    addTearDown(legacy.dispose);
    expect(legacy.turns[0].usage, isEmpty);
    expect(legacy.turns[1].usage, isEmpty);
    expect(legacy.turns.last.response, 'OK');
  });

  test(
    'real loopback tool traffic counts HTTP and all authorized reads',
    () async {
      final prior = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = prior);
      final server = await ModelServer.create();
      addTearDown(server.close);
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      const path = 'map.md';
      await store.import(path, utf8.encode('# MAP_SENTINEL\n入口在北岸。'));
      final source = SourceTextController(await store.open(path));
      final document = await LiveDocumentController.create(source);
      addTearDown(() {
        document.dispose();
        source.dispose();
        source.session.dispose();
      });
      final models = ModelRegistry(
        PreferencesStore(File('${fixture.container.path}/prefs.json')),
      );
      addTearDown(models.dispose);
      await models.load();
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Local',
        model: 'test',
        endpoint: server.endpoint,
        protocol: ModelProtocol.chatCompletions,
      );
      await models.put(model);
      await models.authorize(model, 'synthetic-secret', remember: false);
      server.handler = (request) async {
        final n = server.bodies.length;
        final read = n <= 3;
        startModelSse(request.response);
        if (read) {
          writeChatTool(
            request.response,
            0,
            'read',
            n == 2 ? {'offset': 1, 'path': path} : {'path': path, 'offset': 1},
          );
        } else {
          writeChatDelta(request.response, 'OK');
        }
        final event = {
          'choices': [
            {'delta': {}, 'finish_reason': read ? 'tool_calls' : 'stop'},
          ],
          'usage': {
            'prompt_tokens': n * 100,
            'completion_tokens': 20,
            'total_tokens': n * 100 + 20,
          },
        };
        request.response.write(
          'data: ${jsonEncode(event)}\n\ndata: [DONE]\n\n',
        );
      };
      final service = fixtureChatService(
        models: models,
        currentStore: () => store,
        document: (_) async => document,
        transport: ModelHttpTransport(clientFactory: server.client),
      );
      final chat = ChatSession(store.root.absolute.path)
        ..chooseFolder('')
        ..updateIndex([path]);
      addTearDown(chat.dispose);
      chat.draft.text = 'Check the map.';
      await chat.send(model, service);
      final turn = chat.turns.single;
      expect(turn.response, 'OK', reason: '${turn.error}');
      expect(server.bodies, hasLength(4));
      expect(
        turn.usage.map((u) => u.bytes),
        server.bodies.map((b) => utf8.encode(jsonEncode(b)).length),
      );
      expect(turn.usage.last.bytes, greaterThan(turn.usage.first.bytes));
      expect(turn.usage.map((u) => u.total), [120, 220, 320, 420]);
      final totals = UsageTotals(turn.usage);
      expect(
        (totals.requests, totals.tools, totals.reads, totals.repeatedReads),
        (4, 3, 3, 0),
      );
      expect(totals.total, 1080);
      final saved = jsonEncode(
        (chat.toHistoryJson()['turns'] as List).single['usage'],
      );
      for (final value in [
        path,
        'synthetic-secret',
        'MAP_SENTINEL',
        'Check the map.',
        server.endpoint,
      ]) {
        expect(saved, isNot(contains(value)));
      }
    },
  );
}
