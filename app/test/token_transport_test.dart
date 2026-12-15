import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';

// Exercise the provider-specific protocol on loopback only.
class _Client extends Fake implements HttpClient {
  _Client(this.server) : client = server.client();
  final ModelServer server;
  final HttpClient client;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  Future<HttpClientRequest> postUrl(Uri url) =>
      client.postUrl(Uri.parse(server.endpoint).replace(path: url.path));

  @override
  void close({bool force = false}) => client.close(force: force);
}

ModelConfig _model({
  ModelProtocol protocol = ModelProtocol.chatCompletions,
  ModelProvider provider = ModelProvider.openai,
  String endpoint = 'https://api.openai.com/v1',
}) => ModelConfig(
  id: ModelConfig.newId(),
  name: 'Synthetic',
  model: 'fixture',
  endpoint: endpoint,
  protocol: protocol,
  provider: provider,
);

void main() {
  test('only official OpenAI Chat requests an extra usage frame', () {
    Map<String, Object?> payload(ModelConfig model) =>
        ModelHttpTransport.wirePayload(model, const [], const [], null);
    expect(payload(_model())['stream_options'], {'include_usage': true});
    for (final model in [
      _model(protocol: ModelProtocol.responses),
      _model(provider: ModelProvider.custom),
      _model(endpoint: 'https://api.openai.com.example/v1'),
      modelPreset(ModelProvider.deepseek),
    ]) {
      expect(payload(model), isNot(contains('stream_options')));
    }
  });

  late ModelServer server;
  late ModelHttpTransport transport;
  late ChatCancellation cancellation;
  late List<int> sizes;
  late List<List<Map?>> reports;
  final responses = _model(protocol: ModelProtocol.responses);
  final deepseek = modelPreset(ModelProvider.deepseek);
  const prompt = [
    {'role': 'user', 'content': '中文 📝'},
  ];
  const chatUsage = {
    'prompt_tokens': 11,
    'prompt_cache_hit_tokens': 4,
    'completion_tokens': 3,
    'total_tokens': 14,
  };
  const responseUsage = {
    'input_tokens': 22,
    'input_tokens_details': {'cached_tokens': 7},
    'output_tokens': 6,
    'total_tokens': 28,
  };

  setUpAll(() async {
    server = await ModelServer.create();
  });
  tearDownAll(() => server.close());
  setUp(() {
    server.bodies.clear();
    server.handler = null;
    sizes = [];
    reports = [];
    cancellation = ChatCancellation(
      onUsage: (bytes) {
        sizes.add(bytes);
        final frames = <Map?>[];
        reports.add(frames);
        return frames.add;
      },
    );
    transport = ModelHttpTransport(clientFactory: () => _Client(server));
  });
  tearDown(() {
    expect(sizes, [
      for (final body in server.bodies) utf8.encode(jsonEncode(body)).length,
    ]);
  });

  Matcher fails(AppErrorCode code) =>
      throwsA(isA<AppError>().having((e) => e.code, 'code', code));
  Future<String> send({ModelConfig? model, String key = 'fixture'}) =>
      transport.send(
        model: model ?? _model(),
        key: key,
        messages: prompt,
        cancellation: cancellation,
        onDelta: (_) {},
      );
  Future<ModelTurn> tools(ModelConfig model) => transport.sendTurn(
    model: model,
    key: 'fixture',
    messages: prompt,
    tools: const [ModelTool('read_markdown', 'Read', {})],
    cancellation: cancellation,
    onDelta: (_) {},
  );
  void write(HttpResponse response, Map<String, Object?> frame) =>
      response.write('data: ${jsonEncode(frame)}\n\n');
  void events(List<Map<String, Object?>> frames, {bool done = true}) {
    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      for (final frame in frames) {
        write(response, frame);
      }
      if (done) response.write('data: [DONE]\n\n');
    };
  }

  const answer = {
    'choices': [
      {
        'delta': {'content': 'ok'},
        'finish_reason': 'stop',
      },
    ],
  };
  Map<String, Object?> completed(Object? usage, Map<String, Object?> output) =>
      {
        'type': 'response.completed',
        'response': {
          'status': 'completed',
          'usage': usage,
          'output': [output],
        },
      };

  test(
    'Chat counts each request once and forwards repeated usage frames',
    () async {
      server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        writeChatTool(response, 0, 'read_markdown', {});
        write(response, {
          'choices': [
            {'delta': {}, 'finish_reason': 'tool_calls'},
          ],
          'usage': chatUsage,
        });
        response.write('data: [DONE]\n\n');
      };
      final turn = await tools(deepseek);
      expect(turn.calls.single.name, 'read_markdown');
      expect((turn.inputTokens, turn.totalTokens), (11, 14));
      events([
        {...answer, 'usage': null},
        {'choices': [], 'usage': chatUsage},
        {'usage': chatUsage},
      ]);
      expect(await send(), 'ok');
      expect(reports, [
        [chatUsage],
        [chatUsage, chatUsage],
      ]);
    },
  );

  test(
    'Responses reports usage on tool calls, failures and incomplete output',
    () async {
      events([
        completed(responseUsage, {
          'type': 'function_call',
          'call_id': 'call_1',
          'name': 'read_markdown',
          'arguments': '{}',
        }),
      ]);
      final turn = await tools(responses);
      expect(turn.calls.single.id, 'call_1');
      expect((turn.inputTokens, turn.totalTokens), (22, 28));
      for (final (type, code) in [
        ('response.failed', AppErrorCode.modelRequestFailed),
        ('response.incomplete', AppErrorCode.modelOutputLimit),
      ]) {
        events([
          {
            'type': type,
            'response': {
              'usage': responseUsage,
              'incomplete_details': {'reason': 'max_output_tokens'},
            },
          },
        ]);
        await expectLater(send(model: responses), fails(code));
      }
      expect(reports, List.filled(3, [responseUsage]));
    },
  );

  test(
    'empty or malformed usage never invalidates otherwise valid text',
    () async {
      const malformed = {
        'prompt_tokens': '11',
        'input_tokens': true,
        'total_tokens': [],
      };
      for (final usage in [
        null,
        'unknown',
        <String, int>{},
        malformed,
        responseUsage,
      ]) {
        events([
          {...answer, 'usage': usage},
        ]);
        expect(await send(), 'ok');
        events([
          completed(usage, {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': 'ok'},
            ],
          }),
        ]);
        expect(await send(model: responses), 'ok');
        expect(
          reports.sublist(reports.length - 2),
          List.filled(2, [if (usage is Map) usage]),
        );
      }
    },
  );

  test('output limit never waits for usage or a closing frame', () async {
    const limit = {
      'choices': [
        {'delta': {}, 'finish_reason': 'length'},
      ],
    };
    events([
      limit,
      {'choices': [], 'usage': chatUsage},
    ]);
    await expectLater(send(), fails(AppErrorCode.modelOutputLimit));
    events([limit], done: false);
    await expectLater(send(), fails(AppErrorCode.modelOutputLimit));
    final release = Completer<void>();
    server.handler = (request) async {
      startModelSse(request.response);
      write(request.response, limit);
      await request.response.flush();
      await release.future;
    };
    try {
      await expectLater(
        send().timeout(const Duration(seconds: 2)),
        fails(AppErrorCode.modelOutputLimit),
      );
    } finally {
      release.complete();
    }
    events([
      {...limit, 'usage': chatUsage},
    ], done: false);
    await expectLater(
      send(model: deepseek),
      fails(AppErrorCode.modelOutputLimit),
    );
    expect(reports, [
      [],
      [],
      [],
      [chatUsage],
    ]);
  });

  test(
    'only dispatched requests count on rejection, timeout and cancellation',
    () async {
      await expectLater(send(key: ''), fails(AppErrorCode.credentialInvalid));
      expect(reports, isEmpty);
      server.handler = (request) async {
        request.response.statusCode = 429;
      };
      await expectLater(send(), fails(AppErrorCode.modelRateLimited));
      final release = Completer<void>();
      server.handler = (request) async {
        startModelSse(request.response);
        write(request.response, {'usage': chatUsage});
        await request.response.flush();
        await release.future;
      };
      transport = ModelHttpTransport(
        clientFactory: () => _Client(server),
        idleTimeout: const Duration(seconds: 1),
      );
      try {
        await expectLater(send(), fails(AppErrorCode.modelTimeout));
        final started = Completer<void>();
        server.handler = (request) async {
          started.complete();
          await release.future;
        };
        final pending = send();
        await started.future;
        cancellation.cancel();
        await expectLater(pending, fails(AppErrorCode.operationCancelled));
        await expectLater(send(), fails(AppErrorCode.operationCancelled));
      } finally {
        release.complete();
      }
      expect(reports, [
        [],
        [chatUsage],
        [],
      ]);
    },
  );
}
