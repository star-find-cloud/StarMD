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

  // core/test/session-step-duplicate-tool-id.test.ts: provider items stay
  // distinct even when the second one reuses the first item's call ID.
  for (final firstCompleted in [false, true]) {
    test('Responses rejects different items with a shared call ID '
        '(first complete: $firstCompleted)', () async {
      final fixture = await _responsesFixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (fixture.server.bodies.length > 1) {
          startOpenCodeResponse(response, 'resp_unexpected_retry');
          finishOpenCodeResponse(response, 'unexpected follow-up');
          return;
        }
        startOpenCodeResponse(response, 'resp_duplicate_items');
        for (final (index, file) in [(0, 'a.md'), (1, 'b.md')]) {
          writeOpenCodeResponseCall(
            response,
            index: index,
            name: 'fixture_document',
            arguments: '{"name":"$file"}',
            completed: index != 0 || firstCompleted,
            callId: 'duplicated_call',
          );
        }
        finishOpenCodeResponse(response, 'must not succeed');
      };
      await fixture.send();
      final reopened = await fixture.reopen();
      expect(fixture.calls, [if (firstCompleted) 'a.md']);
      expect(fixture.server.bodies, hasLength(1));
      expect(
        reopened.executionSummary(_responsesFixtureSession).outcome,
        SessionExecutionOutcome.failed,
      );
      expect(
        reopened
            .events(_responsesFixtureSession)
            .where((event) => event.kind == SessionEventKind.toolCalled),
        hasLength(firstCompleted ? 1 : 0),
      );
      final failed = reopened
          .events(_responsesFixtureSession)
          .singleWhere((event) => event.kind == SessionEventKind.stepFailed);
      expect(
        (failed.data['error'] as Map)['message'],
        contains('Duplicate tool'),
      );
    });
  }

  // open-responses.ts onResponseFinish and lifecycle.finish: the terminal
  // wrapper closes live text, but is not an explicit completed text item.
  for (final (incomplete, withDoneItem) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test('Responses durable text follows the actual item boundary '
        '(incomplete: $incomplete, item done: $withDoneItem)', () async {
      final fixture = await _responsesFixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (fixture.server.bodies.length == 1) {
          startOpenCodeResponse(response, 'resp_text');
          finishOpenCodeResponse(
            response,
            'TERMINAL',
            streamedText: 'STREAMED',
            withDoneItem: withDoneItem,
            incomplete: incomplete,
          );
        } else {
          startOpenCodeResponse(response, 'resp_continued');
          finishOpenCodeResponse(response, 'continued');
        }
      };
      await fixture.send();
      expect(fixture.liveText, contains('STREAMED'));
      final reopened = await fixture.reopen();
      final firstAssistant = reopened
          .messages(_responsesFixtureSession)
          .firstWhere(
            (message) => message.kind == SessionMessageKind.assistant,
          );
      final text = (firstAssistant.payload['content'] as List)
          .whereType<Map>()
          .where((part) => part['type'] == 'text')
          .single['text'];
      expect(text, withDoneItem ? 'TERMINAL' : 'STREAMED');
      expect(firstAssistant.payload['finish'], incomplete ? 'length' : 'stop');
      expect(fixture.server.bodies, hasLength(incomplete ? 2 : 1));
    });
  }

  for (final (partType, withDraft, expected) in [
    ('output_text', true, <String>['']),
    ('refusal', true, <String>['']),
    ('missing', true, <String>['Draft']),
    ('output_text', false, <String>[]),
  ]) {
    test('Responses separates explicit empty $partType from no text '
        '(active draft: $withDraft)', () async {
      final fixture = await _responsesFixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        startOpenCodeResponse(response, 'resp_empty');
        const baseItem = {
          'type': 'message',
          'role': 'assistant',
          'id': 'msg_empty',
        };
        writeOpenCodeResponseFrame(response, {
          'type': 'response.output_item.added',
          'output_index': 0,
          'item': {...baseItem, 'status': 'in_progress', 'content': []},
        });
        if (withDraft) {
          writeOpenCodeResponseFrame(response, {
            'type': 'response.output_text.delta',
            'output_index': 0,
            'item_id': 'msg_empty',
            'content_index': 0,
            'delta': 'Draft',
          });
        }
        final item = {
          ...baseItem,
          'status': 'completed',
          'content': [
            if (partType == 'output_text')
              {'type': partType, 'text': ''}
            else if (partType == 'refusal')
              {'type': partType, 'refusal': ''},
          ],
        };
        writeOpenCodeResponseFrame(response, {
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': item,
        });
        writeOpenCodeResponseFrame(response, {
          'type': 'response.completed',
          'response': {
            'id': 'resp_empty',
            'status': 'completed',
            'output': [item],
          },
        });
      };
      await fixture.send();
      final reopened = await fixture.reopen();
      final assistant = reopened
          .messages(_responsesFixtureSession)
          .firstWhere(
            (message) => message.kind == SessionMessageKind.assistant,
          );
      expect(
        (assistant.payload['content'] as List)
            .whereType<Map>()
            .where((part) => part['type'] == 'text')
            .map((part) => part['text']),
        expected,
      );
      expect(fixture.liveText, withDraft ? contains('Draft') : isEmpty);
    });
  }

  for (final (variant, repeat) in [
    ('same item done twice', true),
    ('second done omits ID but has the same slot', true),
    ('second done changes item ID at the same slot', true),
    ('terminal listing, not a second done', false),
  ]) {
    test('Responses $variant', () async {
      final fixture = await _responsesFixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (fixture.server.bodies.length > 1) {
          startOpenCodeResponse(response, 'resp_after_call');
          finishOpenCodeResponse(response, 'finished the conversation');
          return;
        }
        startOpenCodeResponse(response, 'resp_tool_boundary');
        const item = {
          'type': 'function_call',
          'id': 'fc_once',
          'call_id': 'call_once',
          'name': 'fixture_document',
          'arguments': '{"name":"a.md"}',
          'status': 'completed',
        };
        writeOpenCodeResponseFrame(response, {
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': item,
        });
        if (repeat) {
          final next = {...item};
          if (variant.startsWith('second done omits')) next.remove('id');
          if (variant.startsWith('second done changes')) {
            next['id'] = 'fc_other';
          }
          writeOpenCodeResponseFrame(response, {
            'type': 'response.output_item.done',
            'output_index': 0,
            'item': next,
          });
        }
        writeOpenCodeResponseFrame(response, {
          'type': 'response.completed',
          'response': {
            'id': 'resp_tool_boundary',
            'status': 'completed',
            'output': [item],
          },
        });
      };
      await fixture.send();
      final reopened = await fixture.reopen();
      final events = reopened.events(_responsesFixtureSession);
      expect(fixture.calls, ['a.md']);
      expect(fixture.server.bodies, hasLength(repeat ? 1 : 2));
      expect(
        events.where((e) => e.kind == SessionEventKind.toolCalled),
        hasLength(1),
      );
      final failures = events.where(
        (e) => e.kind == SessionEventKind.stepFailed,
      );
      if (repeat) {
        expect(
          (failures.single.data['error'] as Map)['message'],
          contains('Duplicate tool'),
        );
      } else {
        expect(failures, isEmpty);
      }
      expect(
        reopened.executionSummary(_responsesFixtureSession).outcome,
        repeat
            ? SessionExecutionOutcome.failed
            : SessionExecutionOutcome.succeeded,
      );
    });
  }

  // open-responses.ts normalize/step: only item.added registers an output
  // slot. An independent done-only item resolves its own item identity.
  for (final (variant, firstSlot, secondSlot, secondWireId) in [
    ('same output slot', 0, 0, 'fc_b'),
    ('same output slot without a second item ID', 0, 0, null),
    ('distinct output slots', 0, 1, 'fc_b'),
    ('no output slot', null, null, 'fc_b'),
  ]) {
    test('Responses preserves done-only identities with $variant', () async {
      final fixture = await _responsesFixture();
      fixture.server.handler = (request) async {
        final response = request.response;
        startModelSse(response);
        if (fixture.server.bodies.length > 1) {
          startOpenCodeResponse(response, 'resp_after_distinct_tools');
          finishOpenCodeResponse(response, 'both documents acknowledged');
          return;
        }
        startOpenCodeResponse(response, 'resp_distinct_tools');
        const base = {
          'type': 'function_call',
          'name': 'fixture_document',
          'status': 'completed',
        };
        final first = {
          ...base,
          'id': 'fc_a',
          'call_id': 'call_a',
          'arguments': '{"name":"a.md"}',
        };
        final second = {
          ...base,
          'id': ?secondWireId,
          'call_id': 'call_b',
          'arguments': '{"name":"b.md"}',
        };
        for (final (slot, item) in [(firstSlot, first), (secondSlot, second)]) {
          writeOpenCodeResponseFrame(response, {
            'type': 'response.output_item.done',
            'output_index': ?slot,
            'item': item,
          });
        }
        writeOpenCodeResponseFrame(response, {
          'type': 'response.completed',
          'response': {
            'id': 'resp_distinct_tools',
            'status': 'completed',
            'output': [first, second],
          },
        });
      };
      await fixture.send();
      final reopened = await fixture.reopen();
      expect(fixture.calls, unorderedEquals(['a.md', 'b.md']));
      expect(fixture.server.paths, ['/v1/responses', '/v1/responses']);
      expect(
        reopened.executionSummary(_responsesFixtureSession).outcome,
        SessionExecutionOutcome.succeeded,
      );

      final events = reopened.events(_responsesFixtureSession);
      final durableIds = {
        for (final event in events.where(
          (event) => event.kind == SessionEventKind.toolCalled,
        ))
          event.data['id']: (event.data['native'] as Map)['itemId'],
      };
      expect(
        events
            .where((event) => event.kind == SessionEventKind.toolSuccess)
            .map((event) => event.data['id']),
        unorderedEquals(['call_a', 'call_b']),
      );
      final replay = (fixture.server.bodies.last['input'] as List)
          .whereType<Map>();
      final replayedCalls = replay.where(
        (item) => item['type'] == 'function_call',
      );
      expect(replayedCalls, hasLength(2));
      final replayedIds = {
        for (final item in replayedCalls) item['call_id']: item['id'],
      };
      expect(
        replay
            .where((item) => item['type'] == 'function_call_output')
            .map((item) => item['call_id']),
        unorderedEquals(['call_a', 'call_b']),
      );
      final secondId = secondWireId ?? matches(RegExp(r'^fc_[0-9a-f]{32}$'));
      expect(replayedIds, durableIds);
      expect(durableIds, {'call_a': 'fc_a', 'call_b': secondId});
    });
  }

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
              'text': 'accepted ${invocation.call.recordInput['name']}',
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

