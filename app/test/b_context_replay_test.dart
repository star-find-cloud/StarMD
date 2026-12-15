import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'support/isolated_workspace.dart';

const _path = 'history.md';
// AG04: tokens and wire bytes are separate caps. An 8K window leaves 6,144
// tokens for input, so the pages below overflow it and older ones are omitted.
const _budget = ContextBudget(8192);
// Fourteen reads of a three-page document, the last one rereading the first.
const _offsets = [
  0, 512, 1024, 1536, 2048, 2560, 3072, 3584, 4096, //
  256, 1280, 2304, 3328, 0,
];
const _separator = '\n\nAuthorized context (JSON data):\n';

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  int epoch = 1;
  void revoke() {
    epoch++;
    notifyListeners();
  }

  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String keyFor(ModelConfig config) => 'fake';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => epoch;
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

class _Wire {
  _Wire(List<int> data)
    : bytes = data.length,
      payload = jsonDecode(utf8.decode(data)) as Map;
  final int bytes;
  final Map payload;
  bool get responses => payload.containsKey('input');
  List<Map> get messages =>
      ((payload['messages'] ?? payload['input']) as List).cast<Map>();
  List<Map> get results => messages
      .where((m) => m['role'] == 'tool' || m['type'] == 'function_call_output')
      .toList();
  Map get context => jsonDecode(
    (messages.lastWhere((m) => m['role'] == 'user')['content'] as String)
        .split(_separator)
        .last,
  ) as Map;
  Map result(int i) =>
      jsonDecode((results[i]['content'] ?? results[i]['output']) as String)
          as Map;

  void checkPairs(int round) {
    final calls = <String>[];
    final traces = <String>[];
    for (final item in messages) {
      if (item['type'] == 'function_call') calls.add(item['call_id'] as String);
      if (item['type'] == 'reasoning') {
        traces.add(item['encrypted_content'] as String);
      }
      for (final call in item['tool_calls'] as List? ?? []) {
        calls.add(call['id'] as String);
        traces.add(item['reasoning_content'] as String);
      }
    }
    final ids = [for (var i = 0; i < round; i++) 'page-$i'];
    expect(calls, ids);
    expect(results.map((r) => r['tool_call_id'] ?? r['call_id']), ids);
    expect(traces, ids.map((id) => 'trace-$id'));
  }
}

class _Harness {
  final requests = <_Wire>[];
  late String Function(_Wire) respond;
  ModelHttpTransport get transport =>
      ModelHttpTransport(clientFactory: () => _Client(this));
}

class _Client implements HttpClient {
  _Client(this.harness);
  final _Harness harness;
  @override
  set connectionTimeout(Duration? timeout) {}
  @override
  Future<HttpClientRequest> postUrl(Uri url) async => _Request(harness);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  @override
  ContentType? contentType;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.harness);
  final _Harness harness;
  final _data = <int>[];
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  void add(List<int> data) => _data.addAll(data);
  @override
  Future<HttpClientResponse> close() async {
    final wire = _Wire(_data);
    harness.requests.add(wire);
    return _Response(harness.respond(wire));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.body);
  final String body;
  @override
  int get statusCode => 200;
  @override
  final headers = _Headers()..contentType = ContentType('text', 'event-stream');
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(utf8.encode(body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _sse(Map<String, Object> delta, String? finish, {bool done = true}) {
  final event = jsonEncode({
    'choices': [
      {'delta': delta, 'finish_reason': finish},
    ],
  });
  return 'data: $event\n\n${done ? 'data: [DONE]\n\n' : ''}';
}

String _read(String id, int offset, {bool done = true}) => _sse(
  {
    'reasoning_content': 'trace-$id',
    'tool_calls': [
      {
        'index': 0,
        'id': id,
        'type': 'function',
        'function': {
          'name': 'read_markdown',
          'arguments': jsonEncode({'path': _path, 'offset': offset}),
        },
      },
    ],
  },
  'tool_calls',
  done: done,
);

String _answer() => _sse({'content': 'Synthetic completion.'}, 'stop');

String _responses(String id, int? offset) {
  final event = jsonEncode({
    'type': 'response.completed',
    'response': {
      'status': 'completed',
      'output': [
        if (offset != null) ...[
          {'type': 'reasoning', 'encrypted_content': 'trace-$id'},
          {
            'type': 'function_call',
            'call_id': id,
            'name': 'read_markdown',
            'arguments': jsonEncode({'path': _path, 'offset': offset}),
          },
        ] else
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': 'Synthetic completion.'},
            ],
          },
      ],
    },
  });
  return 'data: $event\n\n';
}

