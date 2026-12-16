import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';

class _LoopbackHttp extends HttpOverrides {}

const _session = 'real-request-size';
const _summary = '## Objective\n- Continue the user task.';
const _private = 'provider-private-marker';

// Fixed OpenCode v2.5.0 provider-error.test.ts:61–140; a 413 is not a
// diagnostic proof that the token window is full.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (label, httpStatus, body, isTokenLimit) in [
    ('no body', 413, null, false),
    ('plain request-body cap', 413, 'Payload too large. $_private', false),
    (
      'gateway mislabels a byte cap as context',
      413,
      {
        'error': {
          'code': 'context_length_exceeded',
          'message': 'Request bodies must be at most 64 MiB. $_private',
        },
      },
      false,
    ),
    (
      'structured byte code',
      400,
      {
        'error': {'type': 'request_too_large', 'message': _private},
      },
      false,
    ),
    (
      'SSE request-body cap',
      200,
      {
        'error': {
          'code': 'context_length_exceeded',
          'message': 'Decoded body exceeds 2000000 bytes. $_private',
        },
      },
      false,
    ),
    (
      'affirmative context-token evidence',
      413,
      'Input exceeded this model context window limit. $_private',
      true,
    ),
  ]) {
    test('real provider $label remains on its own recovery route', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _LoopbackHttp();
      addTearDown(() => HttpOverrides.global = previous);
      final server = await ModelServer.create();
      addTearDown(server.close);
      final temp = await Directory.systemTemp.createTemp(
        'starmd-size-fixture-',
      );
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
        protocol: ModelProtocol.chatCompletions,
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
        select: (_) => const SessionRunnerSelection(
          agent: 'build',
          model: SessionModelRef(providerId: 'openai', id: 'synthetic'),
          system: [],
          compaction: SessionCompactionSettings(keep: 0),
        ),
        retryWait: (_) async {},
      );
      final failures = <Object>[];
      final coordinator = SessionRunCoordinator(
        store,
        drain: runner.drain,
        reportLifecycleFailure: (error, _) => failures.add(error),
      );
      addTearDown(coordinator.close);
      server.handler = (request) async {
        final response = request.response;
        if (server.bodies.length == 2) {
          response.statusCode = httpStatus;
          if (httpStatus == 200) {
            startModelSse(response);
            response.write('data: ${jsonEncode(body)}\n\n');
          } else if (body is String) {
            response.headers.contentType = ContentType.text;
            response.write(body);
          } else if (body != null) {
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(body));
          }
          return;
        }
        startModelSse(response);
        writeChatDelta(
          response,
          sent.last.toolsDisabled ? _summary : 'real fixture response',
        );
        finishChatSse(response);
      };
      Future<void> prompt(String text) async {
        await store.prompt(
          sessionId: _session,
          resume: false,
          prepare: (_) => {'text': text},
        );
      }

      await prompt('earlier history that can be summarized');
      await coordinator.run(_session);
      await prompt('current request');
      if (isTokenLimit) {
        await coordinator.run(_session);
        expect(sent.map((request) => request.toolsDisabled), [
          false,
          false,
          true,
          false,
        ]);
        expect(
          store
              .events(_session)
              .singleWhere((e) => e.kind == SessionEventKind.compactionStarted)
              .data['trigger'],
          'overflow',
        );
        expect(
          store
              .events(_session)
              .where((event) => event.kind == SessionEventKind.stepFailed),
          isEmpty,
        );
      } else {
        await expectLater(
          coordinator.run(_session),
          throwsA(
            isA<SessionRunFailure>().having(
              (error) => error.error['type'],
              'error type',
              'payload-too-large',
            ),
          ),
        );
        expect(sent, hasLength(2));
        expect(server.bodies, hasLength(2));
        final events = store.events(_session);
        expect(
          events.where(
            (event) => event.kind == SessionEventKind.retryScheduled,
          ),
          isEmpty,
        );
        expect(
          events.where(
            (event) => event.kind == SessionEventKind.compactionStarted,
          ),
          isEmpty,
        );
        expect(
          (events
                  .singleWhere(
                    (event) => event.kind == SessionEventKind.executionFailed,
                  )
                  .data['error']
              as Map)['type'],
          'payload-too-large',
        );
      }
      expect(
        jsonEncode([for (final event in store.events(_session)) event.data]),
        isNot(contains(_private)),
      );
      expect(failures, isEmpty);
    });
  }
}
