import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';

class _LoopbackHttp extends HttpOverrides {}

typedef _Capture = ({List<SessionStreamEvent> events, Object? error});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ModelServer server;
  late OpenCodeSessionStore store;
  const session = 'synthetic-session';
  const localTool = SessionModelTool(
    name: 'read_note',
    description: 'Read a synthetic note',
    parameters: {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
      },
    },
  );

  setUp(() async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = previous);
    server = await ModelServer.create();
    addTearDown(server.close);
    final directory = await Directory.systemTemp.createTemp('model-protocol-');
    addTearDown(() => directory.delete(recursive: true));
    store = await OpenCodeSessionStore.open(
      File('${directory.path}/session.sqlite3'),
    );
    addTearDown(store.close);
    store.create(sessionId: session, workspaceId: 'fixture');
  });

  ({SessionRunCoordinator coordinator, Future<_Capture> done}) read({
    ModelProtocol protocol = ModelProtocol.chatCompletions,
    void Function(SessionStreamEvent)? observe,
    List<SessionModelMessage> messages = const [
      SessionModelMessage(
        role: 'system',
        content: [
          {'type': 'text', 'text': 'As a test.'},
        ],
      ),
      SessionModelMessage(
        role: 'user',
        content: [
          {'type': 'text', 'text': 'Read.'},
        ],
      ),
    ],
    bool toolsDisabled = false,
    int? outputTokens,
    Duration idleTimeout = const Duration(minutes: 15),
  }) {
    final config = ModelConfig(
      id: ModelConfig.newId(),
      name: 'Synthetic model',
      model: 'fixture',
      endpoint: server.endpoint,
      provider: ModelProvider.custom,
      protocol: protocol,
    );
    final transport = OpenCodeModelTransport(
      clientFactory: server.client,
      idleTimeout: idleTimeout,
      authorize: (_) => (config: config, key: 'local-fixture-key'),
    );
    final settled = Completer<_Capture>();
    final coordinator = SessionRunCoordinator(
      store,
      reportLifecycleFailure: (error, stack) =>
          fail('Coordinator error: $error'),
      drain: (context) async {
        final events = <SessionStreamEvent>[];
        Object? error;
        try {
          await for (final event in transport.stream(
            SessionRunnerRequest(
              sessionId: session,
              assistantMessageId: 'assistant',
              agent: 'build',
              model: const SessionModelRef(
                providerId: 'fixture',
                id: 'fixture',
              ),
              messages: messages,
              tools: const [localTool],
              cancellation: context.cancellation,
              toolsDisabled: toolsDisabled,
              outputTokens: outputTokens,
            ),
          )) {
            events.add(event);
            observe?.call(event);
          }
        } catch (failure) {
          error = failure;
        }
        settled.complete((events: events, error: error));
      },
    );
    addTearDown(coordinator.close);
    final done = coordinator
        .run(session)
        .then(
          (_) => settled.future,
          onError: (Object error, StackTrace stack) {
            if (error is SessionRunInterrupted) return settled.future;
            Error.throwWithStackTrace(error, stack);
          },
        );
    return (
      coordinator: coordinator,
      done: done.whenComplete(coordinator.close),
    );
  }

  void frame(HttpResponse reply, Map<String, Object?> data) =>
      reply.write('data: ${jsonEncode(data)}\n\n');
  void endChat(HttpResponse reply) => reply.write('data: [DONE]\n\n');

  // openai-chat.ts:1218–1241,1268–1307. Chat has no item.done per tool.
  test(
    'Chat waits for the protocol halt, then emits the call and final usage',
    () async {
      final barrier = Completer<void>(), halt = Completer<void>();
      final calls = <SessionToolCall>[];
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        frame(reply, {
          'choices': [
            {
              'delta': {'reasoning_content': 'private'},
            },
          ],
        });
        writeChatDelta(reply, 'visible');
        writeChatTool(reply, 0, 'read_note', {'path': 'a.md'});
        frame(reply, {
          'choices': [
            {'finish_reason': 'tool_calls', 'delta': {}},
          ],
        });
        await reply.flush();
        await halt.future;
        frame(reply, {
          'choices': [],
          'usage': {
            'prompt_tokens': 14,
            'completion_tokens': 7,
            'prompt_tokens_details': {'cached_tokens': 5},
            'completion_tokens_details': {'reasoning_tokens': 2},
            'cost': 0.12,
          },
        });
        endChat(reply);
      };

      final run = read(
        outputTokens: 123,
        observe: (event) {
          if (event is SessionToolInputDelta && !barrier.isCompleted) {
            barrier.complete();
          }
          if (event is SessionToolCall) calls.add(event);
        },
      );
      try {
        await barrier.future.timeout(const Duration(seconds: 5));
        expect(calls, isEmpty);
      } finally {
        halt.complete();
      }
      final got = await run.done;
      expect(got.error, isNull);
      expect(
        got.events.whereType<SessionReasoningDelta>().single.text,
        'private',
      );
      expect(got.events.whereType<SessionTextDelta>().single.text, 'visible');
      expect(calls.single.input, {'path': 'a.md'});
      expect(calls.single.providerExecuted, isFalse);
      final finish = got.events.last as SessionModelFinish;
      expect(finish.reason, 'tool-calls');
      expect(finish.rawFinish, 'tool_calls');
      expect(finish.cost, 0.12);
      expect(finish.usage, {
        'input': 9,
        'output': 5,
        'reasoning': 2,
        'cache': {'read': 5, 'write': 0},
      });
      expect(server.paths, ['/v1/chat/completions']);
      expect(server.authorizations, ['Bearer local-fixture-key']);
      expect(server.bodies.single['max_tokens'], 123);
      expect(server.bodies.single['messages'], [
        {'role': 'system', 'content': 'As a test.'},
        {'role': 'user', 'content': 'Read.'},
      ]);
    },
  );

  test(
    'Chat incomplete EOF and malformed frames are distinguishable',
    () async {
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        writeChatDelta(reply, 'visible before EOF');
        writeChatTool(reply, 0, 'read_note', {'path': 'a.md'});
        // No finish_reason: transport EOF alone never confirms the call.
      };
      final dropped = await read().done;
      expect(dropped.events.whereType<SessionToolCall>(), isEmpty);
      expect(dropped.events.whereType<SessionModelFinish>(), isEmpty);
      expect(
        dropped.events.whereType<SessionTextDelta>().single.text,
        'visible before EOF',
      );
      expect(
        dropped.error,
        isA<SessionModelStreamException>().having(
          (error) => error.kind,
          'kind',
          SessionModelErrorKind.interrupted,
        ),
      );

      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        reply.write('data: {invalid}\n\n');
      };
      final malformed = await read().done;
      expect(
        malformed.error,
        isA<SessionModelStreamException>().having(
          (error) => error.kind,
          'kind',
          SessionModelErrorKind.malformed,
        ),
      );
      expect(malformed.events.whereType<SessionModelFinish>(), isEmpty);
    },
  );

  test(
    'a clean Chat length finish does not confirm parseable arguments',
    () async {
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        writeChatTool(reply, 0, 'read_note', {'path': 'a.md'});
        frame(reply, {
          'choices': [
            {'finish_reason': 'length', 'delta': {}},
          ],
        });
        endChat(reply);
      };
      final got = await read().done;
      expect(got.error, isNull);
      expect(got.events.whereType<SessionToolCall>(), isEmpty);
      expect(
        got.events.whereType<SessionModelFinish>().single.reason,
        'length',
      );
      expect(server.bodies.single['max_tokens'], 32000);
    },
  );

  // open-responses.ts:1210–1326,1378–1432.
  test(
    'Responses confirms the item, not arguments.done or an incomplete wrapper',
    () async {
      final provisional = Completer<void>(), allowItem = Completer<void>();
      final confirmed = Completer<void>(), allowTerminal = Completer<void>();
      final calls = <SessionToolCall>[];
      final item = {
        'id': 'fc_local',
        'type': 'function_call',
        'call_id': 'call-local',
        'name': 'read_note',
      };
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        frame(reply, {
          'type': 'response.output_item.added',
          'item': {...item, 'status': 'in_progress'},
        });
        frame(reply, {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_local',
          'delta': '{"path":"pending.md"}',
        });
        frame(reply, {
          'type': 'response.function_call_arguments.done',
          'item_id': 'fc_local',
          'arguments': '{"path":"final.md"}',
        });
        frame(reply, {
          'type': 'response.output_text.delta',
          'item_id': 'msg_visible',
          'delta': 'barrier',
        });
        await reply.flush();
        await allowItem.future;
        frame(reply, {
          'type': 'response.output_item.done',
          'item': {
            ...item,
            'status': 'completed',
            'arguments': '{"path":"final.md"}',
          },
        });
        await reply.flush();
        await allowTerminal.future;
        frame(reply, {
          'type': 'response.completed',
          'response': {
            'id': 'response-local',
            'status': 'completed',
            'output': [
              {
                ...item,
                'status': 'completed',
                'arguments': '{"path":"final.md"}',
              },
              {
                ...item,
                'id': 'fc_partial',
                'call_id': 'call-partial',
                'status': 'incomplete',
                'arguments': '{}',
              },
            ],
          },
        });
      };
      final run = read(
        protocol: ModelProtocol.responses,
        observe: (event) {
          if (event is SessionTextDelta && !provisional.isCompleted) {
            provisional.complete();
          }
          if (event is SessionToolCall) {
            calls.add(event);
            if (!confirmed.isCompleted) confirmed.complete();
          }
        },
      );
      try {
        await provisional.future.timeout(const Duration(seconds: 5));
        expect(calls, isEmpty);
        allowItem.complete();
        await confirmed.future.timeout(const Duration(seconds: 5));
        expect(calls.single.input, {'path': 'final.md'});
      } finally {
        if (!allowItem.isCompleted) allowItem.complete();
        allowTerminal.complete();
      }
      final got = await run.done;
      expect(got.error, isNull);
      expect(calls.map((call) => call.id), ['call-local']);
      expect(
        got.events.whereType<SessionModelFinish>().single.reason,
        'tool-calls',
      );
      expect(server.paths, ['/v1/responses']);
    },
  );

  test('Responses recovers tracked output without item ID or status and does not rerun a done call', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      const tracked = {
        'type': 'function_call',
        'call_id': 'call-tracked',
        'name': 'read_note',
      };
      const doneOnly = {
        'type': 'function_call',
        'call_id': 'call-done-only',
        'name': 'read_note',
        'arguments': '{"path":"early.md"}',
      };
      frame(reply, {
        'type': 'response.output_item.added',
        'output_index': 0,
        'item': {...tracked, 'status': 'in_progress'},
      });
      frame(reply, {
        'type': 'response.function_call_arguments.delta',
        'output_index': 0,
        'item_id': 'fc_compat_alias',
        'delta': '{"path":"provisional.md"}',
      });
      frame(reply, {
        'type': 'response.output_item.done',
        'output_index': 1,
        'item': doneOnly,
      });
      // Repeated terminal output is a snapshot, not another item.done.
      frame(reply, {
        'type': 'response.completed',
        'response': {
          'output': [
            {...tracked, 'arguments': '{"path":"authoritative.md"}'},
            doneOnly,
          ],
        },
      });
    };
    final got = await read(protocol: ModelProtocol.responses).done;
    expect(got.error, isNull);
    final calls = got.events.whereType<SessionToolCall>().toList();
    expect(calls.map((call) => call.id), ['call-done-only', 'call-tracked']);
    expect(calls.map((call) => call.recordInput['path']), [
      'early.md',
      'authoritative.md',
    ]);
    final trackedStart = got.events.whereType<SessionToolInputStart>().first;
    final itemId = (trackedStart.native!['fixture'] as Map)['itemId'];
    expect(itemId, matches(RegExp(r'^fc_[0-9a-f]{32}$')));
    expect((calls.last.native!['fixture'] as Map)['itemId'], itemId);
    expect(
      got.events.whereType<SessionModelFinish>().single.reason,
      'tool-calls',
    );
  });

  test('Responses keeps distinct items with a duplicate call ID visible to the publisher', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      for (final (index, path) in [(0, 'a.md'), (1, 'b.md')]) {
        final item = {
          'id': 'fc_$index',
          'type': 'function_call',
          'call_id': 'duplicate-call',
          'name': 'read_note',
          'arguments': jsonEncode({'path': path}),
        };
        frame(reply, {
          'type': 'response.output_item.added',
          'output_index': index,
          'item': {...item, 'status': 'in_progress'},
        });
        frame(reply, {
          'type': 'response.output_item.done',
          'output_index': index,
          'item': {...item, 'status': 'completed'},
        });
      }
      frame(reply, {
        'type': 'response.completed',
        'response': {'status': 'completed'},
      });
    };
    final got = await read(protocol: ModelProtocol.responses).done;
    expect(got.error, isNull);
    final starts = got.events.whereType<SessionToolInputStart>().toList();
    expect(starts.map((event) => event.id), [
      'duplicate-call',
      'duplicate-call',
    ]);
    expect(starts.map((event) => (event.native!['fixture'] as Map)['itemId']), [
      'fc_0',
      'fc_1',
    ]);
    // This fixture reads provider events only. The runner sees the repeated
    // input start and fails the step before the second call can dispatch.
    expect(
      got.events.whereType<SessionToolCall>().map(
        (call) => call.recordInput['path'],
      ),
      ['a.md', 'b.md'],
    );
  });

  for (final (label, firstId, secondId) in [
    ('same existing ID', 'fc_again', 'fc_again'),
    ('missing IDs', null, null),
    ('changed provider ID', 'fc_again', 'fc_alias'),
  ]) {
    test(
      'Responses preserves two independent item.done frames with $label',
      () async {
        server.handler = (request) async {
          final reply = request.response;
          startModelSse(reply);
          const item = {
            'type': 'function_call',
            'call_id': 'repeat-call',
            'name': 'read_note',
            'status': 'completed',
            'arguments': '{"path":"only-once.md"}',
          };
          for (final id in [firstId, secondId]) {
            frame(reply, {
              'type': 'response.output_item.done',
              'output_index': 0,
              'item': {...item, 'id': ?id},
            });
          }
          frame(reply, {
            'type': 'response.completed',
            'response': {
              'output': [item],
            },
          });
        };
        final got = await read(protocol: ModelProtocol.responses).done;
        expect(got.error, isNull);
        final starts = got.events.whereType<SessionToolInputStart>().toList();
        expect(starts.map((event) => event.id), ['repeat-call', 'repeat-call']);
        // open-responses.ts:995–1013,1509–1537. Only added claims a slot;
        // done-only items resolve their explicit or generated ID independently.
        final itemIds = starts
            .map((event) => (event.native!['fixture'] as Map)['itemId'])
            .toList();
        final generatedId = matches(RegExp(r'^fc_[0-9a-f]{32}$'));
        expect(itemIds, [firstId ?? generatedId, secondId ?? generatedId]);
        if (firstId == null && secondId == null) {
          expect(itemIds.last, isNot(itemIds.first));
        }
        final calls = got.events.whereType<SessionToolCall>();
        expect(
          calls.map((event) => (event.native!['fixture'] as Map)['itemId']),
          itemIds,
        );
        expect(
          got.events.whereType<SessionModelFinish>().single.reason,
          'tool-calls',
        );
      },
    );
  }

  for (final status in ['completed', 'incomplete']) {
    test(
      'Responses $status closes the streamed text without a terminal array replacement',
      () async {
        server.handler = (request) async {
          final reply = request.response;
          startModelSse(reply);
          const item = {'id': 'msg_streamed', 'type': 'message'};
          frame(reply, {
            'type': 'response.output_item.added',
            'output_index': 0,
            'item': item,
          });
          frame(reply, {
            'type': 'response.output_text.delta',
            'output_index': 0,
            'item_id': 'msg_streamed',
            'delta': 'STREAMED',
          });
          frame(reply, {
            'type': 'response.$status',
            'response': {
              'status': status,
              if (status == 'incomplete')
                'incomplete_details': {'reason': 'max_output_tokens'},
              'output': [
                {
                  ...item,
                  'content': [
                    {'type': 'output_text', 'text': 'TERMINAL'},
                  ],
                },
                {
                  'id': 'msg_not_streamed',
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': 'NOT STREAMED'},
                  ],
                },
              ],
            },
          });
        };
        final got = await read(protocol: ModelProtocol.responses).done;
        expect(got.error, isNull);
        expect(
          got.events.whereType<SessionTextStart>().single.id,
          'msg_streamed',
        );
        expect(
          got.events.whereType<SessionTextDelta>().single.text,
          'STREAMED',
        );
        final end = got.events.whereType<SessionTextEnd>().single;
        expect(end.id, 'msg_streamed');
        expect(end.text, isNull);
        expect(
          got.events.whereType<SessionModelFinish>().single.reason,
          status == 'completed' ? 'stop' : 'length',
        );
      },
    );
  }

  test(
    'Responses output_item.done supplies explicit authoritative text',
    () async {
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        const item = {'id': 'msg_explicit', 'type': 'message'};
        frame(reply, {
          'type': 'response.output_item.added',
          'output_index': 0,
          'item': item,
        });
        frame(reply, {
          'type': 'response.output_text.delta',
          'output_index': 0,
          'item_id': 'msg_explicit',
          'delta': 'STREAMED',
        });
        frame(reply, {
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': {
            ...item,
            'content': [
              {'type': 'output_text', 'text': 'EXPLICIT'},
            ],
          },
        });
        frame(reply, {
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [
              {
                ...item,
                'content': [
                  {'type': 'output_text', 'text': 'TERMINAL'},
                ],
              },
            ],
          },
        });
      };
      final got = await read(protocol: ModelProtocol.responses).done;
      expect(got.error, isNull);
      expect(got.events.whereType<SessionTextDelta>().single.text, 'STREAMED');
      expect(got.events.whereType<SessionTextEnd>().single.text, 'EXPLICIT');
    },
  );

  for (final (label, content, expected) in <(String, Object?, String?)>[
    (
      'empty output text',
      [
        {'type': 'output_text', 'text': ''},
      ],
      '',
    ),
    (
      'empty refusal',
      [
        {'type': 'refusal', 'refusal': ''},
      ],
      '',
    ),
    ('absent content', null, null),
    (
      'invalid content',
      [
        {'type': 'refusal', 'refusal': 42},
        false,
      ],
      null,
    ),
    ('non-array content', {'type': 'output_text', 'text': ''}, null),
  ]) {
    test(
      'Responses explicit item.done with $label resolves the draft',
      () async {
        server.handler = (request) async {
          final reply = request.response;
          startModelSse(reply);
          const item = {'id': 'msg_1', 'type': 'message'};
          frame(reply, {
            'type': 'response.output_item.added',
            'item': {...item, 'phase': 'commentary'},
          });
          frame(reply, {
            'type': 'response.output_text.delta',
            'item_id': 'msg_1',
            'delta': 'Draft',
          });
          frame(reply, {
            'type': 'response.output_text.done',
            'item_id': 'msg_1',
            'text': 'Part final',
          });
          frame(reply, {
            'type': 'response.output_item.done',
            'item': {...item, 'phase': 'final_answer', 'content': ?content},
          });
          frame(reply, {
            'type': 'response.completed',
            'response': {'id': 'resp_1'},
          });
        };
        final got = await read(protocol: ModelProtocol.responses).done;
        expect(got.error, isNull);
        expect(got.events.whereType<SessionTextDelta>().single.text, 'Draft');
        final end = got.events.whereType<SessionTextEnd>().single;
        expect(end.text, expected);
        expect(end.native, {
          'fixture': {'itemId': 'msg_1', 'phase': 'final_answer'},
        });
      },
    );
  }

  for (final (kind, field) in [
    ('output_text', 'text'),
    ('refusal', 'refusal'),
  ]) {
    test(
      'Responses explicit empty $kind without a draft has no text block',
      () async {
        server.handler = (request) async {
          final reply = request.response;
          startModelSse(reply);
          const item = {'id': 'msg_1', 'type': 'message'};
          frame(reply, {'type': 'response.output_item.added', 'item': item});
          frame(reply, {
            'type': 'response.$kind.done',
            'item_id': 'msg_1',
            field: '',
          });
          frame(reply, {
            'type': 'response.output_item.done',
            'item': {
              ...item,
              'content': [
                {'type': kind, field: ''},
              ],
            },
          });
          frame(reply, {
            'type': 'response.completed',
            'response': {'id': 'resp_1'},
          });
        };
        final got = await read(protocol: ModelProtocol.responses).done;
        expect(got.error, isNull);
        expect(got.events.whereType<SessionTextStart>(), isEmpty);
        expect(got.events.whereType<SessionTextDelta>(), isEmpty);
        expect(got.events.whereType<SessionTextEnd>(), isEmpty);
      },
    );
  }

  test('Responses completed without output settles only valid open argument buffers', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      Map<String, Object?> item(String id, [String? arguments]) => {
        'id': id,
        'type': 'function_call',
        'call_id': 'call-$id',
        'name': 'read_note',
        'arguments': ?arguments,
      };
      for (final pending in [
        item('good', '{"path":"a.md"}'),
        item('bad', '{"path":'),
        item('unfinished', '{"path":"do-not-run.md"}'),
        item('zero'),
      ]) {
        frame(reply, {'type': 'response.output_item.added', 'item': pending});
      }
      frame(reply, {
        'type': 'response.output_item.done',
        'item': {
          ...item('unfinished', '{"path":"do-not-run.md"}'),
          'status': 'incomplete',
        },
      });
      frame(reply, {
        'type': 'response.output_item.done',
        'item': {
          ...item('unfinished', '{"path":"do-not-run.md"}'),
          'status': 'completed',
        },
      });
      frame(reply, {
        'type': 'response.output_item.added',
        'item': {
          'id': 'missing-call-id',
          'type': 'function_call',
          'name': 'read_note',
          'arguments': '{}',
        },
      });
      frame(reply, {
        'type': 'response.completed',
        'response': {'status': 'completed'},
      });
    };
    final got = await read(protocol: ModelProtocol.responses).done;
    expect(got.error, isNull);
    final calls = got.events.whereType<SessionToolCall>().toList();
    expect(calls.map((call) => call.id), ['call-good', 'call-zero']);
    expect(calls.last.input, isEmpty);
    final bad = got.events.whereType<SessionToolInputError>().single;
    expect(bad.id, 'call-bad');
    expect(bad.raw, '{"path":');
    expect(
      got.events.whereType<SessionModelFinish>().single.reason,
      'tool-calls',
    );
  });

  test('a Responses incomplete terminal never confirms parseable pending arguments', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      const item = {
        'id': 'fc_open',
        'type': 'function_call',
        'call_id': 'call-open',
        'name': 'read_note',
        'arguments': '{"path":"do-not-run.md"}',
      };
      frame(reply, {'type': 'response.output_item.added', 'item': item});
      frame(reply, {
        'type': 'response.function_call_arguments.done',
        'item_id': 'fc_open',
        'arguments': item['arguments'],
      });
      frame(reply, {
        'type': 'response.incomplete',
        'response': {
          'status': 'incomplete',
          'incomplete_details': {'reason': 'max_output_tokens'},
          'output': [item],
        },
      });
    };
    final got = await read(protocol: ModelProtocol.responses).done;
    expect(got.error, isNull);
    expect(got.events.whereType<SessionToolCall>(), isEmpty);
    expect(got.events.whereType<SessionModelFinish>().single.reason, 'length');
  });

  for (final protocol in ModelProtocol.values) {
    test('exclusive token groups and raw usage for $protocol', () async {
      final chat = protocol == ModelProtocol.chatCompletions;
      const responsesUsage = {
        'input_tokens': 14,
        'output_tokens': 7,
        'input_tokens_details': {'cached_tokens': 5, 'cache_write_tokens': 1},
        'output_tokens_details': {'reasoning_tokens': 2},
        'total_tokens': 21,
      };
      // Some Chat-compatible providers report completion outside reasoning.
      const chatUsage = {
        'prompt_tokens': 14,
        'completion_tokens': 7,
        'prompt_cache_hit_tokens': 5,
        'cache_created_input_tokens': 1,
        'reasoning_tokens': 2,
        'total_tokens': 23,
      };
      final rawUsage = chat ? chatUsage : responsesUsage;
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        if (chat) {
          frame(reply, {
            'choices': [
              {'finish_reason': 'stop', 'delta': {}},
            ],
            'usage': rawUsage,
          });
          endChat(reply);
        } else {
          frame(reply, {
            'type': 'response.completed',
            'response': {'status': 'completed', 'usage': rawUsage},
          });
        }
      };
      final got = await read(protocol: protocol).done;
      expect(got.error, isNull);
      final finish = got.events.whereType<SessionModelFinish>().single;
      expect(finish.usage, {
        'input': 8,
        'output': chat ? 7 : 5,
        'reasoning': 2,
        'cache': {'read': 5, 'write': 1},
      });
      expect((finish.native!['fixture'] as Map)['usage'], rawUsage);
    });
  }

  test('Chat accepts an orderly HTTP halt after finish_reason', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      writeChatTool(reply, 0, 'read_note', {'path': 'a.md'});
      frame(reply, {
        'choices': [
          {'finish_reason': 'tool_calls', 'delta': {}},
        ],
      });
      reply.write('data: null\n\ndata: : keepalive\n\n');
      // onHalt runs on an orderly EOF, not on a broken HTTP body.
    };
    final got = await read().done;
    expect(got.error, isNull);
    expect(got.events.whereType<SessionToolCall>().single.input, {
      'path': 'a.md',
    });
    expect(
      got.events.whereType<SessionModelFinish>().single.reason,
      'tool-calls',
    );
  });

  test('Responses normalizes indexed items and settles reasoning summaries in order', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      frame(reply, {
        'type': 'response.output_item.added',
        'output_index': 0,
        'item': {'id': 'rs_open', 'type': 'reasoning'},
      });
      frame(reply, {
        'type': 'response.reasoning_summary_text.done',
        'output_index': 0,
        'item_id': 'rs_alias',
        'summary_index': 0,
        'text': 'First',
      });
      frame(reply, {
        'type': 'response.reasoning_summary_part.added',
        'output_index': 0,
        'item_id': 'rs_alias_2',
        'summary_index': 1,
      });
      frame(reply, {
        'type': 'response.reasoning_summary_text.delta',
        'output_index': 0,
        'item_id': 'rs_alias_3',
        'summary_index': 1,
        'delta': 'Second',
      });
      frame(reply, {
        'type': 'response.output_item.done',
        'output_index': 0,
        'item': {
          'id': 'rs_closed',
          'type': 'reasoning',
          'encrypted_content': 'opaque fixture',
          'summary': [
            {'type': 'summary_text', 'text': 'First'},
            {'type': 'summary_text', 'text': 'Second'},
          ],
        },
      });
      frame(reply, {
        'type': 'response.completed',
        'response': {'status': 'completed'},
      });
    };
    final got = await read(protocol: ModelProtocol.responses).done;
    expect(got.error, isNull);
    expect(
      got.events.map(
        (event) => switch (event) {
          SessionReasoningStart(:final id) => 'start:$id',
          SessionReasoningDelta(:final id, :final text) => 'delta:$id:$text',
          SessionReasoningEnd(:final id) => 'end:$id',
          SessionModelFinish(:final reason) => 'finish:$reason',
          _ => 'unexpected',
        },
      ),
      [
        'start:rs_open:0',
        'delta:rs_open:0:First',
        'end:rs_open:0',
        'start:rs_open:1',
        'delta:rs_open:1:Second',
        'end:rs_open:1',
        'finish:stop',
      ],
    );
    expect(got.events.whereType<SessionReasoningEnd>().last.native, {
      'fixture': {
        'itemId': 'rs_open',
        'reasoningEncryptedContent': 'opaque fixture',
      },
    });
  });

  test('Responses replays a hosted result and local output under their actual owners', () async {
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      frame(reply, {
        'type': 'response.completed',
        'response': {'status': 'completed'},
      });
    };
    const hosted = {
      'id': 'ws_0',
      'type': 'web_search_call',
      'status': 'completed',
    };
    final got = await read(
      protocol: ModelProtocol.responses,
      toolsDisabled: true,
      messages: const [
        SessionModelMessage(
          role: 'system',
          content: [
            {'type': 'text', 'text': 'System'},
          ],
        ),
        SessionModelMessage(
          role: 'user',
          content: [
            {'type': 'text', 'text': 'User'},
          ],
        ),
        SessionModelMessage(
          role: 'assistant',
          content: [
            {
              'type': 'tool-call',
              'id': 'ws_0',
              'name': 'web_search',
              'providerExecuted': true,
              'input': {},
            },
            {
              'type': 'tool-result',
              'id': 'ws_0',
              'name': 'web_search',
              'providerExecuted': true,
              'content': [
                {'type': 'text', 'text': 'Hosted'},
              ],
              'native': {
                'fixture': {'itemId': 'ws_0', 'hostedItem': hosted},
              },
            },
            {
              'type': 'tool-call',
              'id': 'call_0',
              'name': 'read_note',
              'input': {'path': 'a.md'},
            },
          ],
        ),
        SessionModelMessage(
          role: 'tool',
          content: [
            {
              'type': 'tool-result',
              'id': 'call_0',
              'name': 'read_note',
              'content': [
                {'type': 'text', 'text': 'Local result'},
              ],
            },
          ],
        ),
      ],
    ).done;
    expect(got.error, isNull);
    final body = server.bodies.single;
    expect(body['tool_choice'], 'none');
    expect(body['tools'], isNotEmpty);
    final input = (body['input'] as List).cast<Map>();
    expect(input.map((part) => part['type']), [
      'message',
      'message',
      'web_search_call',
      'function_call',
      'function_call_output',
    ]);
    expect(input[2], hosted);
    expect(input[3]['arguments'], '{"path":"a.md"}');
    expect(input.last, {
      'type': 'function_call_output',
      'call_id': 'call_0',
      'output': 'Local result',
    });
  });

  test('configured body timeout is a retryable Transport Timeout', () async {
    final release = Completer<void>();
    server.handler = (request) async {
      final reply = request.response;
      startModelSse(reply);
      writeChatDelta(reply, 'before stall');
      await reply.flush();
      await release.future;
    };
    try {
      final got = await read(idleTimeout: const Duration(milliseconds: 100))
          .done
          .timeout(const Duration(seconds: 5));
      expect(
        got.events.whereType<SessionTextDelta>().single.text,
        'before stall',
      );
      expect(got.events.whereType<SessionModelFinish>(), isEmpty);
      expect(
        got.error,
        isA<SessionModelStreamException>()
            .having((e) => e.kind, 'kind', SessionModelErrorKind.transport)
            .having((e) => e.code, 'code', 'Timeout')
            .having((e) => e.retryable, 'retryable', isTrue),
      );
    } finally {
      release.complete();
    }
  });

  test('HTTP Retry-After is usable on rate-limit failures', () async {
    server.handler = (request) async {
      request.response.statusCode = HttpStatus.tooManyRequests;
      request.response.headers.set('retry-after', '2');
    };
    final got = await read().done;
    expect(got.events, isEmpty);
    expect(
      got.error,
      isA<SessionModelStreamException>()
          .having((e) => e.code, 'provider code', 'rate_limit_exceeded')
          .having((e) => e.retryable, 'retryable', isTrue)
          .having((e) => e.retryAfterMs, 'retry after milliseconds', 2000),
    );
  });

  test(
    'runner interruption closes a live model stream without a fake finish',
    () async {
      final firstDelta = Completer<void>(), release = Completer<void>();
      server.handler = (request) async {
        final reply = request.response;
        startModelSse(reply);
        writeChatDelta(reply, 'before stop');
        await reply.flush();
        await release.future;
      };
      final run = read(
        observe: (event) {
          if (event is SessionTextDelta && !firstDelta.isCompleted) {
            firstDelta.complete();
          }
        },
      );
      try {
        await firstDelta.future.timeout(const Duration(seconds: 5));
        expect(run.coordinator.interrupt(session), isTrue);
        final got = await run.done.timeout(const Duration(seconds: 5));
        expect(got.error, isA<SessionRunInterrupted>());
        expect(got.events.whereType<SessionModelFinish>(), isEmpty);
      } finally {
        release.complete();
      }
    },
  );
}
