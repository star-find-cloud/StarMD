import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/session/session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late File database;
  late OpenCodeSessionStore store;
  late List<Object> lifecycleErrors;
  SessionRunCoordinator? current;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('starmd-restart-test-');
    database = File(p.join(temp.path, 'sessions.sqlite3'));
    store = await OpenCodeSessionStore.open(database);
    lifecycleErrors = [];
  });
  tearDown(() async {
    await current?.close();
    current = null;
    store.close();
    expect(lifecycleErrors, isEmpty);
    await temp.delete(recursive: true);
  });

  void create(String id) => store.create(sessionId: id, workspaceId: 'test');
  SessionRunCoordinator run(SessionDrain drain) =>
      current = SessionRunCoordinator(
        store,
        drain: drain,
        reportLifecycleFailure: (error, _) => lifecycleErrors.add(error),
      );

  Future<void> reopen() async {
    await current?.close();
    current = null;
    store.close();
    store = await OpenCodeSessionStore.open(database);
  }

  Iterable<SessionEvent> restartNotices(String sessionId) => store
      .events(sessionId)
      .where(
        (event) =>
            event.kind == SessionEventKind.synthetic &&
            (event.data['metadata'] as Map?)?['notice'] == 'restart',
      );

  Future<SessionAdmission> prompt(
    String sessionId,
    String text, {
    bool resume = false,
    SessionDelivery delivery = SessionDelivery.steer,
    String? id,
  }) => store.prompt(
    sessionId: sessionId,
    messageId: id,
    resume: resume,
    delivery: delivery,
    prepare: (_) => {'text': text},
  );

  test(
    'reopens an orphaned claim once and accounts before any drain',
    () async {
      create('orphan');
      final a = await prompt('orphan', 'interrupted input');
      expect(store.startExecution('orphan'), isNotNull);
      expect(store.promote('orphan', includeQueued: true), 1);
      final b = await prompt(
        'orphan',
        'next turn',
        delivery: SessionDelivery.queue,
        resume: true,
      );
      final originalClaim = store.executionSummary('orphan').claimedMs;
      await reopen();
      expect(store.executionActive('orphan'), isFalse);

      final entered = Completer<void>();
      final release = Completer<void>();
      final contexts = <SessionDrainContext>[];
      final coordinator = run((context) async {
        contexts.add(context);
        expect(store.restartAttempts('orphan'), 1);
        expect(store.executionSummary('orphan').claimedMs, originalClaim);
        expect(store.inbox('orphan').single.id, b.id);
        expect(
          store
              .messages('orphan')
              .where((m) => m.kind == SessionMessageKind.user)
              .single
              .id,
          a.id,
        );
        final restart = restartNotices('orphan').single;
        expect(restart.sequence, lessThan(context.execution.startedSequence));
        expect(restart.data['description'], 'Continuing after restart');
        entered.complete();
        await release.future;
      });
      final restart = OpenCodeSessionRestart(store, coordinator);
      restart.resumeSuspendedSessions();
      restart.resumeSuspendedSessions();
      await entered.future;
      restart.resumeSuspendedSessions();
      expect(contexts.single.continued, isTrue);
      expect(contexts.single.promotable, SessionPromotable.input);
      release.complete();
      await coordinator.awaitIdle('orphan');
      expect(store.claimedSessions(), isEmpty);
      expect(store.restartAttempts('orphan'), 0);
      expect(restartNotices('orphan'), hasLength(1));

      // A drain that does not consume B models a parked next turn. Its earlier
      // doorbell was retired, not silently replayed by a second boot.
      await reopen();
      var wakes = 0;
      OpenCodeSessionRestart(
        store,
        run((_) => wakes++),
      ).resumeSuspendedSessions();
      await current!.awaitIdle('orphan');
      expect(wakes, 0);
      expect(store.inbox('orphan').single.id, b.id);
    },
  );

  test('graceful shutdown leaves the attempt; a second loss exhausts the budget', () async {
    create('flaky');
    expect(store.startExecution('flaky'), isNotNull);
    await reopen();

    final entered = Completer<void>();
    final coordinator = run((context) async {
      entered.complete();
      await context.cancellation.whenInterrupted;
      context.cancellation.check();
    });
    OpenCodeSessionRestart(
      store,
      coordinator,
      maxAttempts: 1,
    ).resumeSuspendedSessions();
    await entered.future;
    expect(store.restartAttempts('flaky'), 1);
    await reopen();
    expect(store.restartAttempts('flaky'), 1);
    expect(store.claimedSessions(), ['flaky']);
    expect(store.events('flaky').last.data, {'reason': 'shutdown'});

    var runs = 0;
    final restart = OpenCodeSessionRestart(
      store,
      run((_) => runs++),
      maxAttempts: 1,
    );
    restart.resumeSuspendedSessions();
    await current!.awaitIdle('flaky');
    expect(runs, 0);
    expect(store.claimedSessions(), isEmpty);
    expect(store.restartAttempts('flaky'), 0);
    expect(
      store.executionSummary('flaky').outcome,
      SessionExecutionOutcome.failed,
    );
    expect(store.events('flaky').last.data['error'], {
      'type': 'aborted',
      'message': 'Execution was interrupted repeatedly and will not be resumed automatically.',
    });
    expect(restartNotices('flaky'), hasLength(1));

    // A later new turn has its own budget, not the previous failures' balance.
    expect(store.startExecution('flaky'), isNotNull);
    await reopen();
    OpenCodeSessionRestart(
      store,
      run((_) => runs++),
      maxAttempts: 1,
    ).resumeSuspendedSessions();
    await current!.awaitIdle('flaky');
    expect(runs, 1);
    expect(restartNotices('flaky'), hasLength(2));
  });

  test('startup wakes marked inputs without resurrecting idle parked or stopped turns', () async {
    for (final id in [
      'admitted',
      'duplicate',
      'parked',
      'stopped',
      'finished',
    ]) {
      create(id);
    }
    await prompt(
      'admitted',
      'accepted immediately before process loss',
      resume: true,
    );
    await prompt('duplicate', 'parked initially', id: 'same');
    await prompt(
      'duplicate',
      'retry rings existing doorbell',
      id: 'same',
      resume: true,
    );
    await prompt('parked', 'admit only');
    final complete = store.startExecution('finished')!;
    expect(store.succeedExecution(complete), isTrue);

    final entered = Completer<void>();
    final owner = run((context) async {
      if (context.execution.sessionId != 'stopped') return;
      entered.complete();
      await context.cancellation.whenInterrupted;
      context.cancellation.check();
    });
    // 'stopped' has already entered an execution before its queued addition.
    owner.wake('stopped');
    await entered.future;
    final parked = await prompt(
      'stopped',
      'keep queued but stop',
      delivery: SessionDelivery.queue,
      resume: true,
    );
    expect(owner.interrupt('stopped'), isTrue);
    await owner.awaitIdle('stopped');
    await reopen();

    final resumed = <String>[];
    final coordinator = run((context) {
      expect(context.continued, isFalse);
      resumed.add(context.execution.sessionId);
      store.promote(context.execution.sessionId, includeQueued: true);
    });
    OpenCodeSessionRestart(store, coordinator).resumeSuspendedSessions();
    await Future.wait([
      for (final id in [
        'admitted',
        'duplicate',
        'parked',
        'stopped',
        'finished',
      ])
        coordinator.awaitIdle(id),
    ]);
    expect(resumed, unorderedEquals(['admitted', 'duplicate']));
    expect(store.inbox('stopped').single.id, parked.id);
    expect(store.inbox('parked'), hasLength(1));
    expect(restartNotices('admitted'), isEmpty);
    expect(restartNotices('stopped'), isEmpty);
    expect(
      store.executionSummary('stopped').outcome,
      SessionExecutionOutcome.interrupted,
    );
  });

  test('job-owned child is counted but not woken ahead of its parent accounting', () async {
    create('parent');
    create('child');
    expect(store.startExecution('parent'), isNotNull);
    // The child job existed before it could run or publish an execution claim.
    await prompt('child', 'job task');
    await reopen();
    final runs = <String>[];
    final coordinator = run((input) {
      expect(input.continued, isTrue);
      runs.add(input.execution.sessionId);
    });
    final restart = OpenCodeSessionRestart(store, coordinator);
    restart.resumeSuspendedSessions(
      isJobOwned: (id) => id == 'child',
      prepareJobs: (startup) {
        expect(store.restartAttempts('parent'), 1);
        expect(
          startup.prepareChild('child'),
          SessionRestartDisposition.prepared,
        );
        expect(
          startup.prepareChild('child'),
          SessionRestartDisposition.prepared,
        );
        expect(store.restartAttempts('child'), 1);
        expect(coordinator.active, isEmpty);
      },
    );
    expect(coordinator.active, {'parent'});
    expect(restart.resumePreparedChild('child'), isTrue);
    expect(restart.resumePreparedChild('child'), isFalse);
    await Future.wait([
      coordinator.awaitIdle('parent'),
      coordinator.awaitIdle('child'),
    ]);
    expect(runs, unorderedEquals(['parent', 'child']));
    expect(restartNotices('child'), hasLength(1));
  });

  test(
    'the previous terminal does not retire a later accepted doorbell',
    () async {
      create('next');
      final first = store.startExecution('next')!;
      final next = await prompt(
        'next',
        'accepted after start',
        delivery: SessionDelivery.queue,
        resume: true,
      );
      // The foreground terminal committed, but the process lost its in-memory
      // wake before it could acquire a claim for the next input.
      expect(store.succeedExecution(first), isTrue);
      await reopen();
      final coordinator = run((input) {
        expect(input.continued, isFalse);
        expect(store.inbox('next').single.id, next.id);
        expect(store.promote('next', includeQueued: true), 1);
      });
      OpenCodeSessionRestart(store, coordinator).resumeSuspendedSessions();
      await coordinator.awaitIdle('next');
      expect(store.inbox('next'), isEmpty);
      expect(
        store.messages('next').where((m) => m.id == next.id),
        hasLength(1),
      );
      expect(restartNotices('next'), isEmpty);
    },
  );

  test(
    'a second SQLite connection cannot count or recover a live claim',
    () async {
      create('live');
      final entered = Completer<void>();
      final done = Completer<void>();
      final coordinator = run((context) async {
        expect(context.execution.sessionId, 'live');
        entered.complete();
        await done.future;
      });
      final running = coordinator.run('live');
      await entered.future;
      final alias = await OpenCodeSessionStore.open(database);
      final other = SessionRunCoordinator(
        alias,
        drain: (_) => fail('A live owner is not an orphan'),
        reportLifecycleFailure: (error, _) => lifecycleErrors.add(error),
      );
      try {
        OpenCodeSessionRestart(alias, other).resumeSuspendedSessions();
        expect(alias.restartAttempts('live'), 0);
        expect(restartNotices('live'), isEmpty);
        expect(alias.executionActive('live'), isTrue);
      } finally {
        await other.close();
        alias.close();
        done.complete();
      }
      await running;
    },
  );
}
