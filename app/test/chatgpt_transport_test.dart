import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_types.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/opencode_session_responses_fixture.dart';
import 'support/model_server.dart';

/// Re-route only the two production HTTPS URIs into the test's isolated server.
class _LoopbackClient extends Fake implements HttpClient {
  _LoopbackClient(this.server) : client = server.client();
  final ModelServer server;
  final HttpClient client;
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    expect(url.toString(), 'https://api.openai.com/v1/models');
    return client.getUrl(Uri.parse('${server.endpoint}/models'));
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    expect(url.toString(), 'https://api.openai.com/v1/responses');
    return client.postUrl(Uri.parse('${server.endpoint}/responses'));
  }

  @override
  void close({bool force = false}) => client.close(force: force);
}

/// Rotation changes the bearer every round; switching also changes the epoch.
class _Accounts extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  String? historyIdentityFor(ModelConfig config) => null;
  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
  int epoch = 7;
  int requests = 0;
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String? keyFor(ModelConfig config) => null;
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => epoch;
  @override
  Future<String> requestKey(ModelConfig config) async =>
      'fixture-${++requests}';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final config = ModelConfig(
    id: ModelConfig.newId(),
    name: 'Test',
    model: 'fixture-model',
    endpoint: 'https://api.openai.com/v1',
    provider: ModelProvider.openai,
    protocol: ModelProtocol.responses,
    chatGptSubscription: true,
    registration: const ChatGptRegistration(
      issuer: 'https://auth.openai.com',
      subject: 'fixture-sub',
      clientId: 'fixture-client',
      hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
    ),
  );
  late ModelServer server;
  late ModelHttpTransport transport;
  late HttpOverrides? previous;
  setUp(() async {
    previous = HttpOverrides.current;
    HttpOverrides.global = RealModelHttpOverrides();
    server = await ModelServer.create();
    transport = ModelHttpTransport(
      clientFactory: () => _LoopbackClient(server),
    );
  });
  tearDown(() async {
    await server.close();
    HttpOverrides.global = previous;
  });

  Map<String, Object> call(
    String id,
    String name,
    Map<String, Object> args, {
    String namespace = 'starmd',
  }) => {
    'type': 'function_call',
    'namespace': namespace,
    'name': name,
    'call_id': id,
    'arguments': jsonEncode(args),
  };
  void completed(HttpResponse response, List<Map<String, Object>> items) {
    startModelSse(response);
    response.write(
      'data: ${jsonEncode({
        'type': 'response.completed',
        'response': {'status': 'completed', 'output': items},
      })}\n\n',
    );
  }

  Map<String, Object> answer(String text) => {
    'type': 'message',
    'content': [
      {'type': 'output_text', 'text': text},
    ],
  };

  test(
    'subscription sends the explicit Responses effort and omits the default',
    () async {
      server.handler = (request) async =>
          completed(request.response, [answer('OK')]);
      for (final effort in ['ultra', null]) {
        await transport.sendTurn(
          model: config,
          key: 'fixture',
          messages: const [
            {'role': 'user', 'content': 'OK'},
          ],
          cancellation: ChatCancellation(),
          onDelta: (_) {},
          effort: effort,
        );
        final body = server.bodies.last;
        if (effort == null) {
          expect(body.containsKey('reasoning'), isFalse);
        } else {
          expect(body['reasoning'], {'effort': effort});
        }
      }
    },
  );

  test('account catalog uses visible slugs and labels in server order and rejects redirects', () async {
    final catalog = ModelCatalogClient(
      clientFactory: () => _LoopbackClient(server),
    );
    server.handler = (r) async {
      r.response.write(
        jsonEncode({
          'models': [
            {
              'id': 'wrong',
              'slug': 'b',
              'display_name': 'Beta',
              'visibility': 'list',
            },
            {'slug': 'private', 'visibility': 'hidden'},
            {'slug': 'a', 'display_name': 'Alpha', 'visibility': 'list'},
            {'slug': 'unlisted'},
          ],
        }),
      );
    };
    final models = await catalog.fetch(config, 'fixture');
    expect(models.map((m) => [m.id, m.name]), [
      ['b', 'Beta'],
      ['a', 'Alpha'],
    ]);
    expect(server.authorizations.single, 'Bearer fixture');
    server.handler = (r) async {
      r.response.statusCode = 307;
      r.response.headers.set('location', '/should-never-receive-a-bearer');
    };
    await expectLater(
      catalog.fetch(config, 'fixture'),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.modelRedirectRejected,
        ),
      ),
    );
    expect(server.paths, ['/v1/models', '/v1/models']);
    server.handler = (r) async {
      r.response.statusCode = 403;
    };
    await expectLater(
      catalog.fetch(config, 'fixture'),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.chatGptCatalogDenied,
        ),
      ),
    );
  });

  const allTools = [
    ModelTool('read', 'Read an authorized file', {
      'path': {'type': 'string'},
    }),
    ModelTool('edit', 'Edit an authorized file', {
      'path': {'type': 'string'},
      'oldString': {'type': 'string'},
      'newString': {'type': 'string'},
    }),
  ];

  const directoryTools = [
    ModelTool('create_directory', 'Create a directory', {
      'path': {'type': 'string'},
    }),
  ];

  test('subscription description follows the tools on each request', () async {
    server.handler = (request) async =>
        completed(request.response, [answer('OK')]);
    for (final tools in [
      directoryTools,
      [...allTools, ...directoryTools],
      allTools,
      const <ModelTool>[],
    ]) {
      await transport.sendTurn(
        model: config,
        key: 'fixture',
        messages: const [
          {'role': 'user', 'content': 'Check available operations'},
        ],
        cancellation: ChatCancellation(),
        onDelta: (_) {},
        tools: tools,
      );
      final body = server.bodies.last;
      if (tools.isEmpty) {
        expect(body.containsKey('tools'), isFalse);
        continue;
      }
      final namespace = (body['tools'] as List).single;
      final description = namespace['description'] as String;
      for (final tool in [...allTools, ...directoryTools]) {
        expect(description.contains(tool.name), tools.contains(tool));
      }
    }
  });

  Future<void> turn() async {
    await transport.sendTurn(
      model: config,
      key: 'fixture',
      messages: const [
        {'role': 'system', 'content': 'Help'},
      ],
      cancellation: ChatCancellation(),
      onDelta: (_) {},
      tools: allTools,
    );
  }

  test('subscription non-SSE 2xx failures show only allowlisted HTTP and body categories', () async {
    const secret = 'SYNTHETIC-PRIVATE';
    for (final (mime, body, media, shape) in [
      (
        'application/json',
        '{"error":{"message":"$secret"}}',
        'json',
        'jsonError',
      ),
      ('application/problem+json', '{"detail":"$secret"}', 'json', 'jsonError'),
      (
        'application/json',
        '{"object":"response","output":[]}',
        'json',
        'jsonResponse',
      ),
      ('text/html', '<!DOCTYPE html><html>$secret</html>', 'html', 'html'),
      (
        'text/plain',
        'event: response.completed\n\ndata: {}\n',
        'plain',
        'sseLike',
      ),
      ('application/json', '["$secret"]', 'json', 'jsonOther'),
      ('application/x-synthetic-private', secret, 'other', 'other'),
      ('', '', 'missing', 'empty'),
      ('', '{"object":"response","output":[]}', 'missing', 'jsonResponse'),
      ('', '<html>$secret</html>', 'missing', 'html'),
    ]) {
      server.handler = (request) async {
        expect(
          request.contentLength,
          utf8.encode(jsonEncode(server.bodies.last)).length,
        );
        request.response.statusCode = 202;
        if (mime.isNotEmpty) {
          request.response.headers.set(HttpHeaders.contentTypeHeader, mime);
        } else {
          request.response.headers.removeAll(HttpHeaders.contentTypeHeader);
        }
        request.response.add(utf8.encode(body));
      };
      await expectLater(
        transport.verify(config, 'fixture'),
        throwsA(
          isA<ModelStreamFormatError>()
              .having((e) => e.status, 'status', 202)
              .having((e) => e.media, 'safe media', media)
              .having((e) => e.shape, 'safe body shape', shape)
              .having(
                (e) => e.code,
                'code',
                AppErrorCode.modelStreamingRequired,
              )
              .having(
                (e) => e.toString(),
                'diagnostic',
                isNot(contains(secret)),
              ),
        ),
      );
    }
  });

  test('missing content type on subscription streams delivers an early split UTF-8 delta and requires a terminal SSE event', () async {
    final firstDelta = Completer<void>();
    var sentTerminal = false;
    const word = '本地📝';
    final terminal =
        'data: ${jsonEncode({
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [answer(word)],
          },
        })}\n\n';
    server.handler = (r) async {
      final response = r.response;
      response.headers.removeAll(HttpHeaders.contentTypeHeader);
      response.bufferOutput = false;
      final delta = utf8.encode(
        'data: ${jsonEncode({'type': 'response.output_text.delta', 'delta': word})}\n\n',
      );
      final split = delta.indexOf(0xf0) + 1;
      for (final chunk in [
        delta.sublist(0, 2),
        delta.sublist(2, split),
        delta.sublist(split),
      ]) {
        response.add(chunk);
        await response.flush();
      }
      await Future.any([
        firstDelta.future,
        Future<void>.delayed(const Duration(seconds: 3)),
      ]);
      sentTerminal = true;
      response.add(utf8.encode(terminal));
    };
    final deltas = <String>[];
    final text = await transport.send(
      model: config,
      key: 'fixture',
      messages: const [
        {'role': 'user', 'content': 'test'},
      ],
      cancellation: ChatCancellation(),
      onDelta: (delta) {
        expect(sentTerminal, isFalse);
        deltas.add(delta);
        firstDelta.complete();
      },
    );
    expect(deltas, [word]);
    expect(text, word);

    server.handler = (r) async {
      r.response.headers.removeAll(HttpHeaders.contentTypeHeader);
      r.response.add(
        utf8.encode(
          'data: {"type":"response.output_text.delta","delta":"partial"}\n\ndata: [DONE]\n\n',
        ),
      );
    };
    await expectLater(
      turn(),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.modelResponseInvalid,
        ),
      ),
    );
  });

  test('only subscription responses with absent MIME may use the SSE body fallback', () async {
    final apiKeyConfig = modelPreset(ModelProvider.openai);
    for (final (model, mime) in [
      (apiKeyConfig, null),
      (config, ContentType.text),
    ]) {
      server.handler = (r) async {
        if (mime == null) {
          r.response.headers.removeAll(HttpHeaders.contentTypeHeader);
        } else {
          r.response.headers.contentType = mime;
        }
        r.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'type': 'response.completed',
              'response': {
                'status': 'completed',
                'output': [answer('fixture')],
              },
            })}\n\n',
          ),
        );
      };
      await expectLater(
        transport.verify(model, 'fixture'),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.modelStreamingRequired,
          ),
        ),
      );
    }
  });

  test(
    'non-SSE diagnostics stop after a bounded prefix and honor cancellation',
    () async {
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.handler = (r) async {
        r.response.headers.contentType = ContentType.html;
        r.response.write('<html>${'x' * 18000}');
        await r.response.flush();
        await release.future;
      };
      await expectLater(
        turn().timeout(const Duration(seconds: 4)),
        throwsA(
          isA<ModelStreamFormatError>().having(
            (e) => e.shape,
            'bounded body classification',
            'html',
          ),
        ),
      );
      release.complete();
      for (final missingType in [false, true]) {
        final entered = Completer<void>(), finish = Completer<void>();
        addTearDown(() {
          if (!finish.isCompleted) finish.complete();
        });
        server.handler = (r) async {
          if (missingType) {
            r.response.headers.removeAll(HttpHeaders.contentTypeHeader);
            r.response.add(utf8.encode('da'));
          } else {
            r.response.headers.contentType = ContentType.json;
            r.response.write('{');
          }
          await r.response.flush();
          entered.complete();
          await finish.future;
        };
        final cancel = ChatCancellation();
        final pending = transport.send(
          model: config,
          key: 'fixture',
          messages: const [
            {'role': 'user', 'content': '测试'},
          ],
          cancellation: cancel,
          onDelta: (_) {},
        );
        await entered.future;
        cancel.cancel();
        await expectLater(
          pending.timeout(const Duration(seconds: 4)),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.operationCancelled,
            ),
          ),
        );
        finish.complete();
      }
    },
  );

  test('declared tools are wrapped and wrong namespace and undeclared tool rejected', () async {
    for (final items in [
      [call('a', 'read', {}, namespace: 'other')],
      [call('b', 'unknown', {})],
    ]) {
      server.handler = (r) async => completed(r.response, items);
      await expectLater(
        turn(),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.modelResponseInvalid,
          ),
        ),
      );
    }
    final body = server.bodies.first;
    final namespace = (body['tools'] as List).single;
    expect(namespace['type'], 'namespace');
    expect(namespace['name'], 'starmd');
    expect([for (final t in namespace['tools']) t['name']], ['read', 'edit']);
    expect(body['input'], [
      {'role': 'developer', 'content': 'Help'},
    ]);
    expect(body['store'], false);
    expect(body['stream'], true);
    expect(body.containsKey('max_output_tokens'), false);
  });

  test('AG03 repeated subscription call IDs are remapped and replay with matching pairs', () async {
    final input = <Map<String, Object?>>[
      {'role': 'user', 'content': 'Inspect'},
    ];
    server.handler = (r) async {
      if (server.bodies.length == 1) {
        completed(r.response, [
          call('same', 'read', {}),
          call('same', 'edit', {}),
        ]);
      } else {
        completed(r.response, [answer('done')]);
      }
    };
    final first = await transport.sendTurn(
      model: config,
      key: 'fixture',
      messages: input,
      cancellation: ChatCancellation(),
      onDelta: (_) {},
      tools: allTools,
    );
    expect(first.calls.map((call) => call.name), ['read', 'edit']);
    expect(first.calls.map((call) => call.id), ['same', 'starmd_call_1']);
    final offered = first.continuation
        .where((item) => item['type'] == 'function_call')
        .toList();
    expect(offered.map((item) => item['call_id']), ['same', 'starmd_call_1']);
    expect(offered.map((item) => item['namespace']), everyElement('starmd'));
    input
      ..addAll(first.continuation)
      ..addAll([
        for (final call in first.calls) call.result(config.protocol, 'ok'),
      ]);
    final second = await transport.sendTurn(
      model: config,
      key: 'fixture',
      messages: input,
      cancellation: ChatCancellation(),
      onDelta: (_) {},
      tools: allTools,
    );
    expect(second.text, 'done');
    final items = (server.bodies.last['input'] as List).cast<Map>();
    expect(
      items
          .where((i) => i['type'] == 'function_call_output')
          .map((i) => i['call_id']),
      unorderedEquals(['same', 'starmd_call_1']),
    );
    expect(
      items.where((i) => i['type'] == 'function_call').map((i) => i['call_id']),
      unorderedEquals(['same', 'starmd_call_1']),
    );
  });

  test('usage limit, temporary unavailability, invalid identity and stream interruption remain distinct', () async {
    for (final (code, expected) in [
      (
        'subscription_sharing_usage_limit_exceeded',
        AppErrorCode.chatGptUsageLimit,
      ),
      (
        'subscription_sharing_usage_unavailable',
        AppErrorCode.chatGptUsageUnavailable,
      ),
      (
        'subscription_sharing_invalid_user',
        AppErrorCode.modelAuthenticationFailed,
      ),
    ]) {
      final error = {'code': code};
      for (final status in [429, 200, null]) {
        server.handler = (r) async {
          if (status == null) {
            startModelSse(r.response);
            r.response.write(
              'data: ${jsonEncode({
                'type': 'response.failed',
                'response': {'error': error},
              })}\n\n',
            );
          } else {
            r.response.statusCode = status;
            r.response.write(jsonEncode({'error': error}));
          }
        };
        await expectLater(
          turn(),
          throwsA(isA<AppError>().having((e) => e.code, 'code', expected)),
        );
      }
    }
    server.handler = (r) async {
      startModelSse(r.response);
      r.response.write(
        'data: {"type":"response.output_text.delta","delta":"partial"}\n\n',
      );
    };
    await expectLater(
      turn(),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.modelStreamInterrupted,
        ),
      ),
    );
  });

  for (final switchAccount in [false, true]) {
    test(
      switchAccount
          ? 'application subscription account change blocks a pending write'
          : 'application subscription routes native reads and writes through rotating bearer',
      () async {
        final workspace = await IsolatedWorkspace.create();
        addTearDown(workspace.dispose);
        const sentinel = 'saffron-184';
        const path = 'fixture.md';
        await workspace.store.import(path, utf8.encode(sentinel));
        await workspace.store.import(
          'private.md',
          utf8.encode('private contents'),
        );
        final accounts = _Accounts();
        final service = fixtureChatService(
          models: accounts,
          currentStore: () => workspace.store,
          document: (_) => throw StateError('No editor needed'),
          transport: transport,
        );
        final chat = ChatSession(workspace.store.root.absolute.path)
          ..updateIndex([path, 'private.md'])
          ..attach(path);
        addTearDown(chat.dispose);
        var received = 0;
        server.handler = (request) async {
          startModelSse(request.response);
          received++;
          if (received <= 2) {
            startOpenCodeResponse(request.response, 'response_$received');
            if (switchAccount) accounts.epoch++;
            if (received == 1 && !switchAccount) {
              for (final (index, target) in [path, 'private.md'].indexed) {
                writeOpenCodeResponseCall(
                  request.response,
                  index: index,
                  namespace: 'starmd',
                  name: 'read',
                  arguments: jsonEncode({'path': target}),
                  completed: true,
                );
              }
            } else {
              writeOpenCodeResponseCall(
                request.response,
                index: 0,
                callId: 'replace',
                namespace: 'starmd',
                name: 'edit',
                arguments: jsonEncode({
                  'path': path,
                  'oldString': sentinel,
                  'newString': 'updated',
                }),
                completed: true,
              );
            }
            writeOpenCodeResponseFrame(request.response, {
              'type': 'response.completed',
              'response': {
                'id': 'response_$received',
                'status': 'completed',
                'output': [],
              },
            });
          } else {
            finishOpenCodeResponse(request.response, 'Saved');
          }
        };
        chat.draft.text = 'Read and update fixture.md';
        await chat.send(config, service);
        final turn = chat.turns.single;
        final scopeBody = server.bodies.first;
        final namespace = (scopeBody['tools'] as List).first;
        expect(namespace['name'], 'starmd');
        expect(
          (namespace['tools'] as List).map((v) => v['name']),
          containsAll(['read', 'edit']),
        );
        expect(jsonEncode(scopeBody), isNot(contains(sentinel)));
        if (switchAccount) {
          expect(turn.error, AppErrorCode.credentialScopeChanged);
          expect(server.bodies, hasLength(1));
          expect((await workspace.store.open(path)).text, sentinel);
          return;
        }
        expect(turn.response, 'Saved', reason: '${turn.error}');
        expect(server.authorizations, [
          'Bearer fixture-1',
          'Bearer fixture-2',
          'Bearer fixture-3',
        ]);
        expect(server.paths, everyElement('/v1/responses'));
        final outputs = (server.bodies[1]['input'] as List)
            .where((i) => i['type'] == 'function_call_output')
            .toList();
        expect(outputs.map((v) => v['call_id']), ['call_0', 'call_1']);
        expect(jsonEncode(outputs.first), contains(sentinel));
        expect(jsonEncode(outputs.last), isNot(contains('private contents')));
        expect((await workspace.store.open(path)).text, 'updated');
        expect(turn.appliedPaths, [path]);
      },
    );
  }
}
