import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/agent_run.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/model_server.dart';

void streamRecoveryTransportTests({bool native = false}) {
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
  late ChatCancellation cancel;
  final reports = <Map?>[];
  final deltas = <String>[];
  final executed = <ModelToolCall>[];
  setUp(() async {
    previous = HttpOverrides.current;
    HttpOverrides.global = RealModelHttpOverrides();
    server = await ModelServer.create();
    reports.clear();
    deltas.clear();
    executed.clear();
    cancel = ChatCancellation(onUsage: (_) => reports.add);
  });
  tearDown(() async {
    await server.close();
    HttpOverrides.global = previous;
    expect(server.bodies, hasLength(1));
    expect(executed, isEmpty);
  });

  Future<String> run({
    ModelProtocol protocol = ModelProtocol.chatCompletions,
    bool cancelOnDelta = false,
  }) => AgentRun(protocol, cancel).run(
    infer: (_, _, emit) =>
        ModelHttpTransport(clientFactory: server.client).sendTurn(
          model: ModelConfig(
            id: ModelConfig.newId(),
            name: 'Synthetic',
            model: 'fixture',
            endpoint: server.endpoint,
            provider: ModelProvider.custom,
            protocol: protocol,
          ),
          key: 'fixture',
          messages: const [
            {'role': 'user', 'content': 'test'},
          ],
          tools: const [ModelTool('read_markdown', 'Read', {})],
          cancellation: cancel,
          onDelta: emit,
        ),
    validateScope: () async {},
    execute: (call) async {
      executed.add(call);
      throw StateError('Unexpected execution');
    },
    onDelta: (text) {
      deltas.add(text);
      if (cancelOnDelta) cancel.cancel(AppErrorCode.credentialScopeChanged);
    },
  );
  Matcher fails(AppErrorCode code) =>
      throwsA(isA<AppError>().having((error) => error.code, 'code', code));
  void frame(HttpResponse response, Map<String, Object> event) =>
      response.write('data: ${jsonEncode(event)}\n\n');

  const usage = {
    'prompt_tokens': 13,
    'completion_tokens': 5,
    'total_tokens': 18,
  };
  const limit = {
    'choices': [
      {
        'delta': {
          'content': '末尾📝',
          'reasoning_content': 'private',
          'tool_calls': [
            {
              'index': 0,
              'function': {'name': 'read_markdown', 'arguments': '{"path":'},
            },
          ],
        },
        'finish_reason': 'length',
      },
    ],
    'usage': usage,
  };
  check(
    'Chat keeps text and usage from length without executing partial calls',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        writeChatDelta(request.response, '开头');
        frame(request.response, limit);
      };
      await expectLater(run(), fails(AppErrorCode.modelOutputLimit));
      expect(deltas, ['开头', '末尾📝']);
      expect(reports, [usage]);
    },
  );
  check(
    'authorization cancellation takes precedence over a final length event',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        frame(request.response, limit);
      };
      await expectLater(
        run(cancelOnDelta: true),
        fails(AppErrorCode.credentialScopeChanged),
      );
      expect(reports, [usage]);
    },
  );
  check(
    'Chat EOF with a pending call keeps text but never executes the call',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        writeChatDelta(request.response, '前文');
        writeChatTool(request.response, 0, 'read_markdown', {});
      };
      await expectLater(run(), fails(AppErrorCode.modelStreamInterrupted));
      expect(deltas, ['前文']);
    },
  );
  check('HTTP body shorter than declared is interrupted during SSE', () async {
    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      final bytes = utf8.encode(
        'data: {"choices":[{"delta":{"content":"部分"}}]}\n\n',
      );
      response.contentLength = bytes.length + 10;
      final socket = await response.detachSocket();
      socket.add(bytes);
      await socket.close();
    };
    await expectLater(run(), fails(AppErrorCode.modelStreamInterrupted));
    expect(deltas, ['部分']);
  });
  check('SSE can end inside the first JSON event', () async {
    server.handler = (request) async {
      startModelSse(request.response);
      request.response.write('data: {"choices":');
    };
    await expectLater(run(), fails(AppErrorCode.modelStreamInterrupted));
    expect(deltas, isEmpty);
  });
  for (final (name, tail, code) in [
    (
      'unfinished JSON at EOF',
      '{"choices":',
      AppErrorCode.modelStreamInterrupted,
    ),
    (
      'malformed complete event',
      '{"choices":\n\n',
      AppErrorCode.modelResponseInvalid,
    ),
    ('illegal JSON before EOF', '{invalid', AppErrorCode.modelResponseInvalid),
  ]) {
    check('SSE distinguishes $name', () async {
      server.handler = (request) async {
        startModelSse(request.response);
        writeChatDelta(request.response, '前文');
        request.response.write('data: $tail');
      };
      await expectLater(run(), fails(code));
      expect(deltas, ['前文']);
    });
  }
  const responseDelta = {'type': 'response.output_text.delta', 'delta': '开头'};
  check('Responses EOF without completion stays incomplete', () async {
    server.handler = (request) async {
      startModelSse(request.response);
      frame(request.response, responseDelta);
    };
    await expectLater(
      run(protocol: ModelProtocol.responses),
      fails(AppErrorCode.modelStreamInterrupted),
    );
    expect(deltas, ['开头']);
  });
  const incompleteCall = {
    'type': 'function_call',
    'status': 'incomplete',
    'name': 'read_markdown',
    'arguments': '{}',
    'call_id': 'partial',
  };
  check(
    'Responses incomplete output adds only the unseen text suffix',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        frame(request.response, responseDelta);
        frame(request.response, {
          'type': 'response.incomplete',
          'response': {
            'incomplete_details': {'reason': 'max_output_tokens'},
            'output': [
              incompleteCall,
              {
                'type': 'message',
                'content': [
                  {'type': 'output_text', 'text': '开头末尾'},
                ],
              },
            ],
            'usage': {'total_tokens': 18},
          },
        });
      };
      await expectLater(
        run(protocol: ModelProtocol.responses),
        fails(AppErrorCode.modelOutputLimit),
      );
      expect(deltas, ['开头', '末尾']);
      expect(reports, [
        {'total_tokens': 18},
      ]);
    },
  );
  check(
    'Responses cannot execute an incomplete call in a completed wrapper',
    () async {
      server.handler = (request) async {
        startModelSse(request.response);
        frame(request.response, {
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [incompleteCall],
          },
        });
      };
      await expectLater(
        run(protocol: ModelProtocol.responses),
        fails(AppErrorCode.modelResponseInvalid),
      );
    },
  );
}

void main() => streamRecoveryTransportTests();
