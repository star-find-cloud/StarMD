import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File file;
  late OpenCodeSessionStore store;
  late List<OpenCodeSessionStore> connections;
  late List<SessionRunCoordinator> coordinators;
  late List<Completer<void>> gates;
  late List<Object> lifecycleFailures;
  const session = 'session';
  const other = 'other';

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'coordinator-sqlite-',
    );
    file = File('${directory.path}/session.sqlite3');
    store = await OpenCodeSessionStore.open(file);
    connections = [store];
    coordinators = [];
    gates = [];
    lifecycleFailures = [];
    store.create(sessionId: session, workspaceId: 'workspace');
    store.create(sessionId: other, workspaceId: 'workspace');
    addTearDown(() async {
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      await Future.wait(coordinators.map((coordinator) => coordinator.close()));
      for (final connection in connections) {
        connection.close();
      }
      await directory.delete(recursive: true);
    });
  });

  SessionRunCoordinator coordinator(
    SessionDrain drain, {
    FutureOr<void> Function(SessionExecution, SessionRunTerminal)?
    beforeTerminal,
    OpenCodeSessionStore? connection,
  }) {
    final result = SessionRunCoordinator(
      connection ?? store,
      drain: drain,
      reportLifecycleFailure: (error, _) => lifecycleFailures.add(error),
      beforeTerminal: beforeTerminal,
    );
    coordinators.add(result);
    return result;
  }

  Completer<void> gate() {
    final result = Completer<void>();
    gates.add(result);
    return result;
  }

  Future<SessionAdmission> prompt(
    String text, {
    SessionDelivery delivery = SessionDelivery.steer,
  }) => store.prompt(
    sessionId: session,
    delivery: delivery,
    resume: false,
    prepare: (_) => {'text': text},
  );

  List<SessionEventKind> executionEvents(String id) => store
      .events(id)
      .map((event) => event.kind)
      .where((kind) => kind.wire.startsWith('session.execution.'))
      .toList();

  // session-prompt.test.ts:1036,1271–1298 and session/synthetic.ts:47.
  test('ordinary and duplicate submissions wake only after admission, and resume false parks', () async {
    final seen = <List<String>>[];
    final coord = coordinator((input) {
      seen.add(store.inbox(session).map((item) => item.id).toList());
      store.promote(
        session,
        includeQueued: input.promotable == SessionPromotable.input,
      );
    });
    final alias = await OpenCodeSessionStore.open(file);
    connections.add(alias);
    final first = await alias.prompt(
      sessionId: session,
      prepare: (_) => {'text': 'default through a storage-only connection'},
    );
    expect(coord.isActive(session), true);
    expect(store.inbox(session).single.id, first.id);
    expect(store.events(session).last.kind, SessionEventKind.inboxEnqueued);
    await coord.awaitIdle(session);
    expect(seen, [
      [first.id],
    ]);

    final parked = await store.prompt(
      sessionId: session,
      messageId: 'retry',
      resume: false,
      prepare: (_) => {'text': 'first payload'},
    );
    expect(coord.isActive(session), false);
    final pendingRetry = await alias.prompt(
      sessionId: session,
      messageId: parked.id,
      prepare: (_) => throw StateError('A retry must not prepare'),
    );
    expect(pendingRetry.payload, {'text': 'first payload'});
    await coord.awaitIdle(session);
    expect(seen, [
      [first.id],
      [parked.id],
    ]);

    final promotedRetry = await alias.prompt(
      sessionId: session,
      messageId: parked.id,
      prepare: (_) => throw StateError('A delivered retry must not prepare'),
    );
    expect(promotedRetry.payload, {'text': 'first payload'});
    await coord.awaitIdle(session);
    expect(seen, [
      [first.id],
      [parked.id],
      [],
    ]);
    expect(
      store
          .events(session)
          .where((event) => event.kind == SessionEventKind.inboxEnqueued),
      hasLength(2),
    );
  });

  // session-prompt.test.ts:394,1322–1383 and session.ts:337–345.
  test(
    'synthetic input stays parked behind a staged revert and clear wakes it',
    () async {
      final scopes = <SessionPromotable>[];
      final coord = coordinator((input) {
        scopes.add(input.promotable);
        store.promote(
          session,
          includeQueued: input.promotable == SessionPromotable.input,
        );
      });
      final anchor = await prompt('anchor');
      store.promote(session, includeQueued: false);
      await store.stageRevert(session, anchor.id);
      final staged = store.synthetic(sessionId: session, text: 'completion');
      expect(coord.isActive(session), false);
      expect(store.inbox(session).single.id, staged.id);
      await expectLater(
        store.clearRevert('missing'),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.invalidInput,
          ),
        ),
      );
      final enteredClear = Completer<void>();
      final releaseClear = gate();
      final staleClear = store.clearRevert(
        session,
        beforeClear: () async {
          enteredClear.complete();
          await releaseClear.future;
        },
      );
      await enteredClear.future;
      // Same target, different Staged event: the stale clear must not wake.
      await store.stageRevert(session, anchor.id);
      releaseClear.complete();
      await staleClear;
      expect(coord.active, isEmpty);
      expect(store.stagedBoundary(session), anchor.id);

      await store.clearRevert(session);
      await coord.awaitIdle(session);
      expect(scopes, [SessionPromotable.input]);
      expect(
        store
            .messages(session)
            .where((message) => message.kind == SessionMessageKind.synthetic)
            .single
            .id,
        staged.id,
      );
      final parked = store.synthetic(
        sessionId: session,
        text: 'later',
        resume: false,
      );
      expect(coord.isActive(session), false);
      final retry = store.synthetic(
        sessionId: session,
        text: 'not the original',
        messageId: parked.id,
      );
      expect(retry.payload, {'text': 'later'});
      await coord.awaitIdle(session);
      expect(scopes, [SessionPromotable.input, SessionPromotable.input]);

      store.synthetic(
        sessionId: session,
        text: 'wake even on empty clear',
        resume: false,
      );
      expect(coord.isActive(session), false);
      await store.clearRevert(session);
      await coord.awaitIdle(session);
      expect(store.inbox(session), isEmpty);
      expect(scopes, hasLength(3));
    },
  );

  test(
    'only steering a pending row wakes execution; re-queueing does not',
    () async {
      final scopes = <SessionPromotable>[];
      final coord = coordinator((input) {
        scopes.add(input.promotable);
        store.promote(
          session,
          includeQueued: input.promotable == SessionPromotable.input,
        );
      });
      final entry = await prompt('keep', delivery: SessionDelivery.queue);
      store.changeDelivery(session, entry.id, SessionDelivery.steer);
      expect(coord.active, {session});
      await coord.awaitIdle(session);
      expect(scopes, [SessionPromotable.input]);
      final next = await prompt('still pending');
      store.changeDelivery(session, next.id, SessionDelivery.queue);
      expect(coord.active, isEmpty);
      expect(store.inbox(session).single.id, next.id);
    },
  );

  // session-execution.test.ts:2427–2507.
  for (final steer in [false, true]) {
    test(
      'interrupt with resume preserves queued input (steer pending: $steer)',
      () async {
        final entered = Completer<void>();
        final cleaning = Completer<void>();
        final release = gate();
        final scopes = <SessionPromotable>[];
        final coord = coordinator((input) async {
          scopes.add(input.promotable);
          if (scopes.length == 1) {
            entered.complete();
            await input.cancellation.whenInterrupted;
            cleaning.complete();
            await release.future;
          }
          input.cancellation.check();
          store.promote(
            session,
            includeQueued: input.promotable == SessionPromotable.input,
          );
        });
        final done = expectLater(
          coord.run(session),
          throwsA(isA<SessionRunInterrupted>()),
        );
        await entered.future;
        final queued = await prompt('next', delivery: SessionDelivery.queue);
        final current = steer ? await prompt('current') : null;
        coord.wake(session); // The pre-stop input wake does not survive.
        expect(coord.interrupt(session, resume: true), true);
        await cleaning.future;
        expect(scopes, [SessionPromotable.input]);
        release.complete();
        await done;
        await coord.awaitIdle(session);
        expect(scopes, [
          SessionPromotable.input,
          if (steer) SessionPromotable.steer,
        ]);
        expect(store.inbox(session).single.id, queued.id);
        expect(
          store
              .messages(session)
              .where((message) => message.kind == SessionMessageKind.user)
              .map((message) => message.id),
          [if (current != null) current.id],
        );
      },
    );
  }

  test('idle interrupt with resume wakes pending steers but reports no owner was stopped', () async {
    final scopes = <SessionPromotable>[];
    final coord = coordinator((input) {
      scopes.add(input.promotable);
      store.promote(
        session,
        includeQueued: input.promotable == SessionPromotable.input,
      );
    });
    final queued = await prompt('later', delivery: SessionDelivery.queue);
    final steer = await prompt('now');
    expect(coord.interrupt(session, resume: true), false);
    await coord.awaitIdle(session);
    expect(scopes, [SessionPromotable.steer]);
    expect(store.inbox(session).single.id, queued.id);
    expect(store.messages(session).first.id, steer.id);
  });

  for (final (shutdown, explicit) in [
    (true, false),
    (true, true),
    (false, true),
  ]) {
    test(
      "another connection's wake survives owner cleanup (shutdown: $shutdown, explicit: $explicit)",
      () async {
        final entered = Completer<void>();
        final cleaning = Completer<void>();
        final release = gate();
        var originalCalls = 0;
        final original = coordinator((input) async {
          originalCalls++;
          entered.complete();
          expect(
            await input.cancellation.whenInterrupted,
            shutdown
                ? SessionInterruptionReason.shutdown
                : SessionInterruptionReason.user,
          );
          cleaning.complete();
          await release.future;
        });
        final alias = await OpenCodeSessionStore.open(file);
        connections.add(alias);
        final next = <SessionDrainContext>[];
        final second = coordinator((input) {
          next.add(input);
          alias.promote(
            session,
            includeQueued: input.promotable == SessionPromotable.input,
          );
        }, connection: alias);
        final done = expectLater(
          original.run(session),
          throwsA(isA<SessionRunInterrupted>()),
        );
        await entered.future;
        original.wake(session); // Retire the old owner's volatile intent.
        Future<void>? closing;
        if (shutdown) {
          closing = original.close();
        } else {
          expect(original.interrupt(session), true);
        }
        await cleaning.future;
        final queued = await alias.prompt(
          sessionId: session,
          delivery: SessionDelivery.queue,
          resume: false,
          prepare: (_) => {'text': 'park when explicitly steering'},
        );
        final fresh = await alias.prompt(
          sessionId: session,
          resume: !explicit,
          prepare: (_) => {'text': 'other connection'},
        );
        if (explicit) second.wake(session, promotable: SessionPromotable.steer);
        expect(second.active, {session});
        expect(next, isEmpty);
        expect(store.claimedSessions(), [session]);
        release.complete();
        await done;
        if (closing != null) await closing;
        await second.awaitIdle(session);
        expect(originalCalls, 1);
        expect(
          next.single.promotable,
          explicit ? SessionPromotable.steer : SessionPromotable.input,
        );
        expect(
          store.messages(session).any((message) => message.id == fresh.id),
          true,
        );
        expect(
          store.inbox(session).map((item) => item.id),
          [queued.id],
          reason:
              'A steer takes precedence over a queued prompt at this boundary',
        );
        expect(executionEvents(session), [
          SessionEventKind.executionStarted,
          SessionEventKind.executionInterrupted,
          SessionEventKind.executionStarted,
          SessionEventKind.executionSucceeded,
        ]);
        expect(store.claimedSessions(), isEmpty);
        expect(lifecycleFailures, isEmpty);
      },
    );
  }

  // run-coordinator.test.ts:10,30,54,64,576.
  test('one same-session owner across connections; a different session can settle first', () async {
    final firstGate = gate();
    final started = Completer<void>();
    var runs = 0;
    final first = coordinator((input) async {
      runs++;
      expect(input.force, false);
      expect(input.promotable, SessionPromotable.steer);
      expect(store.executionSummary(session).claimedMs, isNotNull);
      started.complete();
      await firstGate.future;
    });
    final alias = await OpenCodeSessionStore.open(file);
    connections.add(alias);
    final second = coordinator((input) {
      expect(input.execution.sessionId, other);
      expect(input.force, true);
    }, connection: alias);

    first.wake(session, promotable: SessionPromotable.steer);
    final joined = second.run(session);
    expect(first.active, {session});
    expect(first.draining, {session});
    expect(store.executionActive(session), true);
    expect(store.startExecution(session), isNull);
    expect(executionEvents(session), isEmpty);
    await started.future;
    await second.run(other);
    expect(first.active, {session});
    expect(executionEvents(other), [
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
    ]);
    firstGate.complete();
    await joined;
    expect(runs, 1);
    expect(first.active, isEmpty);
    expect(executionEvents(session), [
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
    ]);
    expect(store.claimedSessions(), isEmpty);
    expect(lifecycleFailures, isEmpty);
  });

  // run-coordinator.test.ts:161,191,409,435,597.
  test('drains coalesced wakes in the same busy period and keeps only their required scope', () async {
    final entered = [Completer<void>(), Completer<void>()];
    final release = [gate(), gate()];
    final seen = <SessionDrainContext>[];
    final coord = coordinator((input) async {
      final i = seen.length;
      seen.add(input);
      if (i < 2) {
        entered[i].complete();
        await release[i].future;
      }
    });
    final run = coord.run(session, continued: true);
    await entered[0].future;
    coord.wake(session, promotable: SessionPromotable.steer);
    coord.wake(session);
    coord.wake(session, promotable: SessionPromotable.steer);
    release[0].complete();
    await entered[1].future;
    coord.wake(session, promotable: SessionPromotable.steer);
    release[1].complete();
    await run;

    expect(
      seen.map((input) => (input.force, input.promotable, input.continued)),
      [
        (true, SessionPromotable.input, true),
        (false, SessionPromotable.input, false),
        (false, SessionPromotable.steer, false),
      ],
    );
    expect(
      seen.map((input) => input.execution.startedSequence).toSet(),
      hasLength(1),
    );
    expect(executionEvents(session), [
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
    ]);
  });

  // run-coordinator.test.ts:311,370,460,495,634,655.
  test('stop acknowledges before cleanup; a resubmission starts after release with its own scope', () async {
    final started = Completer<void>();
    final cleanup = Completer<void>();
    final releaseCleanup = gate();
    final attempts = <SessionDrainContext>[];
    final coord = coordinator((input) async {
      attempts.add(input);
      store.promote(
        session,
        includeQueued: input.promotable == SessionPromotable.input,
      );
      if (attempts.length == 1) {
        started.complete();
        try {
          await input.cancellation.whenInterrupted;
          input.cancellation.check();
        } finally {
          cleanup.complete();
          await releaseCleanup.future;
        }
      }
    });
    final original = await prompt('original');
    final initial = coord.run(session);
    final initialResult = expectLater(
      initial,
      throwsA(
        isA<SessionRunInterrupted>().having(
          (error) => error.reason,
          'reason',
          SessionInterruptionReason.user,
        ),
      ),
    );
    await started.future;
    final parked = await prompt('old queue', delivery: SessionDelivery.queue);
    coord.wake(
      session,
    ); // Cleared by stop, not promoted on the new steer-only wake.
    expect(coord.interrupt(session), true);
    await cleanup.future;
    expect(coord.interrupt(session), false);
    expect(coord.interruption(session), SessionInterruptionReason.user);
    expect(coord.active, {session});
    expect(coord.draining, isEmpty);
    expect(store.claimedSessions(), [session]);
    expect(executionEvents(session), [SessionEventKind.executionStarted]);

    final submitted = await prompt('fresh');
    coord.wake(session, promotable: SessionPromotable.steer);
    final fresh = coord.run(session);
    releaseCleanup.complete();
    await initialResult;
    await fresh;
    await coord.awaitIdle(session);

    expect(attempts.map((attempt) => attempt.promotable), [
      SessionPromotable.input,
      SessionPromotable.steer,
    ]);
    expect(attempts.last.force, false);
    expect(
      attempts.last.execution.startedSequence,
      greaterThan(attempts.first.execution.startedSequence),
    );
    expect(
      store
          .messages(session)
          .where((message) => message.kind == SessionMessageKind.user)
          .map((message) => message.id),
      [original.id, submitted.id],
    );
    expect(store.inbox(session).single.id, parked.id);
    expect(executionEvents(session), [
      SessionEventKind.executionStarted,
      SessionEventKind.executionInterrupted,
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
    ]);
    expect(store.claimedSessions(), isEmpty);
    expect(lifecycleFailures, isEmpty);
  });

  // run-coordinator.test.ts:238,263,283,692.
  for (final freshWake in [false, true]) {
    test(
      'settlement-window stop retires the prior wake (fresh wake: $freshWake)',
      () async {
        final settling = Completer<void>();
        final release = gate();
        final scopes = <SessionPromotable>[];
        final coord = coordinator(
          (input) => scopes.add(input.promotable),
          beforeTerminal: (_, terminal) async {
            expect(terminal.outcome, SessionExecutionOutcome.succeeded);
            if (!settling.isCompleted) {
              settling.complete();
              await release.future;
            }
          },
        );
        final run = coord.run(session);
        await settling.future;
        expect(coord.draining, isEmpty);
        expect(store.executionActive(session), true);
        expect(store.claimedSessions(), [session]);
        coord.wake(session);
        expect(coord.interrupt(session), false);
        expect(coord.interruption(session), isNull);
        if (freshWake) coord.wake(session, promotable: SessionPromotable.steer);
        final idle = coord.awaitIdle(session);
        release.complete();
        await run;
        await idle;
        expect(scopes, [
          SessionPromotable.input,
          if (freshWake) SessionPromotable.steer,
        ]);
        expect(executionEvents(session), [
          SessionEventKind.executionStarted,
          SessionEventKind.executionSucceeded,
          if (freshWake) ...[
            SessionEventKind.executionStarted,
            SessionEventKind.executionSucceeded,
          ],
        ]);
      },
    );
  }

  // run-coordinator.test.ts:283.
  test(
    'a direct run during settlement starts fresh without inventing a wake',
    () async {
      final settling = Completer<void>();
      final release = gate();
      final runs = <SessionDrainContext>[];
      final coord = coordinator(
        runs.add,
        beforeTerminal: (_, _) async {
          if (!settling.isCompleted) {
            settling.complete();
            await release.future;
          }
        },
      );
      final original = coord.run(session);
      await settling.future;
      final continuation = coord.run(session, continued: true);
      expect(runs, hasLength(1));
      release.complete();
      await original;
      await continuation;
      expect(runs.map((input) => (input.force, input.continued)), [
        (true, false),
        (true, true),
      ]);
      expect(
        runs.map((input) => input.execution.startedSequence).toSet(),
        hasLength(2),
      );
      expect(executionEvents(session), [
        SessionEventKind.executionStarted,
        SessionEventKind.executionSucceeded,
        SessionEventKind.executionStarted,
        SessionEventKind.executionSucceeded,
      ]);
    },
  );

  // run-coordinator.test.ts:529 and execution.ts:225–236.
  test('a failed drain reports one canonical terminal and starts its pending successor', () async {
    final started = Completer<void>();
    final release = gate();
    const error = {'type': 'unknown', 'message': 'fixture failure'};
    var count = 0;
    final coord = coordinator((input) async {
      if (++count == 1) {
        started.complete();
        await release.future;
        throw SessionRunFailure(error);
      }
      expect(input.force, false);
      expect(input.promotable, SessionPromotable.steer);
    });
    final result = expectLater(
      coord.run(session),
      throwsA(isA<SessionRunFailure>()),
    );
    await started.future;
    coord.wake(session, promotable: SessionPromotable.steer);
    release.complete();
    await result;
    await coord.awaitIdle(session);
    expect(executionEvents(session), [
      SessionEventKind.executionStarted,
      SessionEventKind.executionFailed,
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
    ]);
    expect(store.messages(session).first.payload, {
      'outcome': 'failed',
      'error': error,
    });
    expect(lifecycleFailures, isEmpty);
  });

  // run-coordinator.test.ts:142 and session-execution.test.ts:167.
  test(
    'closing waits for shutdown cleanup without giving an old wake a new owner',
    () async {
      final started = Completer<void>();
      final cleaning = Completer<void>();
      final release = gate();
      final coord = coordinator((input) async {
        started.complete();
        expect(
          await input.cancellation.whenInterrupted,
          SessionInterruptionReason.shutdown,
        );
        cleaning.complete();
        await release.future;
      });
      final done = expectLater(
        coord.run(session),
        throwsA(isA<SessionRunInterrupted>()),
      );
      await started.future;
      coord.wake(session);
      final closing = coord.close();
      await cleaning.future;
      expect(coord.active, {session});
      expect(coord.draining, isEmpty);
      expect(store.claimedSessions(), [session]);
      release.complete();
      await done;
      await closing;
      final reopened = await OpenCodeSessionStore.open(file);
      connections.add(reopened);
      expect(coord.active, isEmpty);
      expect(reopened.executionActive(session), false);
      expect(reopened.claimedSessions(), [session]);
      expect(reopened.messages(session), isEmpty);
      expect(executionEvents(session), [
        SessionEventKind.executionStarted,
        SessionEventKind.executionInterrupted,
      ]);
      expect(store.events(session).last.data, {'reason': 'shutdown'});
    },
  );

  // run-coordinator.test.ts:126: a settlement defect releases live ownership.
  test('failed SQLite terminal reports failure without claiming success or losing recovery intent', () async {
    final database = sqlite3.open(file.path);
    addTearDown(database.close);
    database.execute("""
      CREATE TRIGGER reject_execution_terminal BEFORE INSERT ON session_event
      WHEN NEW.type = 'session.execution.succeeded'
      BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
    """);
    final coord = coordinator((_) {});
    await expectLater(coord.run(session), throwsA(isA<AppError>()));
    expect(coord.active, isEmpty);
    expect(store.executionActive(session), false);
    expect(store.claimedSessions(), [session]);
    expect(executionEvents(session), [SessionEventKind.executionStarted]);
    expect(store.messages(session), isEmpty);
    expect(lifecycleFailures, hasLength(1));
  });
}
