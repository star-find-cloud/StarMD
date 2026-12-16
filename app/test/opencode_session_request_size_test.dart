import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';
import 'support/opencode_session_responses_fixture.dart';

class _LoopbackHttp extends HttpOverrides {}

const _session = 'real-request-size';
const _summary = '## Objective\n- Continue the user task.';
const _private = 'provider-private-marker';
const _current = 'this exact current user request is still live';
final _history =
    'old exchange start ${'previous detail ' * 500} old exchange end';

const _tool = SessionModelTool(
  name: 'fixture_write',
  description: 'Record a local fixture effect',
  parameters: {'type': 'object'},
);

typedef _Failure = ({int status, Object? body});
const _bareByteCap = (status: 413, body: null);
const _plainByteCap = (status: 413, body: 'Payload too large. $_private');
const _streamedByteCap = (
  status: 200,
  body: {
    'error': {
      'code': 'context_length_exceeded',
      'message': 'Decoded body exceeds 2000000 bytes. $_private',
    },
  },
);

void _reject(HttpResponse response, _Failure failure) {
  final (status: status, body: body) = failure;
  response.statusCode = status;
  if (status == 200) {
    startModelSse(response);
    response.write('data: ${jsonEncode(body)}\n\n');
  } else if (body is String) {
    response.headers.contentType = ContentType.text;
    response.write(body);
  } else if (body != null) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
  }
}

final class _Fixture {
  _Fixture(this.server, this.database, this.store, this.coordinator, this.sent);
  final ModelServer server;
  final File database;
  final OpenCodeSessionStore store;
  final SessionRunCoordinator coordinator;
  final List<SessionRunnerRequest> sent;

  Future<void> prompt(String text) async {
    await store.prompt(
      sessionId: _session,
      resume: false,
      prepare: (_) => {'text': text},
    );
    await coordinator.run(_session);
  }

  Future<List<SessionEvent>> reopenedEvents() async {
    final reopened = await OpenCodeSessionStore.open(database);
    try {
      return reopened.events(_session);
    } finally {
      reopened.close();
    }
  }
}

Future<_Fixture> _fixture({
  ModelProtocol protocol = ModelProtocol.chatCompletions,
  SessionToolExecutor? executeTool,
}) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = _LoopbackHttp();
  addTearDown(() => HttpOverrides.global = previous);
  final server = await ModelServer.create();
  addTearDown(server.close);
  final temp = await Directory.systemTemp.createTemp('starmd-size-fixture-');
  addTearDown(() => temp.delete(recursive: true));
  final database = File('${temp.path}/session.sqlite3');
  final store = await OpenCodeSessionStore.open(database);
  addTearDown(store.close);
  store.create(sessionId: _session, workspaceId: 'fixture');
  final model = ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.custom,
    name: 'loopback',
    model: 'synthetic',
    endpoint: server.endpoint,
    protocol: protocol,
  );
  final transport = OpenCodeModelTransport(
    clientFactory: server.client,
    authorize: (_) => (config: model, key: 'test-key'),
  );
  final sent = <SessionRunnerRequest>[];
  final runner = OpenCodeSessionRunner(
    store,
    stream: (request) {
      sent.add(request);
      return transport.stream(request);
    },
    select: (_) => SessionRunnerSelection(
      agent: 'build',
      model: const SessionModelRef(providerId: 'openai', id: 'synthetic'),
      system: const [],
      tools: executeTool == null ? const [] : const [_tool],
      compaction: const SessionCompactionSettings(keep: 160, background: false),
    ),
    executeTool: executeTool,
    retryWait: (_) async {},
  );
  final failures = <Object>[];
  final coordinator = SessionRunCoordinator(
    store,
    drain: runner.drain,
    reportLifecycleFailure: (error, _) => failures.add(error),
  );
  addTearDown(() async {
    await coordinator.close();
    expect(failures, isEmpty);
  });
  return _Fixture(server, database, store, coordinator, sent);
}