const _responsesFixtureSession = 'responses-fixture';

Future<
  ({
    ModelServer server,
    List<String> calls,
    List<String> liveText,
    Future<void> Function() send,
    Future<OpenCodeSessionStore> Function() reopen,
  })
>
_responsesFixture() async {
  final oldHttp = HttpOverrides.current;
  HttpOverrides.global = _LoopbackHttp();
  addTearDown(() => HttpOverrides.global = oldHttp);
  final server = await ModelServer.create();
  addTearDown(server.close);
  final folder = await Directory.systemTemp.createTemp('response-regression-');
  addTearDown(() => folder.delete(recursive: true));
  final database = File('${folder.path}/chat.db');
  final store = await OpenCodeSessionStore.open(database);
  addTearDown(store.close);
  store.create(sessionId: _responsesFixtureSession, workspaceId: 'fixture');
  final model = ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.custom,
    name: 'loopback Responses',
    model: 'synthetic',
    endpoint: server.endpoint,
    protocol: ModelProtocol.responses,
  );
  final transport = OpenCodeModelTransport(
    clientFactory: server.client,
    authorize: (_) => (config: model, key: 'test-key'),
  );
  final calls = <String>[];
  final liveText = <String>[];
  final runner = OpenCodeSessionRunner(
    store,
    stream: transport.stream,
    select: (_) => const SessionRunnerSelection(
      agent: 'build',
      model: SessionModelRef(providerId: 'openai', id: 'synthetic'),
      tools: [
        SessionModelTool(
          name: 'fixture_document',
          description: 'A synthetic document acknowledgement',
          parameters: {'type': 'object'},
        ),
      ],
    ),
    executeTool: (invocation) {
      calls.add(invocation.call.recordInput['name'] as String);
      return const SessionLocalToolResult(
        content: [
          {'type': 'text', 'text': 'accepted'},
        ],
      );
    },
    onLiveDelta: (delta) {
      if (delta.kind == 'text') liveText.add(delta.text);
    },
  );
  final coordinator = SessionRunCoordinator(
    store,
    drain: runner.drain,
    reportLifecycleFailure: (error, _) => fail('$error'),
  );
  addTearDown(coordinator.close);
  return (
    server: server,
    calls: calls,
    liveText: liveText,
    send: () async {
      await store.prompt(
        sessionId: _responsesFixtureSession,
        prepare: (_) => {'text': 'exercise the provider boundary'},
      );
      await coordinator
          .awaitIdle(_responsesFixtureSession)
          .timeout(const Duration(seconds: 10));
    },
    reopen: () async {
      final reopened = await OpenCodeSessionStore.open(database);
      addTearDown(reopened.close);
      return reopened;
    },
  );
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
