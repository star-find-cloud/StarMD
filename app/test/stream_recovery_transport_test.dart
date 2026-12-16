import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

void streamRecoveryTransportTests({bool native = false}) {
  void check(String name, Future<void> Function() exercise) {
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(exercise);
      });
    } else {
      test(name, exercise);
    }
  }

  void frame(HttpResponse response, Map<String, Object?> data) =>
      response.write('data: ${jsonEncode(data)}\n\n');

  Future<({List<SessionStreamEvent> events, Object? error})> sample(
    Future<void> Function(HttpResponse) body, {
    required ModelProtocol protocol,
    bool cancelOnText = false,
  }) async {
    final prior = HttpOverrides.current;
    HttpOverrides.global = RealModelHttpOverrides();
    addTearDown(() => HttpOverrides.global = prior);
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final server = await ModelServer.create();
    addTearDown(server.close);
    server.handler = (request) async {
      startModelSse(request.response);
      await body(request.response);
    };
    final sessions = await OpenCodeSessionStore.open(
      File('${fixture.container.path}/session.sqlite3'),
    );
    addTearDown(sessions.close);
    sessions.create(sessionId: 'test', workspaceId: 'fixture');
    final config = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'Synthetic',
      model: 'fixture',
      endpoint: server.endpoint,
      protocol: protocol,
    );
    final transport = OpenCodeModelTransport(
      clientFactory: server.client,
      authorize: (_) => (config: config, key: 'synthetic'),
    );
    final events = <SessionStreamEvent>[];
    Object? error;
    late final SessionRunCoordinator coordinator;
    coordinator = SessionRunCoordinator(
      sessions,
      reportLifecycleFailure: (error, stack) =>
          Error.throwWithStackTrace(error, stack),
      drain: (context) async {
        try {
          await for (final event in transport.stream(
            SessionRunnerRequest(
              sessionId: 'test',
              assistantMessageId: 'assistant',
              agent: 'build',
              model: const SessionModelRef(providerId: 'custom', id: 'fixture'),
              messages: const [
                SessionModelMessage(
                  role: 'user',
                  content: [
                    {'type': 'text', 'text': 'test'},
                  ],
                ),
              ],
              tools: const [
                SessionModelTool(
                  name: 'read',
                  description: 'read',
                  parameters: {'type': 'object'},
                ),
              ],
              cancellation: context.cancellation,
            ),
          )) {
            events.add(event);
            if (cancelOnText && event is SessionTextDelta) {
              coordinator.interrupt('test');
            }
          }
        } catch (failure) {
          error = failure;
        }
      },
    );
    try {
      await coordinator.run('test');
    } on SessionRunInterrupted catch (failure) {
      error ??= failure;
    } finally {
      await coordinator.close();
    }
    expect(server.bodies, hasLength(1));
    expect(events.whereType<SessionToolCall>(), isEmpty);
    return (events: events, error: error);
  }

  const chat = ModelProtocol.chatCompletions;
  check('native Chat length preserves visible text and does not confirm partial calls', () async {
    final result = await sample((response) async {
      writeChatDelta(response, '前文');
      writeChatToolFragment(response, {
        'index': 0,
        'function': {'name': 'read', 'arguments': '{"path":'},
      });
      frame(response, {
        'choices': [
          {'delta': {}, 'finish_reason': 'length'},
        ],
        'usage': {
          'prompt_tokens': 13,
          'completion_tokens': 5,
          'total_tokens': 18,
        },
      });
    }, protocol: chat);
    expect(result.error, isNull);
    final end = result.events.whereType<SessionModelFinish>().single;
    expect(end.reason, 'length');
    expect(
      (end.native?['custom'] as Map)['usage'],
      containsPair('total_tokens', 18),
    );
    expect(
      result.events.whereType<SessionTextDelta>().map((part) => part.text),
      ['前文'],
    );
  });

  check('native Chat cancellation stops before a later finish event', () async {
    final result = await sample(
      (response) async {
        writeChatDelta(response, '部分');
        await response.flush();
        finishChatSse(response);
      },
      protocol: chat,
      cancelOnText: true,
    );
    expect(result.error, isA<SessionRunInterrupted>());
    expect(result.events.whereType<SessionModelFinish>(), isEmpty);
  });

  for (final (name, tail, expected) in [
    ('open tool at EOF', '', SessionModelErrorKind.interrupted),
    (
      'unfinished JSON at EOF',
      '{"choices":',
      SessionModelErrorKind.interrupted,
    ),
    (
      'malformed complete event',
      '{invalid}\n\n',
      SessionModelErrorKind.malformed,
    ),
  ]) {
    check('native Chat keeps partial text and distinguishes $name', () async {
      final result = await sample((response) async {
        writeChatDelta(response, '前文');
        writeChatToolFragment(response, {
          'index': 0,
          'function': {'name': 'read', 'arguments': '{"path":'},
        });
        if (tail.isNotEmpty) response.write('data: $tail');
      }, protocol: chat);
      expect(
        result.error,
        isA<SessionModelStreamException>().having(
          (error) => error.kind,
          'kind',
          expected,
        ),
      );
      expect(
        result.events.whereType<SessionTextDelta>().map((part) => part.text),
        ['前文'],
      );
    });
  }

  check(
    'literal tool markup remains visible text and never becomes a call',
    () async {
      const literal =
          'Example: <tool_call>{"path":"not-authorized.md"}</tool_call>';
      final result = await sample((response) async {
        writeChatDelta(response, literal);
        finishChatSse(response);
      }, protocol: chat);
      expect(result.error, isNull);
      expect(
        result.events.whereType<SessionTextDelta>().map((e) => e.text).join(),
        literal,
      );
    },
  );

  check('native Responses incomplete items are not tool calls', () async {
    final result = await sample((response) async {
      frame(response, {
        'type': 'response.incomplete',
        'response': {
          'status': 'incomplete',
          'incomplete_details': {'reason': 'max_output_tokens'},
          'output': [
            {
              'id': 'fc_partial',
              'type': 'function_call',
              'status': 'incomplete',
              'name': 'read',
              'arguments': '{}',
              'call_id': 'partial',
            },
          ],
          'usage': {'total_tokens': 18},
        },
      });
    }, protocol: ModelProtocol.responses);
    expect(result.error, isNull);
    expect(
      result.events.whereType<SessionModelFinish>().single.reason,
      'length',
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  streamRecoveryTransportTests();
}
