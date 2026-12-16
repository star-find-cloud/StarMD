import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const session = 'session';
  const model = SessionModelRef(providerId: 'openai', id: 'fixture');
  const tool = SessionModelTool(
    name: 'echo',
    description: 'Echo',
    parameters: {},
  );
  const payload = {
    'input': 4,
    'output': 2,
    'reasoning': 1,
    'cache': {'read': 0, 'write': 0},
  };
  const eof = SessionModelStreamException(
    kind: SessionModelErrorKind.interrupted,
    message: 'Test provider stream ended before its terminal event',
  );
  late OpenCodeSessionStore store;
  late SessionRunCoordinator coordinator;
  late OpenCodeSessionRunner runner;
  late List<SessionRunnerRequest> requests;
  late List<Completer<void>> gates;
  late int now;
  late List<Duration> waits;
  late List<Object> lifecycleFailures;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('session-runner-');
    store = await OpenCodeSessionStore.open(
      File('${directory.path}/session.sqlite3'),
    );
    store.create(sessionId: session, workspaceId: 'fixture');
    requests = [];
    gates = [];
    waits = [];
    now = 1000;
    lifecycleFailures = [];
    addTearDown(() async {
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      await coordinator.close();
      store.close();
      await directory.delete(recursive: true);
    });
  });

  void bind(
    Stream<SessionStreamEvent> Function(int) stream, {
    SessionToolExecutor? execute,
    FutureOr<void> Function()? prepareSelection,
    int? steps,
    void Function(SessionRunnerLiveDelta)? onDelta,
  }) {
    runner = OpenCodeSessionRunner(
      store,
      stream: (request) {
        requests.add(request);
        return stream(requests.length);
      },
      select: (_) async {
        await prepareSelection?.call();
        return SessionRunnerSelection(
          agent: 'build',
          model: model,
          tools: const [tool],
          system: const [],
          steps: steps,
        );
      },
      executeTool: execute ?? (_) => throw StateError('Unexpected local call'),
      clock: () => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
      retryRandom: () => .5,
      onLiveDelta: onDelta,
      retryWait: (delay) async {
        waits.add(delay);
        now += delay.inMilliseconds;
      },
    );
    coordinator = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycleFailures.add(error),
    );
  }

  Completer<void> gate() {
    final result = Completer<void>();
    gates.add(result);
    return result;
  }

  Future<SessionAdmission> admit(String text) => store.prompt(
    sessionId: session,
    resume: false,
    prepare: (_) => {'text': text},
  );

  List<SessionMessage> assistants() => store
      .messages(session)
      .where((message) => message.kind == SessionMessageKind.assistant)
      .toList();

  Iterable<Map<String, Object?>> sentParts(int n) =>
      requests[n].messages.expand((message) => message.content);

  const text = [
    SessionTextStart(id: 'text'),
    SessionTextDelta(id: 'text', text: 'ok'),
    SessionTextEnd(id: 'text'),
    SessionModelFinish(reason: 'stop', usage: payload, cost: 0.025),
  ];

  const partial = [
    SessionToolInputStart(id: 'incomplete', name: 'echo'),
    SessionToolInputDelta(
      id: 'incomplete',
      name: 'echo',
      text: '{"value":"valid but not dispatched"}',
    ),
    SessionToolInputEnd(id: 'incomplete', name: 'echo'),
  ];

  // session-runner.test.ts:1550.
  test('chronological inputs and tool definitions reach one request and preserve usage', () async {
    bind((_) => Stream.fromIterable(text));
    await admit('First');
    await admit('Second');
    await coordinator.run(session);
    expect(requests, hasLength(1));
    expect(requests.single.messages.map((message) => message.role), [
      'user',
      'user',
    ]);
    expect(sentParts(0).map((part) => part['text']), ['First', 'Second']);
    expect(requests.single.tools.single.name, 'echo');
    expect(assistants().single.payload, containsPair('cost', 0.025));
    expect(assistants().single.payload, containsPair('tokens', payload));
  });

  // live-text.ts:13–41 and publish-stream-event.ts:190–241.
  test(
    'live fragments overlay the open part without writing deltas to SQLite',
    () async {
      final observed = Completer<SessionRunnerLiveDelta>();
      final provider = StreamController<SessionStreamEvent>();
      bind((_) => provider.stream, onDelta: observed.complete);
      await admit('stream text');
      final run = coordinator.run(session);
      provider.add(const SessionTextStart(id: 'visible'));
      provider.add(const SessionTextDelta(id: 'visible', text: 'live '));
      provider.add(const SessionTextDelta(id: 'visible', text: 'overlay'));
      final delta = await observed.future;
      expect(delta.text, 'live overlay');
      expect(
        runner.liveText(session, delta.assistantMessageId),
        'live overlay',
      );
      expect(assistants().single.payload['content'], [
        {'type': 'text', 'text': ''},
      ]);
      expect(
        store.events(session).any((event) => event.kind.wire.contains('delta')),
        false,
      );
      provider.add(const SessionTextEnd(id: 'visible'));
      provider.add(const SessionModelFinish(reason: 'stop'));
      await provider.close();
      await run;
      expect(runner.liveText(session, delta.assistantMessageId), isNull);
      expect(assistants().single.payload['content'], [
        {'type': 'text', 'text': 'live overlay'},
      ]);
    },
  );

  // session-runner.test.ts:5054–5095,5098.
  test('starts all complete local calls before provider finish, then awaits all tool results', () async {
    final allStarted = Completer<void>();
    final release = gate();
    final provider = StreamController<SessionStreamEvent>();
    final executing = <String>[];
    bind(
      (n) => n == 1 ? provider.stream : Stream.fromIterable(text),
      execute: (invocation) async {
        final state =
            (assistants().single.payload['content'] as List)
                    .cast<Map>()
                    .singleWhere(
                      (part) => part['id'] == invocation.call.id,
                    )['state']
                as Map;
        expect(state['status'], 'running');
        expect(
          invocation.assistantMessageId,
          requests.first.assistantMessageId,
        );
        executing.add(invocation.call.id);
        if (executing.length == 5) allStarted.complete();
        await release.future;
        return SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': invocation.call.id},
          ],
        );
      },
    );
    await admit('Echo five calls');
    final run = coordinator.run(session);
    for (var index = 0; index < 5; index++) {
      provider.add(
        SessionToolCall(
          id: 'echo-$index',
          name: 'echo',
          input: {'index': index},
        ),
      );
    }
    await allStarted.future;
    expect(provider.isClosed, false);
    expect(executing, ['echo-0', 'echo-1', 'echo-2', 'echo-3', 'echo-4']);
    provider.add(const SessionModelFinish(reason: 'tool-calls'));
    await provider.close();
    expect(requests, hasLength(1));
    release.complete();
    await run;
    expect(requests, hasLength(2));
    expect(requests[1].messages.map((message) => message.role), [
      'user',
      'assistant',
      'tool',
      'tool',
      'tool',
      'tool',
      'tool',
    ]);
    expect(
      sentParts(1)
          .where((part) => part['type'] == 'tool-result')
          .map((part) => part['id']),
      executing,
    );
    expect(lifecycleFailures, isEmpty);
  });

  // session-runner.test.ts:7524–7548 and :6488–6537.
  test('dropped-stream retry replays one settled local result and never invokes unfinished input', () async {
    final executed = <String>[];
    bind(
      (n) async* {
        if (n == 1) {
          yield const SessionToolCall(
            id: 'settled',
            name: 'echo',
            input: {'text': 'done'},
          );
          yield* Stream.fromIterable(partial);
          throw eof;
        }
        yield* Stream.fromIterable(text);
      },
      execute: (invocation) {
        executed.add(invocation.call.id);
        return const SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': 'settled side effect'},
          ],
        );
      },
    );
    await admit('Recover');
    await coordinator.run(session);

    expect(waits, [const Duration(seconds: 2)]);
    expect(executed, ['settled']);
    expect(requests, hasLength(2));
    expect(
      requests.first.assistantMessageId,
      isNot(requests.last.assistantMessageId),
    );
    expect(requests[1].messages.map((message) => message.role), [
      'user',
      'assistant',
      'tool',
    ]);
    expect(
      sentParts(1)
          .where((part) => part['type'] == 'tool-result')
          .single['content'],
      [
        {'type': 'text', 'text': 'settled side effect'},
      ],
    );
    expect(sentParts(1).any((part) => part['id'] == 'incomplete'), false);
    final retry = store
        .events(session)
        .singleWhere((event) => event.kind == SessionEventKind.retryScheduled);
    expect(retry.data['attempt'], 2);
    expect(retry.data['at'], 3000);
    expect(assistants().first.payload['error'], eof.error);
  });

  // session-runner.test.ts:5004–5051.
  test('provider-executed results remain inline; they are never dispatched locally', () async {
    bind(
      (n) => Stream.fromIterable(
        n != 1
            ? text
            : const [
                SessionToolCall(
                  id: 'hosted',
                  name: 'search',
                  input: {'query': 'status'},
                  providerExecuted: true,
                  native: {
                    'openai': {'itemId': 'hosted'},
                    'other': {'ignored': true},
                  },
                ),
                SessionToolResult(
                  id: 'hosted',
                  name: 'search',
                  content: [
                    {'type': 'text', 'text': 'provider result'},
                  ],
                  native: {
                    'openai': {'type': 'web_search_call'},
                  },
                ),
                SessionModelFinish(reason: 'stop'),
              ],
      ),
    );
    await admit('Search');
    await coordinator.run(session);
    expect(requests, hasLength(1));
    await admit('Follow-up');
    await coordinator.run(session);
    expect(requests[1].messages.map((message) => message.role), [
      'user',
      'assistant',
      'user',
    ]);
    final hosted = requests[1].messages[1].content;
    expect(hosted.map((item) => item['type']), ['tool-call', 'tool-result']);
    expect(hosted.map((item) => item['providerExecuted']), [true, true]);
    expect(hosted.first['native'], {
      'openai': {'itemId': 'hosted', 'type': 'web_search_call'},
    });
    expect(hosted.last['id'], 'hosted');
  });

  // session-runner.test.ts:6353–6490.
  test('stop cancels provider and local I/O, waits for tool cleanup, then closes the step', () async {
    final started = Completer<void>();
    final cleaning = Completer<void>();
    final release = gate();
    final providerClosed = Completer<void>();
    final provider = StreamController<SessionStreamEvent>(
      onCancel: providerClosed.complete,
    );
    bind(
      (n) => n == 1 ? provider.stream : Stream.fromIterable(text),
      execute: (invocation) async {
        started.complete();
        try {
          await invocation.cancellation.whenCancelled;
          invocation.cancellation.check();
          throw StateError('expected cancellation');
        } finally {
          cleaning.complete();
          await release.future;
        }
      },
    );
    await admit('Start work');
    final run = expectLater(
      coordinator.run(session),
      throwsA(isA<SessionRunInterrupted>()),
    );
    provider.add(const SessionReasoningStart(id: 'closed'));
    provider.add(const SessionReasoningDelta(id: 'closed', text: 'plan'));
    provider.add(const SessionReasoningEnd(id: 'closed'));
    provider.add(const SessionToolCall(id: 'blocked', name: 'echo', input: {}));
    for (final event in partial) {
      provider.add(event);
    }
    await started.future;
    expect(coordinator.interrupt(session), true);
    await providerClosed.future;
    await cleaning.future;
    expect(store.claimedSessions(), [session]);
    expect(
      store
          .events(session)
          .any((event) => event.kind == SessionEventKind.stepFailed),
      false,
    );
    release.complete();
    await run;
    await provider.close();
    final events = store.events(session);
    final called = events.singleWhere(
      (event) => event.kind == SessionEventKind.toolCalled,
    );
    final failed = events.singleWhere(
      (event) =>
          event.kind == SessionEventKind.toolFailed &&
          event.data['id'] == 'blocked',
    );
    final terminal = events.singleWhere(
      (event) => event.kind == SessionEventKind.stepFailed,
    );
    expect(called.sequence, lessThan(failed.sequence));
    expect(failed.sequence, lessThan(terminal.sequence));
    expect(events.last.kind, SessionEventKind.executionInterrupted);
    expect(waits, isEmpty);

    await admit('Proceed');
    await coordinator.run(session);
    expect(sentParts(1).any((part) => part['type'] == 'reasoning'), true);
    expect(sentParts(1).any((part) => part['id'] == 'incomplete'), false);
    expect(
      sentParts(1).where((part) => part['type'] == 'tool-result').single['id'],
      'blocked',
    );
  });

  // session-runner.test.ts:5165–5185.
  test(
    'a steer cancelled during preparation cannot promote the queued turn',
    () async {
      final providerStarted = gate();
      final selectingSteer = gate();
      final releaseSelection = gate();
      final provider = StreamController<SessionStreamEvent>(
        onListen: providerStarted.complete,
      );
      var selections = 0;
      bind(
        (n) => n == 1 ? provider.stream : Stream.fromIterable(text),
        prepareSelection: () async {
          if (++selections == 2) {
            selectingSteer.complete();
            await releaseSelection.future;
          }
        },
      );
      await admit('A');
      final run = coordinator.run(session);
      await providerStarted.future;
      final queued = await store.prompt(
        sessionId: session,
        resume: false,
        delivery: SessionDelivery.queue,
        prepare: (_) => {'text': 'B'},
      );
      final steer = await admit('S');
      provider.add(const SessionModelFinish(reason: 'stop'));
      await provider.close();
      await selectingSteer.future;
      expect(store.inbox(session).map((entry) => entry.id), [
        queued.id,
        steer.id,
      ]);
      store.cancelInbox(session, steer.id);
      releaseSelection.complete();
      await run;

      expect(
        requests.map(
          (request) => request.messages
              .where((message) => message.role == 'user')
              .expand((message) => message.content)
              .map((part) => part['text']),
        ),
        [
          ['A'],
          ['A'],
          ['A', 'B'],
        ],
      );
      expect(
        store.messages(session).map((message) => message.id),
        isNot(contains(steer.id)),
      );
      expect(store.inbox(session), isEmpty);
    },
  );

  // step.ts:200–230,350–419 and session-runner.test.ts:6283–6315.
  test('a local interruption stops peers and publishes an aborted step without continuation', () async {
    final interrupt = gate();
    final peerStarted = gate();
    final peerClosed = gate();
    final peerReturned = gate();
    final releaseClose = gate();
    final neverResult = gate();
    bind(
      (_) => Stream.fromIterable(const [
        SessionToolCall(id: 'interrupted', name: 'echo', input: {}),
        SessionToolCall(id: 'peer', name: 'echo', input: {}),
        SessionModelFinish(reason: 'tool-calls'),
      ]),
      execute: (invocation) async {
        if (invocation.call.id == 'interrupted') {
          await interrupt.future;
          throw const SessionRunInterrupted(SessionInterruptionReason.user);
        }
        invocation.cancellation.registerHardCancel(() async {
          peerClosed.complete();
          await releaseClose.future;
        });
        peerStarted.complete();
        await neverResult.future;
        invocation.progress({'late': true});
        peerReturned.complete();
        return const SessionLocalToolResult();
      },
    );
    await admit('Ask two tools');
    final run = expectLater(
      coordinator.run(session),
      throwsA(
        isA<SessionRunFailure>().having(
          (error) => error.error['type'],
          'type',
          'aborted',
        ),
      ),
    );
    await peerStarted.future;
    interrupt.complete();
    await peerClosed.future;
    expect(store.claimedSessions(), [session]);
    releaseClose.complete();
    await run;

    final events = store.events(session);
    final failures = events.where(
      (event) => event.kind == SessionEventKind.toolFailed,
    );
    expect(failures.map((event) => event.data['id']), ['interrupted', 'peer']);
    expect(failures.map((event) => (event.data['error'] as Map)['type']), [
      'aborted',
      'aborted',
    ]);
    expect(
      events
          .singleWhere((event) => event.kind == SessionEventKind.stepFailed)
          .sequence,
      greaterThan(failures.last.sequence),
    );
    expect(
      events.where((event) => event.kind == SessionEventKind.stepEnded),
      isEmpty,
    );
    expect(requests, hasLength(1));
    expect(store.claimedSessions(), isEmpty);
    neverResult.complete();
    await peerReturned.future;
    await Future<void>.delayed(Duration.zero);
    expect(
      store.events(session).map((event) => event.sequence),
      events.map((event) => event.sequence),
    );
  });

  // session-runner.test.ts:6021–6046; a recoverable tool exception is not a peer stop.
  test('an ordinary local exception remains recoverable while another call is active', () async {
    final provider = StreamController<SessionStreamEvent>();
    final siblingStarted = gate();
    final release = gate();
    bind(
      (n) => n == 1 ? provider.stream : Stream.fromIterable(text),
      execute: (invocation) async {
        if (invocation.call.id == 'error') {
          throw StateError('ordinary exception');
        }
        siblingStarted.complete();
        await release.future;
        expect(invocation.cancellation.cancelled, isFalse);
        return const SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': 'sibling finished'},
          ],
        );
      },
    );
    await admit('Call two tools');
    final run = coordinator.run(session);
    provider.add(const SessionToolCall(id: 'error', name: 'echo', input: {}));
    provider.add(const SessionToolCall(id: 'sibling', name: 'echo', input: {}));
    provider.add(const SessionModelFinish(reason: 'tool-calls'));
    await siblingStarted.future;
    await provider.close();
    release.complete();
    await run;

    expect(requests, hasLength(2));
    expect(
      sentParts(1)
          .where((part) => part['type'] == 'tool-result')
          .map((part) => part['id']),
      ['error', 'sibling'],
    );
    expect(
      store
          .events(session)
          .where((event) => event.kind == SessionEventKind.toolFailed)
          .single
          .data['id'],
      'error',
    );
    expect(
      store
          .events(session)
          .where((event) => event.kind == SessionEventKind.stepFailed),
      isEmpty,
    );
  });

  // step.ts:119–128,474–503: virtual advance over the exact upstream grace.
  for (final closeOutcome in ['confirmed', 'failed', 'unavailable']) {
    test(
      'user stop waits the bounded cooperative window (hard close: $closeOutcome)',
      () async {
        final toolStarted = gate();
        final cleaning = gate();
        final originalResult = gate();
        final originalReturned = gate();
        final forceEntered = gate();
        final closeFinished = gate();
        final timer = Completer<_ManualStopTimer>();
        bind(
          (_) => Stream.fromIterable(const [
            SessionToolCall(id: 'blocked', name: 'echo', input: {}),
            SessionModelFinish(reason: 'tool-calls'),
          ]),
          execute: (invocation) async {
            if (closeOutcome != 'unavailable') {
              invocation.cancellation.registerHardCancel(() async {
                forceEntered.complete();
                await closeFinished.future;
                if (closeOutcome == 'failed') throw StateError('not closed');
              });
            }
            toolStarted.complete();
            await invocation.cancellation.whenCancelled;
            cleaning.complete();
            await originalResult.future;
            originalReturned.complete();
            return const SessionLocalToolResult();
          },
        );

        await runZoned(
          () async {
            await admit('Call a cancellable tool');
            final run = expectLater(
              coordinator.run(session),
              throwsA(isA<SessionRunInterrupted>()),
            );
            await toolStarted.future;
            expect(coordinator.interrupt(session), isTrue);
            await cleaning.future;
            final grace = await timer.future;
            expect(forceEntered.isCompleted, isFalse);
            expect(store.claimedSessions(), [session]);

            grace.fire();
            if (closeOutcome != 'unavailable') {
              await forceEntered.future;
              expect(originalResult.isCompleted, isFalse);
              expect(store.claimedSessions(), [session]);
              closeFinished.complete();
            }
            if (closeOutcome != 'confirmed') {
              await Future<void>.delayed(Duration.zero);
              expect(forceEntered.isCompleted, closeOutcome == 'failed');
              expect(store.claimedSessions(), [session]);
              expect(
                store
                    .events(session)
                    .any((event) => event.kind == SessionEventKind.stepFailed),
                isFalse,
              );
              originalResult.complete();
            }
            await run;
            expect(store.claimedSessions(), isEmpty);
            final events = store.events(session);
            expect(
              events.where(
                (event) => event.kind == SessionEventKind.toolFailed,
              ),
              hasLength(1),
            );
            expect(events.last.kind, SessionEventKind.executionInterrupted);
            if (!originalResult.isCompleted) originalResult.complete();
            await originalReturned.future;
            await Future<void>.delayed(Duration.zero);
            expect(
              store.events(session).map((event) => event.sequence),
              events.map((event) => event.sequence),
            );
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              if (duration == const Duration(seconds: 5)) {
                final grace = _ManualStopTimer(callback);
                timer.complete(grace);
                return grace;
              }
              return parent.createTimer(zone, duration, callback);
            },
          ),
        );
      },
    );
  }

  // session-runner.test.ts:7285–7330.
  for (final hosted in [false, true]) {
    test(
      'caps length continuations and resets on new user input (hosted: $hosted)',
      () async {
        bind(
          (n) => Stream.fromIterable(
            n == 5
                ? text
                : [
                    if (hosted) ...const [
                      SessionToolCall(
                        id: 'hosted',
                        name: 'search',
                        input: {},
                        providerExecuted: true,
                      ),
                      SessionToolResult(
                        id: 'hosted',
                        name: 'search',
                        content: [
                          {'type': 'text', 'text': 'result'},
                        ],
                      ),
                    ] else
                      ...partial,
                    const SessionModelFinish(reason: 'length'),
                  ],
          ),
        );
        await admit('Keep going');
        await expectLater(
          coordinator.run(session),
          throwsA(
            isA<SessionRunFailure>().having(
              (error) => error.error['type'],
              'type',
              'output-limit',
            ),
          ),
        );
        expect(requests, hasLength(3));
        expect(
          store
              .events(session)
              .where((event) => event.kind == SessionEventKind.synthetic),
          hasLength(hosted ? 2 : 0),
        );
        expect(waits, isEmpty);

        await admit('New response');
        await coordinator.run(session);
        expect(requests, hasLength(5));
        expect(
          store
              .events(session)
              .where((event) => event.kind == SessionEventKind.synthetic),
          hasLength(hosted ? 3 : 0),
        );
      },
    );
  }

  // model-retry.ts:64–88 and step.ts:345–348.
  test('transparent retries reuse the assistant and respect the upstream timeout budget', () async {
    bind(
      (_) => Stream.error(
        const SessionModelStreamException(
          kind: SessionModelErrorKind.transport,
          message: 'timeout',
          code: 'Timeout',
          retryable: true,
        ),
      ),
    );
    await admit('Does not receive provider output');
    await expectLater(
      coordinator.run(session),
      throwsA(isA<SessionRunFailure>()),
    );
    expect(requests, hasLength(4));
    expect(
      requests.map((request) => request.assistantMessageId).toSet(),
      hasLength(1),
    );
    expect(waits, [
      const Duration(seconds: 2),
      const Duration(seconds: 4),
      const Duration(seconds: 8),
    ]);
    expect(assistants(), hasLength(1));
  });

  // session-runner.test.ts:6540–6570.
  test(
    'configured final step disables tools without dropping model definitions',
    () async {
      final invoked = <String>[];
      bind(
        (n) => Stream.fromIterable([
          SessionToolCall(id: 'call-$n', name: 'echo', input: const {}),
          const SessionModelFinish(reason: 'tool-calls'),
        ]),
        steps: 2,
        execute: (invocation) {
          invoked.add(invocation.call.id);
          return const SessionLocalToolResult(
            content: [
              {'type': 'text', 'text': 'done'},
            ],
          );
        },
      );
      await admit('Stop at two');
      await coordinator.run(session);
      expect(requests.map((request) => request.toolsDisabled), [false, true]);
      expect(requests.last.tools.single.name, 'echo');
      expect(invoked, ['call-1']);
      expect(
        store
            .events(session)
            .where((event) => event.kind == SessionEventKind.toolFailed)
            .single
            .data['id'],
        'call-2',
      );
    },
  );
}

final class _ManualStopTimer implements Timer {
  _ManualStopTimer(this._callback);
  final void Function() _callback;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() => _active = false;

  void fire() {
    expect(_active, isTrue);
    _active = false;
    _tick++;
    _callback();
  }
}