Matcher get _payloadFailure => throwsA(
  isA<SessionRunFailure>().having(
    (error) => error.error['type'],
    'error type',
    'payload-too-large',
  ),
);

Iterable<SessionEvent> _events(
  List<SessionEvent> events,
  SessionEventKind kind,
) => events.where((event) => event.kind == kind);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // provider-error.test.ts:61–140, runner/step.ts:258–271: distinguish the
  // rejection cause and recover only before the original step sent output.
  for (final (label, failure, tokens, rejectFirstSummary) in [
    ('no body', _bareByteCap, false, false),
    ('plain request-body cap', _plainByteCap, false, true),
    (
      'gateway mislabels a byte cap as context',
      (
        status: 413,
        body: {
          'error': {
            'code': 'context_length_exceeded',
            'message': 'Request bodies must be at most 64 MiB. $_private',
          },
        },
      ),
      false,
      false,
    ),
    (
      'structured byte code',
      (
        status: 400,
        body: {
          'error': {'type': 'request_too_large', 'message': _private},
        },
      ),
      false,
      false,
    ),
    ('SSE request-body cap', _streamedByteCap, false, false),
    (
      'affirmative context-token evidence',
      (
        status: 413,
        body: 'Input exceeded this model context window limit. $_private',
      ),
      true,
      false,
    ),
  ]) {
    test(
      'real provider $label recovers according to the typed cause',
      () async {
        final fixture = await _fixture();
        final bodies = fixture.server.bodies;
        fixture.server.handler = (request) async {
          final response = request.response;
          if (bodies.length == 2) {
            _reject(response, failure);
            return;
          }
          if (rejectFirstSummary && bodies.length == 3) {
            _reject(response, _plainByteCap);
            return;
          }
          startModelSse(response);
          writeChatDelta(
            response,
            fixture.sent.last.toolsDisabled
                ? _summary
                : 'real fixture response',
          );
          finishChatSse(response);
        };

        await fixture.prompt(_history);
        await fixture.prompt(_current);
        expect(fixture.sent.map((request) => request.toolsDisabled), [
          false,
          false,
          true,
          if (rejectFirstSummary) true,
          false,
        ]);
        final firstSummary = jsonEncode(bodies[2]['messages']);
        if (tokens) {
          expect(firstSummary, isNot(contains(_history)));
        } else {
          // The byte-only failure supplies no evidence to prune the context.
          // First serialize the entire earlier exchange as inert text.
          expect(
            firstSummary,
            allOf(contains('[User]: $_history'), contains('[User]: $_current')),
          );
        }
        if (rejectFirstSummary) {
          final nextSummary = jsonEncode(bodies[3]['messages']);
          expect(
            utf8.encode(nextSummary).length,
            lessThan(utf8.encode(firstSummary).length),
          );
          expect(nextSummary, isNot(contains(_history)));
        }
        expect(
          jsonEncode(bodies.last['messages']),
          allOf(contains(_current), contains('conversation-checkpoint')),
        );
        final events = await fixture.reopenedEvents();
        final started = _events(
          events,
          SessionEventKind.compactionStarted,
        ).single;
        expect(started.data['trigger'], 'overflow');
        expect(started.data['cause'], tokens ? isNull : 'payload-too-large');
        expect(_events(events, SessionEventKind.compactionEnded), hasLength(1));
        expect(_events(events, SessionEventKind.stepFailed), isEmpty);
        expect(_events(events, SessionEventKind.executionFailed), isEmpty);
        expect(_events(events, SessionEventKind.retryScheduled), isEmpty);
        expect(
          jsonEncode([for (final event in events) event.data]),
          isNot(contains(_private)),
        );
      },
    );
  }

  test(
    'a second primary byte rejection cannot loop through more checkpoints',
    () async {
      final fixture = await _fixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        if (fixture.server.bodies.length == 2 ||
            fixture.server.bodies.length == 4) {
          _reject(response, _bareByteCap);
        } else {
          startModelSse(response);
          writeChatDelta(
            response,
            fixture.sent.last.toolsDisabled
                ? _summary
                : 'real fixture response',
          );
          finishChatSse(response);
        }
      };
      await fixture.prompt(_history);
      await expectLater(fixture.prompt(_current), _payloadFailure);
      expect(fixture.sent.map((request) => request.toolsDisabled), [
        false,
        false,
        true,
        false,
      ]);
      final events = await fixture.reopenedEvents();
      expect(_events(events, SessionEventKind.compactionStarted), hasLength(1));
      expect(_events(events, SessionEventKind.retryScheduled), isEmpty);
      final failed = _events(events, SessionEventKind.executionFailed).single;
      expect((failed.data['error'] as Map)['type'], 'payload-too-large');
    },
  );

  for (final afterOutput in [true, false]) {
    test(
      afterOutput
          ? 'a byte rejection after real tool dispatch never compacts or repeats the effect'
          : 'a byte rejection before continuation output compacts without replaying a settled tool',
      () async {
        final effect = Completer<void>();
        var effects = 0;
        final fixture = await _fixture(
          protocol: ModelProtocol.responses,
          executeTool: (_) {
            effects++;
            effect.complete();
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'one-shot tool completed'},
              ],
            );
          },
        );
        fixture.server.handler = (request) async {
          final number = fixture.server.bodies.length;
          final response = request.response;
          if (!afterOutput && number == 3) {
            _reject(response, _bareByteCap);
            return;
          }
          startModelSse(response);
          startOpenCodeResponse(response, 'resp_byte_$number');
          if (number != 2) {
            finishOpenCodeResponse(
              response,
              fixture.sent.last.toolsDisabled
                  ? _summary
                  : 'real fixture response',
            );
            return;
          }
          const item = {
            'type': 'function_call',
            'id': 'fc_one_shot',
            'call_id': 'call_one_shot',
            'name': 'fixture_write',
            'arguments': '{}',
            'status': 'completed',
          };
          writeOpenCodeResponseFrame(response, {
            'type': 'response.output_item.done',
            'output_index': 0,
            'item': item,
          });
          // The tested provider error arrives only after the actual local
          // handler was invoked, not merely after a streamed input fragment.
          await effect.future.timeout(const Duration(seconds: 5));
          if (afterOutput) {
            writeOpenCodeResponseFrame(response, {
              'type': 'error',
              'code': 'request_too_large',
              'message': 'Request too large. $_private',
            });
          } else {
            writeOpenCodeResponseFrame(response, {
              'type': 'response.completed',
              'response': {
                'id': 'resp_byte_2',
                'status': 'completed',
                'output': [item],
              },
            });
          }
        };
        await fixture.prompt(_history);
        if (afterOutput) {
          await expectLater(fixture.prompt(_current), _payloadFailure);
          expect(fixture.sent, hasLength(2));
        } else {
          await fixture.prompt(_current);
          expect(fixture.sent.map((request) => request.toolsDisabled), [
            false,
            false,
            false,
            true,
            false,
          ]);
          final summary = fixture.sent[3];
          expect(summary.tools, isEmpty);
          final parts = summary.messages.expand((message) => message.content);
          expect(parts.map((part) => part['type']), everyElement('text'));
          expect(
            parts.map((part) => part['text']).join('\n'),
            allOf(
              contains('[Assistant tool call]: fixture_write'),
              contains('[Tool result]: one-shot tool completed'),
            ),
          );
          expect(
            jsonEncode(fixture.server.bodies.last['input']),
            contains(_current),
          );
        }
        expect(effects, 1);
        final events = await fixture.reopenedEvents();
        expect(
          _events(events, SessionEventKind.toolSuccess).single.data['id'],
          'call_one_shot',
        );
        expect(_events(events, SessionEventKind.toolFailed), isEmpty);
        expect(
          _events(events, SessionEventKind.compactionStarted),
          hasLength(afterOutput ? 0 : 1),
        );
        expect(_events(events, SessionEventKind.retryScheduled), isEmpty);
      },
    );
  }
}
