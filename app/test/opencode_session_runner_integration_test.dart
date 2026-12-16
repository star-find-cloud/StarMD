import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';
import 'support/opencode_session_responses_fixture.dart';

class _LoopbackHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Upstream core/test/session-runner.test.ts:5004,5054,6488,7524.
  test('Responses executes completed calls concurrently and replays settled '
      'results after a dropped stream without running them again', () async {
    final oldHttp = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = oldHttp);
    final server = await ModelServer.create();
    addTearDown(server.close);
    final folder = await Directory.systemTemp.createTemp('session-runner-tls-');
    addTearDown(() => folder.delete(recursive: true));
    final database = File('${folder.path}/session.sqlite3');
    final store = await OpenCodeSessionStore.open(database);
    addTearDown(store.close);
    const session = 'session';
    store.create(sessionId: session, workspaceId: 'fixture');
    final providerCanClose = Completer<void>();
    final toolsCanFinish = Completer<void>();
    final twoCalls = Completer<void>();
    final localCalls = <String>[];
    final failures = <Object>[];
    final requestedWaits = <Duration>[];
    var inTool = 0;
    var maxActive = 0;
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'loopback Responses',
      model: 'synthetic',
      endpoint: server.endpoint,
      protocol: ModelProtocol.responses,
      contextTokens: 4096,
    );
    final transport = OpenCodeModelTransport(
      clientFactory: server.client,
      authorize: (_) => (config: model, key: 'synthetic-fixture-key'),
    );
    final runner = OpenCodeSessionRunner(
      store,
      stream: transport.stream,
      select: (_) => const SessionRunnerSelection(
        agent: 'build',
        model: SessionModelRef(providerId: 'openai', id: 'synthetic'),
        tools: [
          SessionModelTool(
            name: 'fixture_document',
            description: 'Returns a synthetic document acknowledgement',
            parameters: {
              'type': 'object',
              'properties': {
                'name': {'type': 'string'},
              },
              'required': ['name'],
            },
          ),
        ],
      ),
      executeTool: (invocation) async {
        localCalls.add(invocation.call.id);
        inTool++;
        if (inTool > maxActive) maxActive = inTool;
        if (localCalls.length == 2) twoCalls.complete();
        await toolsCanFinish.future;
        inTool--;
        return SessionLocalToolResult(
          content: [
            {
              'type': 'text',
              'text': 'accepted ${invocation.call.input['name']}',
            },
          ],
        );
      },
      retryWait: (delay) async => requestedWaits.add(delay),
    );
    final execution = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => failures.add(error),
    );
    addTearDown(() async {
      if (!toolsCanFinish.isCompleted) toolsCanFinish.complete();
      if (!providerCanClose.isCompleted) providerCanClose.complete();
      await execution.close();
    });

    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      if (server.bodies.length == 1) {
        startOpenCodeResponse(response, 'resp_dropped');
        for (final (index, name) in [(0, 'alpha.md'), (1, 'beta.md')]) {
          writeOpenCodeResponseCall(
            response,
            index: index,
            name: 'fixture_document',
            arguments: '{"name":"$name"}',
            completed: true,
          );
        }
        // Neither complete-looking JSON nor a hosted item is a local call.
        writeOpenCodeResponseCall(
          response,
          index: 2,
          name: 'fixture_document',
          arguments: '{"name":"not-confirmed.md"}',
          completed: false,
        );
        writeOpenCodeHostedSearch(response, index: 3);
        await response.flush();
        await providerCanClose.future;
        return; // EOF without response.completed.
      }
      startOpenCodeResponse(response, 'resp_next');
      finishOpenCodeResponse(response, 'Both documents were accepted.');
    };

    await store.prompt(
      sessionId: session,
      prepare: (_) => {'text': 'Process the two named documents'},
    );
    await twoCalls.future.timeout(const Duration(seconds: 6));
    expect(maxActive, 2);
    expect(server.bodies, hasLength(1));
    expect(localCalls, unorderedEquals(['call_0', 'call_1']));
    toolsCanFinish.complete();
    await _waitFor(
      () =>
          store
              .events(session)
              .where((event) => event.kind == SessionEventKind.toolSuccess)
              .length >=
          3,
    );
    providerCanClose.complete();
    await execution.awaitIdle(session).timeout(const Duration(seconds: 10));

    expect(localCalls, unorderedEquals(['call_0', 'call_1']));
    expect(failures, isEmpty);
    expect(requestedWaits, hasLength(1));
    expect(server.paths, ['/v1/responses', '/v1/responses']);
    expect(
      server.authorizations,
      List.filled(2, 'Bearer synthetic-fixture-key'),
    );
    final firstBody = server.bodies.first;
    expect(firstBody['model'], 'synthetic');
    expect(firstBody['max_output_tokens'], inInclusiveRange(1024, 4000));
    expect(firstBody['store'], false);
    expect(
      (firstBody['tools'] as List).whereType<Map>().single['name'],
      'fixture_document',
    );
    final firstInput = (firstBody['input'] as List).whereType<Map>();
    expect(firstInput.map((item) => item['role']), ['system', 'user']);
    expect(firstInput.first['content'].toString(), isNot(contains('shell')));
    final replay = (server.bodies[1]['input'] as List).whereType<Map>();
    expect(
      replay
          .where((item) => item['type'] == 'function_call_output')
          .map((item) => item['call_id']),
      containsAll(['call_0', 'call_1']),
    );

    final reopened = await OpenCodeSessionStore.open(database);
    addTearDown(reopened.close);
    final events = reopened.events(session);
    expect(
      events.where((event) => event.kind == SessionEventKind.retryScheduled),
      hasLength(1),
    );
    expect(
      events
          .where((event) => event.kind == SessionEventKind.toolCalled)
          .map((event) => (event.data['id'], event.data['executed'])),
      unorderedEquals([
        ('call_0', false),
        ('call_1', false),
        ('ws_provider', true),
      ]),
    );
    final assistants = reopened
        .messages(session)
        .where((message) => message.kind == SessionMessageKind.assistant);
    expect(assistants.last.payload['finish'], 'stop');
    expect(assistants.last.payload['tokens'], {
      'input': 9,
      'output': 5,
      'reasoning': 2,
      'cache': {'read': 5, 'write': 0},
    });
    expect(
      assistants.last.payload['content'].toString(),
      contains('Both documents were accepted.'),
    );
    expect(
      reopened.executionSummary(session).outcome,
      SessionExecutionOutcome.succeeded,
    );
  });
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = Stopwatch()..start();
  while (!condition()) {
    if (deadline.elapsed > const Duration(seconds: 6)) {
      fail('Expected canonical tool settlements before closing the provider.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
