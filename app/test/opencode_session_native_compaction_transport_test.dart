import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_model_request.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_native_compaction_codec.dart';
import 'package:starmd/ai/session/session_runner.dart'
    show
        OpenCodeSessionRunner,
        SessionRunnerSelection,
        SessionCompactionSettings;
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';

class _LoopbackHttp extends HttpOverrides {}

const _model = SessionModelRef(providerId: 'openai', id: 'fixture');
const _checkpoint = {
  'type': 'compaction',
  'id': 'cmp_fixture',
  'encrypted_content': 'synthetic-opaque',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ModelServer server;
  late OpenCodeSessionStore store;
  const session = 'native-compaction';
  final config = ModelConfig(
    id: ModelConfig.newId(),
    name: 'Synthetic OpenAI',
    model: 'fixture',
    endpoint: 'https://api.openai.com/v1',
    provider: ModelProvider.openai,
    protocol: ModelProtocol.responses,
  );

  setUp(() async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = previous);
    server = await ModelServer.create();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('native-compaction-');
    addTearDown(() => temp.delete(recursive: true));
    store = await OpenCodeSessionStore.open(
      File('${temp.path}/session.sqlite3'),
    );
    addTearDown(store.close);
    store.create(sessionId: session, workspaceId: 'fixture');
  });

  OpenCodeModelTransport transport([ModelConfig? route]) =>
      OpenCodeModelTransport(
        authorize: (_) => (config: route ?? config, key: 'local-fixture-key'),
        clientFactory: () => server.client()
          ..findProxy = ((_) => 'DIRECT')
          ..connectionFactory = ((uri, _, _) {
            expect(uri.host, 'api.openai.com');
            return SecureSocket.startConnect(
              InternetAddress.loopbackIPv4,
              server.server.port,
              context: server.trusted,
            );
          }),
      );
  Future<SessionNativeCompactionResult> run(
    SessionNativeCompactionMode mode, {
    ModelConfig? route,
    List<SessionModelMessage>? messages,
    void Function(Map<String, Object?>)? replay,
  }) async {
    final result = Completer<SessionNativeCompactionResult>();
    final adapter = transport(route);
    final coordinator = SessionRunCoordinator(
      store,
      reportLifecycleFailure: (error, _) => fail('Runner failure: $error'),
      drain: (context) async {
        final request = SessionRunnerRequest(
          sessionId: session,
          assistantMessageId: 'assistant',
          agent: 'build',
          model: _model,
          messages:
              messages ??
              const [
                SessionModelMessage(
                  role: 'system',
                  content: [
                    {'type': 'text', 'text': 'fixture rules'},
                  ],
                ),
                SessionModelMessage(
                  role: 'user',
                  content: [
                    {'type': 'text', 'text': 'fixture input'},
                  ],
                ),
              ],
          tools: const [],
          cancellation: context.cancellation,
          outputTokens: 40,
        );
        try {
          replay?.call(sessionModelPayload(config, request));
          result.complete(await adapter.compact(request, mode));
        } catch (error, stack) {
          result.completeError(error, stack);
        }
      },
    );
    final running = coordinator.run(session);
    try {
      return await result.future;
    } finally {
      await running;
      await coordinator.close();
    }
  }

  test(
    'endpoint sends native request, returns opaque state and replays it',
    () async {
      server.handler = (request) async {
        expect(request.method, 'POST');
        expect(
          request.headers.value(HttpHeaders.acceptHeader),
          'application/json',
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'object': 'response.compaction',
            'output': [
              {
                'type': 'message',
                'role': 'user',
                'content': [
                  {'type': 'input_text', 'text': 'retained'},
                ],
              },
              _checkpoint,
            ],
            'usage': {
              'input_tokens': 12,
              'input_tokens_details': {'cached_tokens': 2},
            },
          }),
        );
      };
      final compacted = await run(SessionNativeCompactionMode.endpoint);
      expect(server.paths.single, '/v1/responses/compact');
      expect(server.authorizations.single, 'Bearer local-fixture-key');
      expect(server.bodies.single['input'][0]['role'], 'developer');
      expect(server.bodies.single.keys, isNot(contains('stream')));
      expect(server.bodies.single.keys, isNot(contains('max_output_tokens')));
      expect(compacted.usage?['input'], 10);
      expect(compacted.messages.map((message) => message.role), [
        'user',
        'assistant',
      ]);
      final persisted = encodeSessionNativeWindow(compacted.messages);
      final opened = decodeSessionNativeWindow(
        jsonDecode(jsonEncode(persisted)),
        model: _model,
      );
      expect(opened, isNotNull);
      await run(
        SessionNativeCompactionMode.endpoint,
        messages: opened,
        replay: (body) {
          expect(body['input'], contains(equals(_checkpoint)));
        },
      );
      expect(server.bodies.last['input'], contains(equals(_checkpoint)));
      expect(
        decodeSessionNativeWindow(
          persisted,
          model: const SessionModelRef(providerId: 'other', id: 'fixture'),
        ),
        isNull,
      );
    },
  );

  test(
    'trigger consumes real SSE and does not replay generated text',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        void emit(Object payload) =>
            request.response.write('data: ${jsonEncode(payload)}\n\n');
        emit({
          'type': 'response.created',
          'response': {'id': 'resp_fixture'},
        });
        emit({
          'type': 'response.output_item.added',
          'output_index': 0,
          'item': {'type': 'compaction', 'id': 'cmp_fixture'},
        });
        emit({
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': _checkpoint,
        });
        emit({
          'type': 'response.completed',
          'response': {
            'id': 'resp_fixture',
            'status': 'completed',
            'output': [
              _checkpoint,
              {
                'type': 'message',
                'role': 'assistant',
                'content': [
                  {'type': 'output_text', 'text': 'Do not replay'},
                ],
              },
            ],
          },
        });
      };
      final result = await run(SessionNativeCompactionMode.trigger);
      expect(server.paths.single, '/v1/responses');
      expect(server.bodies.single['stream'], true);
      expect((server.bodies.single['input'] as List).last, {
        'type': 'compaction_trigger',
      });
      expect(
        result.messages.single.content.single['encrypted'],
        'synthetic-opaque',
      );
    },
  );

  test('trigger with checkpoint but without terminal is interrupted', () async {
    server.handler = (request) async {
      startModelSse(request.response);
      request.response.write(
        'data: ${jsonEncode({'type': 'response.output_item.done', 'output_index': 0, 'item': _checkpoint})}\n\n',
      );
    };
    await expectLater(
      run(SessionNativeCompactionMode.trigger),
      throwsA(
        isA<SessionModelStreamException>().having(
          (error) => error.kind,
          'kind',
          SessionModelErrorKind.interrupted,
        ),
      ),
    );
  });

  Matcher rejected(
    SessionModelErrorKind kind,
    String code, {
    bool retryable = false,
    int? after,
  }) => throwsA(
    isA<SessionModelStreamException>()
        .having((error) => error.kind, 'kind', kind)
        .having((error) => error.code, 'code', code)
        .having((error) => error.retryable, 'retryable', retryable)
        .having((error) => error.retryAfterMs, 'retryAfterMs', after)
        .having(
          (error) => jsonEncode(error.error),
          'public error',
          isNot(contains('do-not-persist-fixture')),
        ),
  );

  for (final (status, payload, kind, code, retry, after) in [
    (
      408,
      {'code': 'user_request_timeout', 'message': 'use a smaller request size'},
      SessionModelErrorKind.payloadTooLarge,
      'request_too_large',
      false,
      null,
    ),
    (
      409,
      {'message': 'busy'},
      SessionModelErrorKind.provider,
      'server_error',
      true,
      2000,
    ),
    (
      429,
      {'code': 'insufficient_quota'},
      SessionModelErrorKind.provider,
      'insufficient_quota',
      false,
      null,
    ),
    (
      413,
      {'type': 'invalid_request', 'message': 'exceeds the context window'},
      SessionModelErrorKind.contextOverflow,
      'context_length_exceeded',
      false,
      null,
    ),
    (
      413,
      {'code': 'context_length_exceeded', 'message': 'request body too large'},
      SessionModelErrorKind.payloadTooLarge,
      'request_too_large',
      false,
      null,
    ),
  ]) {
    test('native endpoint HTTP $status honors $code evidence', () async {
      server.handler = (request) async {
        request.response.statusCode = status;
        request.response.headers
          ..contentType = ContentType.json
          ..set('Retry-After', '2');
        request.response.write(
          jsonEncode({
            'error': {
              ...payload,
              'retained_only_by_provider': 'do-not-persist-fixture',
            },
          }),
        );
      };
      await expectLater(
        run(SessionNativeCompactionMode.endpoint),
        rejected(kind, code, retryable: retry, after: after),
      );
      expect(server.paths, ['/v1/responses/compact']);
    });
  }

  for (final (name, frame, kind, code, retry) in [
    (
      'top-level bytes over nested token code',
      {
        'type': 'error',
        'message': 'request body is too large; do-not-persist-fixture',
        'error': {'code': 'context_length_exceeded'},
      },
      SessionModelErrorKind.payloadTooLarge,
      'request_too_large',
      false,
    ),
    (
      'nested message-only token limit',
      {
        'type': 'response.failed',
        'response': {
          'status': 'failed',
          'error': {
            'message': 'input tokens exceeds the model context limit; do-not-persist-fixture',
          },
        },
      },
      SessionModelErrorKind.contextOverflow,
      'context_length_exceeded',
      false,
    ),
    (
      '429 token-like wording stays rate limiting',
      {
        'type': 'error',
        'status_code': 429,
        'message': 'too many tokens, please wait; do-not-persist-fixture',
      },
      SessionModelErrorKind.provider,
      'rate_limit_exceeded',
      true,
    ),
    (
      'bare provider error permits standard retry',
      {'type': 'error'},
      SessionModelErrorKind.provider,
      'server_error',
      true,
    ),
    (
      'incomplete max output status cannot become a checkpoint',
      {
        'type': 'response.incomplete',
        'response': {
          'id': 'resp_fixture',
          'status': 'incomplete',
          'incomplete_details': {'reason': 'max_output_tokens'},
          'output': [_checkpoint],
        },
      },
      SessionModelErrorKind.malformed,
      'invalid_frame',
      false,
    ),
  ]) {
    test('native trigger: $name', () async {
      server.handler = (request) async {
        startModelSse(request.response);
        request.response.write('data: ${jsonEncode(frame)}\n\n');
      };
      await expectLater(
        run(SessionNativeCompactionMode.trigger),
        rejected(kind, code, retryable: retry),
      );
      expect(server.paths, ['/v1/responses']);
    });
  }

  test('runner converts byte pressure, retries identical text, then shrinks for context', () async {
    final nativeBodies = <Map<String, dynamic>>[];
    final delays = <Duration>[];
    final adapter = transport();
    server.handler = (request) async {
      final payload = server.bodies.last;
      final input = payload['input'] as List;
      final compact = (input.last as Map)['type'] == 'compaction_trigger';
      void emit(Object frame) =>
          request.response.write('data: ${jsonEncode(frame)}\n\n');
      if (!compact) {
        startModelSse(request.response);
        emit({
          'type': 'response.output_text.delta',
          'item_id': 'msg_fixture',
          'content_index': 0,
          'delta': 'original answer',
        });
        emit({
          'type': 'response.completed',
          'response': {'id': 'ordinary', 'status': 'completed'},
        });
        return;
      }

      nativeBodies.add(payload);
      if (nativeBodies.length == 2) {
        request.response.statusCode = 409;
        request.response.headers
          ..contentType = ContentType.json
          ..set('Retry-After', '4');
        request.response.write('{"error":{"message":"busy"}}');
        return;
      }
      startModelSse(request.response);
      switch (nativeBodies.length) {
        case 1:
          emit({
            'type': 'response.failed',
            'response': {
              'status': 'failed',
              'error': {'message': 'request body exceeds the body size limit'},
            },
          });
        case 3:
          emit({
            'type': 'error',
            'message': 'input tokens exceeds the model context limit',
          });
        case 4:
          emit({
            'type': 'response.completed',
            'response': {
              'id': 'resp_fixture',
              'status': 'completed',
              'output': [_checkpoint],
            },
          });
      }
    };
    final runner = OpenCodeSessionRunner(
      store,
      stream: adapter.stream,
      nativeCompaction: adapter.compact,
      select: (_) => const SessionRunnerSelection(
        agent: 'build',
        model: _model,
        system: [],
        tools: [],
        compaction: SessionCompactionSettings(
          auto: false,
          nativeMode: SessionNativeCompactionMode.trigger,
        ),
      ),
      retryWait: (delay) async {
        delays.add(delay);
      },
    );
    final coordinator = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => fail('Runner failure: $error'),
    );
    addTearDown(coordinator.close);
    Future<void> turn(String text) async {
      await store.prompt(
        sessionId: session,
        delivery: SessionDelivery.steer,
        resume: false,
        prepare: (_) => {'text': text},
      );
      await coordinator.run(session);
    }

    await turn('${'a' * 4000}older-detail-probe${'b' * 4000}');
    await turn('latest user goal');
    store.enqueueCompaction(session, resume: false);
    await coordinator.run(session);
    expect(nativeBodies, hasLength(4));
    expect(jsonEncode(nativeBodies[0]), contains('older-detail-probe'));
    expect(jsonEncode(nativeBodies[0]), isNot(contains('[User]:')));
    expect(jsonEncode(nativeBodies[1]), contains('older-detail-probe'));
    expect(jsonEncode(nativeBodies[1]), contains('[User]:'));
    expect(nativeBodies[2], nativeBodies[1]);
    expect(delays, [const Duration(seconds: 4)]);
    expect(jsonEncode(nativeBodies[3]), isNot(contains('older-detail-probe')));
    expect(jsonEncode(nativeBodies[3]), contains('latest user goal'));
    final checkpoint = store
        .messages(session)
        .singleWhere(
          (message) => message.kind == SessionMessageKind.compaction,
        );
    expect(checkpoint.payload['status'], 'completed');
    expect(
      jsonEncode(checkpoint.payload['nativeWindow']),
      contains('synthetic-opaque'),
    );
  });

  test(
    'text compaction byte conversion and shrink never include its kept tail',
    () async {
      const oldDetail = 'old-detail-before-shrink';
      const kept = 'current-user-problem-kept-separately';
      final summaryBodies = <String>[];
      final normalBodies = <String>[];
      final adapter = transport();
      server.handler = (request) async {
        final body = jsonEncode(server.bodies.last['input']);
        final summarizing = body.contains(
          'You MUST summarize the conversation above',
        );
        if (summarizing) {
          summaryBodies.add(body);
          if (summaryBodies.length == 1) {
            request.response.statusCode = 413;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              '{"error":{"code":"context_length_exceeded","message":"request body is too large"}}',
            );
            return;
          }
        } else {
          normalBodies.add(body);
        }
        startModelSse(request.response);
        void emit(Object frame) =>
            request.response.write('data: ${jsonEncode(frame)}\n\n');
        if (summarizing && summaryBodies.length == 2) {
          emit({
            'type': 'response.failed',
            'response': {
              'status': 'failed',
              'error': {'message': 'exceeds the context window'},
            },
          });
          return;
        }
        emit({
          'type': 'response.output_text.delta',
          'item_id': 'msg_fixture',
          'content_index': 0,
          'delta': summarizing
              ? '## Objective\n- fixture summary'
              : 'ordinary answer',
        });
        emit({
          'type': 'response.completed',
          'response': {'id': 'ordinary', 'status': 'completed'},
        });
      };
      final runner = OpenCodeSessionRunner(
        store,
        stream: adapter.stream,
        select: (_) => const SessionRunnerSelection(
          agent: 'build',
          model: _model,
          system: [],
          tools: [],
          compaction: SessionCompactionSettings(auto: false, keep: 32),
        ),
      );
      final coordinator = SessionRunCoordinator(
        store,
        drain: runner.drain,
        reportLifecycleFailure: (error, _) => fail('Runner failure: $error'),
      );
      addTearDown(coordinator.close);
      Future<void> turn(String text) async {
        await store.prompt(
          sessionId: session,
          delivery: SessionDelivery.steer,
          resume: false,
          prepare: (_) => {'text': text},
        );
        await coordinator.run(session);
      }

      await turn('${'a' * 4000}$oldDetail${'b' * 4000}');
      final first = store.messages(session).first;
      await turn(kept);
      store.enqueueCompaction(session, resume: false);
      await coordinator.run(session);

      expect(summaryBodies, hasLength(3));
      expect(summaryBodies[0], contains(kept));
      expect(summaryBodies[0], isNot(contains('[User]:')));
      expect(summaryBodies[1], contains(oldDetail));
      expect(summaryBodies[1], contains('[User]:'));
      expect(summaryBodies[1], isNot(contains(kept)));
      expect(summaryBodies[2], isNot(contains(oldDetail)));
      expect(summaryBodies[2], isNot(contains(kept)));
      final checkpoint = store
          .messages(session)
          .singleWhere(
            (message) => message.kind == SessionMessageKind.compaction,
          );
      expect(checkpoint.payload['status'], 'completed');
      expect(checkpoint.payload['keepID'], isNot(anyOf(null, first.id)));
      await turn('new request');
      expect(normalBodies.last, contains(kept));
      expect(normalBodies.last, contains('fixture summary'));
      expect(normalBodies.last, contains('new request'));
    },
  );

  test(
    'compatible custom routes cannot receive native requests or key',
    () async {
      final gateway = ModelConfig(
        id: ModelConfig.newId(),
        name: 'Custom fixture',
        model: 'fixture',
        endpoint: server.endpoint,
        provider: ModelProvider.custom,
        protocol: ModelProtocol.responses,
      );
      await expectLater(
        run(SessionNativeCompactionMode.endpoint, route: gateway),
        throwsA(
          isA<SessionModelStreamException>().having(
            (error) => error.code,
            'code',
            'unsupported_operation',
          ),
        ),
      );
      expect(server.paths, isEmpty);
    },
  );
}