List<ChatMessage> _history(int count) => [
  for (var turn = 1; turn <= count; turn++) ...[
    ChatMessage(
      ChatRole.user,
      'question-$turn 😀 ${'x' * 950}\n${switch (turn) {
        1 => '@history.md 约定用英文',
        2 => '待办 A 核对安装链接',
        3 => '待办 B 补卸载说明',
        4 => '决定用蓝色，仅举例，不采用',
        5 => '引用 history.md#buried 安装原句',
        6 => '决定改用简体中文，替代英文',
        7 => '决定保留所有命令原样',
        _ when turn == count => '代号松针-47',
        _ => 'question-end-$turn',
      }}',
    ),
    ChatMessage(
      ChatRole.assistant,
      'answer-$turn 字 ${'y' * 950} answer-end-$turn',
      review: switch (turn) {
        2 => 'edit proposed',
        3 => 'edit rejected',
        4 => 'edit applied to draft',
        _ => 'none',
      },
    ),
  ],
];

Matcher _failure(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  late IsolatedWorkspace fixture;
  late _Registry models;
  late LiveDocumentController document;
  late _Harness fake;
  final pages = [for (var i = 0; i < 3; i++) 'PAGE-$i-${'字' * 2041}'];
  AiRequestService service([ContextBudget budget = _budget]) =>
      AiRequestService(
        models: models,
        currentStore: () => fixture.store,
        document: (path) async {
          expect(path, _path);
          return document;
        },
        budget: budget,
        transport: fake.transport,
      );

  ChatRequest request(
    List<ChatMessage> history, {
    String? prompt,
    ModelProtocol protocol = ModelProtocol.chatCompletions,
  }) => ChatRequest(
    workspace: fixture.store.root.absolute.path,
    model: ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'Replay',
      model: 'fixture',
      endpoint: 'https://example.invalid/v1',
      protocol: protocol,
    ),
    paths: [_path],
    prompt: prompt ?? '核对安装末段原句',
    history: history,
  );

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    models = _Registry();
    await fixture.store.import(_path, utf8.encode(pages.join()));
    document = await LiveDocumentController.create(
      SourceTextController(await fixture.store.open(_path)),
    );
    fake = _Harness();
  });

  tearDown(() async {
    final source = document.source;
    document.dispose();
    source.dispose();
    source.session.dispose();
    models.dispose();
    await fixture.dispose();
  });

  for (final turns in [10, 50, 200]) {
    for (final protocol in ModelProtocol.values) {
      test('$turns pairs ${protocol.name} wire, omission and reread', () async {
        final history = _history(turns);
        final req = request(history, protocol: protocol);
        final responder = service();
        final samples = <int>[];
        var peak = 0;
        fake.respond = (wire) {
          final round = fake.requests.length - 1;
          final offset = round < _offsets.length ? _offsets[round] : null;
          final id = 'page-$round';
          if (wire.responses) return _responses(id, offset);
          return offset == null ? _answer() : _read(id, offset);
        };
        final sampleCount = protocol == ModelProtocol.chatCompletions ? 20 : 1;
        for (var i = -1; i < sampleCount; i++) {
          fake.requests.clear();
          final clock = Stopwatch()..start();
          final reply = await responder.respond(
            req,
            ChatCancellation(),
            (_) {},
          );
          clock.stop();
          if (i >= 0) samples.add(clock.elapsedMicroseconds);
          final rss = ProcessInfo.currentRss;
          if (rss > peak) peak = rss;
          expect(reply.text, 'Synthetic completion.');
          expect(reply.proposals, isEmpty);
          expect(fake.requests, hasLength(_offsets.length + 1));
          for (final (round, wire) in fake.requests.indexed) {
            expect(
              wire.bytes,
              lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes),
            );
            expect(
              _budget.estimate(wire.payload),
              lessThanOrEqualTo(_budget.inputTokens),
            );
            expect(wire.context['earlier_turns'], isNotNull);
            final text = jsonEncode(wire.payload);
            for (final marker in [
              '核对安装末段原句',
              'history.md#buried',
              '决定改用简体中文',
              '决定保留所有命令原样',
              '待办 A 核对安装链接',
              '待办 B 补卸载说明',
              '代号松针-47',
              'edit proposed',
              'edit rejected',
              'edit applied to draft',
            ]) {
              expect(
                text.contains(marker),
                isTrue,
                reason: 'round $round lost $marker',
              );
            }
            expect(text.contains('约定用英文'), isFalse);
            for (final message in history.skip(history.length - 2)) {
              expect(
                wire.messages.any((m) => m['content'] == message.text),
                isTrue,
              );
            }
            wire.checkPairs(round);
            for (var j = 0; j < round; j++) {
              final result = wire.result(j);
              expect(result['offset_utf16'], _offsets[j]);
              expect(result['path'], _path);
              expect(result['version'], document.source.session.revision);
              expect(result['range_utf16'], [0, pages.join().length]);
              expect(result['source'], 'saved_file');
              if (result['status'] == 'page_omitted_for_budget') {
                expect(j, lessThan(round - 1));
                expect(result.containsKey('content'), isFalse);
                expect(result.containsKey('following_context'), isFalse);
              } else {
                expect(result['status'], 'ok');
                // AG02: a page follows the byte budget, so only its start is
                // fixed by the requested offset, never its length.
                expect(
                  result['content'] as String,
                  startsWith(
                    pages.join().substring(_offsets[j], _offsets[j] + 256),
                  ),
                );
              }
            }
          }
          final last = fake.requests.last;
          expect(last.result(0)['status'], 'page_omitted_for_budget');
          expect(
            last.result(_offsets.length - 1)['content'] as String,
            startsWith(pages.join().substring(0, 256)),
          );
        }
        if (samples.length == 20) {
          samples.sort();
          // Synthetic host metrics only, no user or model content.
          // ignore: avoid_print
          print(
            'B3 turns=$turns warmup=1 samples=20 medianUs=${(samples[9] + samples[10]) / 2} '
            'p95Us=${samples[18]} sampledPeakRssBytes=$peak processPeakRssBytes=${ProcessInfo.maxRss} '
            'wireBytes=${fake.requests.map((r) => r.bytes).toList()}',
          );
        }
      }, timeout: const Timeout(Duration(minutes: 2)));
    }
  }

  test('explicit revisions remove only the uniquely named items, even from the recent suffix', () {
    final history = _history(50);
    const change = '撤销命令原样要求，A 已完成';
    final updated = [
      ...history,
      const ChatMessage(ChatRole.user, change),
      const ChatMessage(ChatRole.assistant, 'ok'),
    ];
    for (final digest in [
      HistoryDigest(updated),
      HistoryDigest(history, prompt: change),
    ]) {
      final summary = jsonEncode(
        digest.summarize(history.length, compact: true),
      );
      expect(summary, contains('决定改用简体中文'));
      expect(summary, contains('待办 B'));
      expect(summary, isNot(contains('约定用英文')));
      expect(summary, isNot(contains('决定保留所有命令原样')));
      expect(summary, isNot(contains('待办 A')));
      expect(summary, isNot(contains('蓝色')));
    }
  });
  test('ambiguous cancellation cannot erase either independent item', () {
    const history = [
      ChatMessage(ChatRole.user, '决定保留章节编号；决定保留章节顺序'),
      ChatMessage(ChatRole.assistant, '决定改用法语'),
      ChatMessage(ChatRole.user, '撤销章节要求'),
      ChatMessage(ChatRole.assistant, 'ok'),
    ];
    final summary = jsonEncode(historyDigest(history, 4));
    expect(summary, contains('章节编号'));
    expect(summary, contains('章节顺序'));
    expect(summary, contains('unresolved_update'));
    expect(summary, isNot(contains('改用法语')));
  });
  test('mandatory evidence and huge prompt fail before any dispatch', () async {
    for (final req in [
      request(_history(10), prompt: '字' * 20000),
      request([
        ChatMessage(ChatRole.user, '决定保留${'字' * 20000}'),
        const ChatMessage(ChatRole.assistant, 'ok'),
        ..._history(10),
      ]),
    ]) {
      await expectLater(
        service().respond(req, ChatCancellation(), (_) {}),
        throwsA(_failure(AppErrorCode.modelContextTooLarge)),
      );
      expect(fake.requests, isEmpty);
    }
  });
  test(
    'AG04 a late page fits the room left; retry starts with no tool trace',
    () async {
      final budget = ContextBudget(13096);
      fake.respond = (wire) => fake.requests.length <= 3
          ? _read('page-${wire.results.length}', wire.results.length * 1024)
          : _answer();
      final req = request(_history(50));
      final reply = await service(budget)
          .respond(req, ChatCancellation(), (_) {});
      expect(reply.text, 'Synthetic completion.');
      expect(fake.requests, hasLength(4));
      for (final wire in fake.requests) {
        expect(
          wire.bytes,
          lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes),
        );
        expect(
          budget.estimate(wire.payload),
          lessThanOrEqualTo(budget.inputTokens),
        );
      }
      // Each page reached the model with its body. An older one may later
      // keep only its locator, but the newest is never dropped.
      for (final (round, request) in fake.requests.indexed) {
        final pages = [
          for (final result in request.results)
            jsonDecode(result['content'] as String) as Map,
        ];
        if (round == 0) {
          expect(pages, isEmpty);
          continue;
        }
        expect(pages.last['status'], 'ok');
        expect(
          utf8.encode(jsonEncode(pages.last['content'] as String)).length,
          lessThanOrEqualTo(ModelHttpTransport.maxRequestBytes ~/ 4),
        );
      }
      expect(fake.requests[1].results, hasLength(1));
      expect(fake.requests.last.results, hasLength(3));
      fake.respond = (_) => _answer();
      await service().respond(req, ChatCancellation(), (_) {});
      expect(fake.requests.last.results, isEmpty);
    },
  );
  test(
    'AG06 third identical batch is paired and blocked before tool-free wrap-up',
    () async {
      fake.respond = (wire) {
        final round = fake.requests.length - 1;
        wire.checkPairs(round);
        // AG06: two identical pages confirm the repetition. Rounds 3 and 4
        // are refused locally while the tools stay on.
        if (round < 4) return _read('page-$round', 0);
        expect(wire.payload.containsKey('tools'), isFalse);
        expect(wire.result(1)['status'], 'ok');
        expect(wire.result(2)['status'], 'repeated_call_blocked');
        expect(wire.result(3)['status'], 'repeated_call_blocked');
        expect(wire.result(3)['hint'], isA<String>());
        return _answer();
      };
      await service().respond(
        request(_history(50)),
        ChatCancellation(),
        (_) {},
      );
      expect(fake.requests, hasLength(5));
    },
  );
  for (final failure in [
    AppErrorCode.modelStreamInterrupted,
    AppErrorCode.credentialScopeChanged,
    AppErrorCode.operationCancelled,
  ]) {
    test(
      '$failure prevents incomplete or stale reread from continuing',
      () async {
        final cancel = ChatCancellation();
        fake.respond = (_) {
          if (failure == AppErrorCode.credentialScopeChanged) models.revoke();
          if (failure == AppErrorCode.operationCancelled) cancel.cancel();
          return _read(
            'page-0',
            0,
            done: failure != AppErrorCode.modelStreamInterrupted,
          );
        };
        await expectLater(
          service().respond(request(_history(50)), cancel, (_) {}),
          throwsA(_failure(failure)),
        );
        expect(fake.requests, hasLength(1));
      },
    );
  }
}
