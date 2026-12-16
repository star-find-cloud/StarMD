import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_model_request.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_native_compaction_codec.dart';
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

  Future<SessionNativeCompactionResult> run(
    SessionNativeCompactionMode mode, {
    ModelConfig? route,
    List<SessionModelMessage>? messages,
    void Function(Map<String, Object?>)? replay,
  }) async {
    final result = Completer<SessionNativeCompactionResult>();
    final adapter = OpenCodeModelTransport(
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
