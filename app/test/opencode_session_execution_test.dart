import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File file;
  late OpenCodeSessionStore store;
  late int now;
  const session = 'session';
  const other = 'other';
  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true);

  setUp(() async {
    now = 0;
    final directory = await Directory.systemTemp.createTemp(
      'execution-sqlite-',
    );
    file = File('${directory.path}/session.sqlite3');
    store = await OpenCodeSessionStore.open(file, clock: clock);
    store.create(sessionId: session, workspaceId: 'workspace');
    store.create(sessionId: other, workspaceId: 'workspace');
    addTearDown(() async {
      store.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> reopen() async {
    final reopened = await OpenCodeSessionStore.open(file, clock: clock);
    store.close();
    store = reopened;
  }

  Future<SessionAdmission> prompt(String text, {bool queue = false}) =>
      store.prompt(
        sessionId: session,
        delivery: queue ? SessionDelivery.queue : SessionDelivery.steer,
        prepare: (_) => {'text': text},
      );

  // session-execution.test.ts:167 and session-projector.test.ts:847,867.
  test(
    'shutdown keeps the claim without an idle marker; restart is not ownership',
    () async {
      final sent = await prompt('open work');
      now = 10;
      final original = store.startExecution(session)!;
      expect(store.executionActive(session), true);
      expect(store.executionSummary(session), (
        busyMs: 10,
        idleMs: null,
        claimedMs: 10,
        outcome: null,
      ));
      expect(original.startedSequence, store.events(session).last.sequence);
      store.promote(session, includeQueued: false);
      expect(store.messages(session).single.id, sent.id);
      final parked = await prompt('next turn', queue: true);
      now = 20;
      expect(
        store.settleInterrupted(
          original,
          reason: SessionInterruptionReason.shutdown,
        ),
        true,
      );
      expect(store.executionActive(session), false);
      expect(store.claimedSessions(), [session]);
      expect(store.events(session).last.data, {'reason': 'shutdown'});
      expect(store.messages(session).map((message) => message.kind), [
        SessionMessageKind.user,
      ]);

      await reopen();
      expect(store.executionActive(session), false);
      expect(store.executionSummary(session), (
        busyMs: 10,
        idleMs: null,
        claimedMs: 10,
        outcome: null,
      ));
      now = 30;
      final resumed = store.startExecution(session)!;
      expect(resumed.startedSequence, greaterThan(original.startedSequence));
      expect(store.executionSummary(session).busyMs, 30);
      expect(store.executionSummary(session).claimedMs, 10);
      // The continuation boundary never consumes a queued next-turn prompt.
      expect(store.promote(session, includeQueued: false), 0);
      expect(store.inbox(session).single.id, parked.id);
      now = 40;
      expect(store.succeedExecution(resumed), true);
      expect(store.claimedSessions(), isEmpty);
      expect(store.executionSummary(session), (
        busyMs: 30,
        idleMs: 40,
        claimedMs: null,
        outcome: SessionExecutionOutcome.succeeded,
      ));
      expect(store.events(session).map((event) => event.kind), [
        SessionEventKind.created,
        SessionEventKind.inboxEnqueued,
        SessionEventKind.executionStarted,
        SessionEventKind.inboxDelivered,
        SessionEventKind.inboxEnqueued,
        SessionEventKind.executionInterrupted,
        SessionEventKind.executionStarted,
        SessionEventKind.executionSucceeded,
      ]);
      expect(store.messages(session).last.kind, SessionMessageKind.idle);
    },
  );

  // session-run-coordinator.test.ts:10,576,634.
  test(
    'only the live lease can settle; different sessions remain independent',
    () async {
      final second = await OpenCodeSessionStore.open(file, clock: clock);
      addTearDown(second.close);
      now = 10;
      final first = store.startExecution(session)!;
      final independent = second.startExecution(other)!;
      expect(second.executionActive(session), true);
      expect(second.startExecution(session), isNull);
      expect(second.succeedExecution(first), false);
      expect(store.succeedExecution(independent), false);
      expect(second.succeedExecution(independent), true);

      now = 20;
      const error = {'type': 'unknown', 'message': 'runner error'};
      expect(store.failExecution(first, error: error), true);
      final terminal = store.events(session).last;
      final idle = store.messages(session).single;
      expect(terminal.kind, SessionEventKind.executionFailed);
      expect(terminal.data, {'error': error});
      expect(idle.kind, SessionMessageKind.idle);
      expect(idle.id, terminal.id.replaceFirst('evt_', 'msg_'));
      expect(idle.sequence, terminal.sequence);
      expect(idle.createdMs, terminal.createdMs);
      expect(idle.payload, {'outcome': 'failed', 'error': error});
      expect(store.executionSummary(session).claimedMs, isNull);
      expect(second.executionActive(session), false);
      expect(store.failExecution(first, error: error), false);

      final next = second.startExecution(session)!;
      expect(next.startedSequence, greaterThan(first.startedSequence));
      expect(store.succeedExecution(first), false);
      expect(second.executionActive(session), true);
      expect(second.executionSummary(session).claimedMs, 20);
    },
  );

  // session-execution.test.ts:214 and run-coordinator tests for late settlement.
  test('a user stop releases durably; an unclean exit does not', () async {
    now = 10;
    final stopped = store.startExecution(session)!;
    final lost = store.startExecution(other)!;
    now = 20;
    expect(
      store.settleInterrupted(stopped, reason: SessionInterruptionReason.user),
      true,
    );
    expect(store.messages(session).single.payload, {'outcome': 'interrupted'});
    expect(store.messages(other), isEmpty);
    await reopen();
    expect(store.claimedSessions(), [other]);
    expect(store.executionActive(session), false);
    expect(store.executionActive(other), false);
    expect(store.events(other).last.kind, SessionEventKind.executionStarted);
    expect(store.succeedExecution(lost), false);
    now = 30;
    final recovered = store.startExecution(other)!;
    expect(store.succeedExecution(lost), false);
    expect(store.succeedExecution(recovered), true);
    expect(store.claimedSessions(), isEmpty);
  });

  // bus.ts:330–446 and execution.ts:84–90,225–236.
  test(
    'start and terminal failures leave no partial projection or released claim',
    () {
      final injector = sqlite3.open(file.path);
      addTearDown(injector.close);
      final storage = isA<AppError>().having(
        (error) => error.code,
        'code',
        AppErrorCode.storageFailed,
      );

      injector.execute("""
        CREATE TRIGGER refuse_start BEFORE INSERT ON session_event
        WHEN NEW.type = 'session.execution.started'
        BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
        """);
      expect(() => store.startExecution(session), throwsA(storage));
      expect(store.executionActive(session), false);
      expect(store.executionSummary(session).busyMs, isNull);
      expect(store.claimedSessions(), isEmpty);
      expect(store.events(session), hasLength(1));

      injector.execute('DROP TRIGGER refuse_start');
      final run = store.startExecution(session)!;
      injector.execute("""
        CREATE TRIGGER refuse_terminal BEFORE INSERT ON session_event
        WHEN NEW.type = 'session.execution.succeeded'
        BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
        """);
      expect(() => store.succeedExecution(run), throwsA(storage));
      expect(store.executionActive(session), true);
      expect(store.claimedSessions(), [session]);
      expect(store.messages(session), isEmpty);
      expect(store.events(session), hasLength(2));
      injector.execute('DROP TRIGGER refuse_terminal');
      expect(store.succeedExecution(run), true);
      expect(store.events(session).last.sequence, run.startedSequence + 1);
      expect(store.claimedSessions(), isEmpty);
    },
  );

  test('a newer durable generation prevents stale settlement of its claim', () {
    now = 10;
    final stale = store.startExecution(session)!;
    final otherWriter = sqlite3.open(file.path);
    addTearDown(otherWriter.close);
    // Simulate an owner outside this isolate taking over after restart. The
    // previous local lease still exists, so only the durable check can reject it.
    final generation = stale.startedSequence + 1;
    otherWriter.execute('BEGIN IMMEDIATE');
    otherWriter.execute('UPDATE session SET time_busy = ? WHERE id = ?', [
      20,
      session,
    ]);
    otherWriter.execute(
      'INSERT INTO session_event (session_id, sequence, event_id, type, created_ms, data) '
      "VALUES (?, ?, ?, ?, ?, '{}')",
      [
        session,
        generation,
        'evt_successor',
        SessionEventKind.executionStarted.wire,
        20,
      ],
    );
    otherWriter.execute('COMMIT');

    expect(store.executionActive(session), true);
    expect(store.succeedExecution(stale), false);
    expect(store.executionActive(session), false);
    expect(store.claimedSessions(), [session]);
    expect(store.executionSummary(session).busyMs, 20);
    expect(store.executionSummary(session).claimedMs, 10);
    expect(store.messages(session), isEmpty);
    expect(store.events(session).last.sequence, generation);
  });

  // projector.ts:845–882,1168–1205; session-projector.test.ts:305,335.
  test('rewind restores the previous terminal summary without clearing a live claim', () async {
    await prompt('first');
    now = 10;
    final first = store.startExecution(session)!;
    store.promote(session, includeQueued: false);
    expect(store.succeedExecution(first), true);

    final second = await prompt('undo this');
    now = 20;
    final bad = store.startExecution(session)!;
    store.promote(session, includeQueued: false);
    expect(
      store.settleInterrupted(bad, reason: SessionInterruptionReason.user),
      true,
    );
    expect(
      store.executionSummary(session).outcome,
      SessionExecutionOutcome.interrupted,
    );
    await store.stageRevert(session, second.id);
    now = 30;
    final running = store.startExecution(session)!;
    final fresh = await prompt('commits the staged boundary');
    final events = store.events(session);
    expect(events.skip(events.length - 3).map((event) => event.kind), [
      SessionEventKind.executionStarted,
      SessionEventKind.revertCommitted,
      SessionEventKind.inboxEnqueued,
    ]);
    expect(store.messages(session).map((message) => message.kind), [
      SessionMessageKind.user,
      SessionMessageKind.idle,
    ]);
    expect(store.executionSummary(session), (
      busyMs: 30,
      idleMs: 10,
      claimedMs: 30,
      outcome: SessionExecutionOutcome.succeeded,
    ));
    expect(store.executionActive(session), true);
    expect(store.inbox(session).single.id, fresh.id);
    expect(store.succeedExecution(running), true);
  });

  // projector.ts:876–879.
  test(
    'successive terminals advance the idle clock even in the same millisecond',
    () {
      now = 10;
      expect(store.succeedExecution(store.startExecution(session)!), true);
      expect(store.succeedExecution(store.startExecution(session)!), true);
      expect(store.messages(session).map((message) => message.createdMs), [
        10,
        10,
      ]);
      expect(store.executionSummary(session).idleMs, 11);
    },
  );
}
