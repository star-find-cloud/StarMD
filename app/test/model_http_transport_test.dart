import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';

class RealModelHttpOverrides extends HttpOverrides {}

void modelTransportTests({bool native = false}) {
  void check(String name, Future<void> Function() body) {
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(body);
      });
    } else {
      test(name, body);
    }
  }

  late ModelServer server;
  late HttpOverrides? previous;
  setUp(() async {
    previous = HttpOverrides.current;
    HttpOverrides.global = RealModelHttpOverrides();
    server = await ModelServer.create();
  });
  tearDown(() async {
    await server.close();
    HttpOverrides.global = previous;
  });
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  ModelConfig config([
    ModelProtocol protocol = ModelProtocol.chatCompletions,
  ]) => ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.custom,
    name: 'Synthetic TLS',
    model: 'synthetic',
    endpoint: server.endpoint,
    protocol: protocol,
  );
  Future<String> send({
    ModelProtocol protocol = ModelProtocol.chatCompletions,
    ChatCancellation? cancel,
    void Function(String)? delta,
    ModelHttpTransport? transport,
  }) => (transport ?? ModelHttpTransport(clientFactory: server.client)).send(
    model: config(protocol),
    key: 'synthetic-model-key',
    messages: [
      {'role': 'user', 'content': 'synthetic selected content'},
    ],
    cancellation: cancel ?? ChatCancellation(),
    onDelta: delta ?? (_) {},
  );

  check('model HTTPS certificate validation, auth and full endpoint', () async {
    await expectLater(
      send(transport: ModelHttpTransport()),
      throwsA(failure(AppErrorCode.serverVerificationFailed)),
    );
    expect(server.paths, isEmpty);
    expect(await send(), 'synthetic response');
    expect(server.paths.single, '/v1/chat/completions');
    expect(server.authorizations.single, 'Bearer synthetic-model-key');
    expect(server.bodies.single['messages'], [
      {'role': 'user', 'content': 'synthetic selected content'},
    ]);
    expect(server.bodies.single['stream'], true);
    server.handler = (request) async {
      request.response.statusCode = 401;
      request.response.write('synthetic-secret-error');
    };
    await expectLater(
      send(),
      throwsA(failure(AppErrorCode.modelAuthenticationFailed)),
    );
  });

  check(
    'a successful JSON completion is rejected instead of buffering a reply',
    () async {
      server.handler = (request) async {
        expect(
          request.headers.value(HttpHeaders.acceptHeader),
          'text/event-stream',
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          '''{"choices":[{"message":{"content":"non-streaming reply"},"finish_reason":"stop"}]}''',
        );
      };
      final deltas = <String>[];
      await expectLater(
        send(delta: deltas.add),
        throwsA(failure(AppErrorCode.modelStreamingRequired)),
      );
      expect(deltas, isEmpty);
    },
  );

  check(
    'all redirects refuse forwarding credentials and document bodies',
    () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => target.close(force: true));
      var forwarded = 0;
      target.listen((request) async {
        forwarded++;
        await request.drain<void>();
        await request.response.close();
      });
      server.handler = (request) async {
        request.response.statusCode = 307;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${target.port}/capture',
        );
      };
      await expectLater(
        send(),
        throwsA(failure(AppErrorCode.modelRedirectRejected)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(forwarded, 0);
    },
  );

  check(
    'chunked UTF-8 SSE supports Chat Completions and rejects truncation',
    () async {
      var terminate = true;
      server.handler = (request) async {
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        final value =
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '中文 📝'},
                  'finish_reason': null,
                },
              ],
            })}\n\n'
            'data: ${jsonEncode({
              'choices': [
                {'delta': {}, 'finish_reason': 'stop'},
              ],
            })}\n\n${terminate ? 'data: [DONE]\n\n' : ''}';
        final bytes = utf8.encode(value);
        for (var i = 0; i < bytes.length; i += 3) {
          request.response.add(
            bytes.sublist(i, i + 3 > bytes.length ? bytes.length : i + 3),
          );
          await request.response.flush();
        }
      };
      final deltas = <String>[];
      expect(await send(delta: deltas.add), '中文 📝');
      expect(deltas.join(), '中文 📝');
      terminate = false;
      await expectLater(
        send(),
        throwsA(failure(AppErrorCode.modelResponseInvalid)),
      );
    },
  );

  check(
    'Responses protocol uses input/store=false and complete output events',
    () async {
      server.handler = (request) async {
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        for (final event in [
          {'type': 'response.output_text.delta', 'delta': 'answer'},
          {
            'type': 'response.completed',
            'response': {
              'status': 'completed',
              'output': [
                {
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': 'answer'},
                  ],
                },
              ],
            },
          },
        ]) {
          request.response.write('data: ${jsonEncode(event)}\n\n');
        }
      };
      expect(await send(protocol: ModelProtocol.responses), 'answer');
      expect(server.paths.single, '/v1/responses');
      expect(server.bodies.single['store'], false);
      expect(server.bodies.single.containsKey('messages'), false);
      expect(server.bodies.single['input'], isA<List>());
    },
  );

  check('cancellation, timeout, rate limits and malformed output never report success', () async {
    final started = Completer<void>(), release = Completer<void>();
    server.handler = (request) async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final cancel = ChatCancellation();
    final pending = send(cancel: cancel);
    await started.future;
    cancel.cancel();
    await expectLater(
      pending,
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    await expectLater(
      send(
        transport: ModelHttpTransport(
          clientFactory: server.client,
          deadline: const Duration(milliseconds: 150),
        ),
      ),
      throwsA(failure(AppErrorCode.modelTimeout)),
    );
    release.complete();
    server.handler = (request) async {
      request.response.statusCode = 429;
    };
    await expectLater(send(), throwsA(failure(AppErrorCode.modelRateLimited)));
    server.handler = (request) async {
      startModelSse(request.response);
      request.response.write('data: {invalid synthetic-private-response\n\n');
    };
    await expectLater(
      send(),
      throwsA(failure(AppErrorCode.modelResponseInvalid)),
    );
  });

  check('request and response byte limits stop unbounded transfers', () async {
    await expectLater(
      ModelHttpTransport(clientFactory: server.client).send(
        model: config(),
        key: 'synthetic',
        messages: [
          {'role': 'user', 'content': 'x' * ModelHttpTransport.maxRequestBytes},
        ],
        cancellation: ChatCancellation(),
        onDelta: (_) {},
      ),
      throwsA(failure(AppErrorCode.modelContextTooLarge)),
    );
    expect(server.paths, isEmpty);
    server.handler = (request) async {
      startModelSse(request.response);
      request.response.write(
        ':${'x' * ModelHttpTransport.maxResponseBytes}\n\n',
      );
    };
    await expectLater(
      send(),
      throwsA(failure(AppErrorCode.modelResponseInvalid)),
    );
  });
}

void main() => modelTransportTests();
