import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late File file;
  late OpenCodeSessionStore store;
  const session = 'session';
  const other = 'other';
  final invalid = isA<AppError>().having(
    (error) => error.code,
    'code',
    AppErrorCode.invalidInput,
  );

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('session-sqlite-');
    file = File('${directory.path}/session.sqlite3');
    store = await OpenCodeSessionStore.open(file);
    store.create(sessionId: session, workspaceId: 'workspace');
    store.create(sessionId: other, workspaceId: 'workspace');
    addTearDown(() async {
      store.close();
      await directory.delete(recursive: true);
    });
  });

  Future<SessionAdmission> prompt(
    String text, {
    String? id,
    SessionDelivery mode = SessionDelivery.steer,
    String owner = session,
  }) => store.prompt(
    sessionId: owner,
    messageId: id,
    delivery: mode,
    prepare: (_) => {'text': text},
  );

  Future<void> reopen() async {
    final reopened = await OpenCodeSessionStore.open(file);
    store.close();
    store = reopened;
  }

  void expectAdmission(SessionAdmission actual, SessionAdmission expected) {
    expect(
      (
        actual.sessionId,
        actual.id,
        actual.createdMs,
        actual.kind,
        actual.delivery,
      ),
      (
        expected.sessionId,
        expected.id,
        expected.createdMs,
        expected.kind,
        expected.delivery,
      ),
    );
    expect(actual.payload, expected.payload);
  }

  // core/src/session.ts:310–357: first projection owns the ID.
  test('create retries reuse the first identity after reopening', () async {
    final pending = await prompt('keep the original inbox');
    final first = store.create(sessionId: session, workspaceId: 'workspace');
    await reopen();
    expect(
      store.create(sessionId: session, workspaceId: 'different-workspace'),
      first,
    );
    expect(first, (id: session, workspaceId: 'workspace'));
    expect(store.events(session).map((event) => event.kind), [
      SessionEventKind.created,
      SessionEventKind.inboxEnqueued,
    ]);
    expectAdmission(store.inbox(session).single, pending);
  });

  // session-prompt.test.ts:338,984,999,1056,1080.
  test(
    'reopens pending and promoted input, reconciling retries by ID',
    () async {
      final queued = await prompt(
        'first',
        id: 'same',
        mode: SessionDelivery.queue,
      );
      await reopen();
      expect(store.messages(session), isEmpty);
      expectAdmission(store.inbox(session).single, queued);
      final pending = await store.prompt(
        sessionId: session,
        messageId: 'same',
        prepare: (_) => throw StateError('An exact retry never prepares'),
      );
      expectAdmission(pending, queued);

      expect(store.promote(session, includeQueued: false), 0);
      expect(store.promote(session, includeQueued: true), 1);
      final delivered = store.events(session).last;
      expect(delivered.kind, SessionEventKind.inboxDelivered);

      await reopen();
      expect(store.inbox(session), isEmpty);
      final message = store.messages(session).single;
      expect(message.id, queued.id);
      expect(message.sequence, delivered.sequence);
      expect(message.createdMs, delivered.createdMs);
      final retry = await prompt('not the first payload', id: 'same');
      expect(retry.payload, {'text': 'first'});
      expect(retry.delivery, SessionDelivery.steer);
      expect(store.inbox(session), isEmpty);
      expect(store.events(session).map((event) => event.sequence), [0, 1, 2]);

      final first = await prompt('identical text');
      final second = await prompt('identical text');
      expect(first.id, isNot(second.id));
      expect(store.inbox(session).map((item) => item.id), [
        first.id,
        second.id,
      ]);
      expect(store.events(other).single.sequence, 0);
    },
  );

  // session-prompt.test.ts:1105,1208,1387,1413,1499,1534.
  test(
    'keeps the first completed admission and rejects a reused foreign ID',
    () async {
      final prepared = Completer<Map<String, Object?>>();
      final waiting = store.prompt(
        sessionId: session,
        messageId: 'same',
        prepare: (_) => prepared.future,
      );
      final winner = await prompt(
        'winner',
        id: 'same',
        mode: SessionDelivery.queue,
      );
      prepared.complete({'text': 'late'});
      expectAdmission(await waiting, winner);
      expect(store.events(session).map((event) => event.kind), [
        SessionEventKind.created,
        SessionEventKind.inboxEnqueued,
      ]);
      await expectLater(
        prompt('wrong owner', id: 'same', owner: other),
        throwsA(invalid),
      );
      expect(
        () => store.synthetic(
          sessionId: session,
          messageId: 'same',
          text: 'different type',
        ),
        throwsA(invalid),
      );

      final synthetic = store.synthetic(sessionId: session, text: 'notice');
      final user = await prompt('next steer');
      expect(store.promote(session, includeQueued: false), 2);
      expect(store.messages(session).map((item) => item.id), [
        synthetic.id,
        user.id,
      ]);
      expectAdmission(store.inbox(session).single, winner);
      store.changeDelivery(session, winner.id, SessionDelivery.steer);
      expect(store.inbox(session).single.delivery, SessionDelivery.steer);
      expect(
        () => store.changeDelivery(session, winner.id, SessionDelivery.steer),
        throwsA(invalid),
      );
      store.cancelInbox(session, winner.id);
      expect(store.inbox(session), isEmpty);
      await prompt('readmitted', id: winner.id);
      expect(store.inbox(session).single.payload['text'], 'readmitted');
    },
  );

  // session-projector.test.ts:465. A failure after consuming an inbox row but
  // before recording the event must leave both persisted views unchanged.
  test(
    'rolls back projected delivery when appending its durable event fails',
    () async {
      final pending = await prompt('still pending');
      final injector = sqlite3.open(file.path);
      addTearDown(injector.close);
      injector.execute("""
        CREATE TRIGGER refuse_delivery BEFORE INSERT ON session_event
        WHEN NEW.type = 'session.inbox.delivered'
        BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
        """);
      expect(
        () => store.promote(session, includeQueued: true),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.storageFailed,
          ),
        ),
      );
      await reopen();
      expectAdmission(store.inbox(session).single, pending);
      expect(store.messages(session), isEmpty);
      expect(store.events(session).map((event) => event.sequence), [0, 1]);

      injector.execute('DROP TRIGGER refuse_delivery');
      expect(store.promote(session, includeQueued: true), 1);
      expect(store.messages(session).single.sequence, 2);
    },
  );

  // session-prompt.test.ts:361,394. The cutoff is based on delivery sequence,
  // not admission sequence, and leaves durable events intact.
  test(
    'reopens staged rewind, commits it only after the new prompt prepares',
    () async {
      final keep = await prompt('keep');
      store.promote(session, includeQueued: false);
      final boundary = await prompt('revert this');
      final olderQueue = await prompt(
        'earlier pending',
        mode: SessionDelivery.queue,
      );
      store.promote(session, includeQueued: false);
      final laterQueue = await prompt(
        'later pending',
        mode: SessionDelivery.queue,
      );
      final foreign = await prompt('foreign', owner: other);
      store.promote(other, includeQueued: false);

      var called = false;
      await expectLater(
        store.stageRevert(
          session,
          foreign.id,
          beforeStage: () => called = true,
        ),
        throwsA(invalid),
      );
      expect(called, false);
      await store.stageRevert(
        session,
        boundary.id,
        beforeStage: () {
          expect(store.stagedBoundary(session), isNull);
        },
      );
      await reopen();
      expect(store.stagedBoundary(session), boundary.id);
      expect(store.messages(session).map((message) => message.id), [keep.id]);
      expect(
        store
            .messages(session, includeStaged: true)
            .map((message) => message.id),
        [keep.id, boundary.id],
      );
      final notice = store.synthetic(sessionId: session, text: 'stale notice');

      // A retry of the staged-away message does not commit the revert.
      await prompt('retry', id: boundary.id);
      await expectLater(
        store.prompt(
          sessionId: session,
          prepare: (_) => throw StateError('preparation failed'),
        ),
        throwsStateError,
      );
      expect(store.stagedBoundary(session), boundary.id);
      final after = await prompt('after rewind');
      await reopen();

      final events = store.events(session);
      expect(
        events.map((event) => event.sequence),
        List.generate(events.length, (i) => i),
      );
      expect(events[events.length - 2].kind, SessionEventKind.revertCommitted);
      expect(events.last.kind, SessionEventKind.inboxEnqueued);
      expect(
        events.where((event) => event.data['inboxID'] == notice.id),
        isNotEmpty,
      );
      expect(store.stagedBoundary(session), isNull);
      expect(
        store
            .messages(session, includeStaged: true)
            .map((message) => message.id),
        [keep.id],
      );
      expect(store.inbox(session).map((item) => item.id), [
        olderQueue.id,
        after.id,
      ]);
      expect(
        store.inbox(session).map((item) => item.id),
        isNot(contains(laterQueue.id)),
      );
      expect(store.messages(other).single.id, foreign.id);
      store.promote(session, includeQueued: false);
      expect(store.messages(session).map((message) => message.id), [
        keep.id,
        after.id,
      ]);
    },
  );

  test('does not replace or write a database from a newer schema', () async {
    final pending = await prompt('preserve me');
    final newer = sqlite3.open(file.path);
    addTearDown(newer.close);
    newer.userVersion = 4;
    await expectLater(
      OpenCodeSessionStore.open(file),
      throwsA(
        isA<AppError>().having(
          (error) => error.code,
          'code',
          AppErrorCode.storageFailed,
        ),
      ),
    );
    expect(newer.userVersion, 4);
    expect(
      newer.select('SELECT id FROM session_inbox').single['id'],
      pending.id,
    );
  });

  for (final version in [1, 2]) {
    test('upgrades schema $version without changing stored inputs', () async {
      final v1 = await File('test/support/opencode_session_v1.sql')
          .readAsString();
      final v2 = await File('test/support/opencode_session_v2_additions.sql')
          .readAsString();
      final legacy = File('${file.parent.path}/legacy.sqlite3');
      final previous = sqlite3.open(legacy.path);
      try {
        previous.execute('PRAGMA foreign_keys = ON');
        previous.execute(v1);
        if (version == 2) previous.execute(v2);
        previous.execute(
          'INSERT INTO session (id, workspace_id) VALUES (?, ?)',
          [session, 'workspace'],
        );
        final events = [
          ('session.created', {'workspaceId': 'workspace'}),
          (
            'session.inbox.enqueued',
            {
              'inboxID': 'legacy-delivered',
              'item': {
                'type': 'user',
                'delivery': 'steer',
                'payload': {'text': 'keep delivered input'},
              },
            },
          ),
          ('session.inbox.delivered', {'inboxID': 'legacy-delivered'}),
          (
            'session.inbox.enqueued',
            {
              'inboxID': 'legacy-pending',
              'item': {
                'type': 'user',
                'delivery': 'queue',
                'payload': {'text': 'keep pending input'},
              },
            },
          ),
        ];
        for (final (sequence, (kind, data)) in events.indexed) {
          previous.execute(
            'INSERT INTO session_event (session_id, sequence, event_id, type, created_ms, data) '
            'VALUES (?, ?, ?, ?, ?, ?)',
            [
              session,
              sequence,
              'evt-legacy-$sequence',
              kind,
              0,
              jsonEncode(data),
            ],
          );
        }
        previous.execute(
          'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            'legacy-delivered',
            session,
            'user',
            2,
            0,
            '{"text":"keep delivered input"}',
          ],
        );
        previous.execute(
          'INSERT INTO session_inbox (id, session_id, type, delivery, enqueue_sequence, created_ms, payload) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [
            'legacy-pending',
            session,
            'user',
            'queue',
            3,
            0,
            '{"text":"keep pending input"}',
          ],
        );
        if (version == 2) {
          previous.execute('INSERT INTO session_permission VALUES (?, ?, ?)', [
            'workspace',
            'read',
            'saved.md',
          ]);
        }
        previous.userVersion = version;
      } finally {
        previous.close();
      }
      final upgraded = await OpenCodeSessionStore.open(legacy);
      addTearDown(upgraded.close);
      expect(upgraded.messages(session).single.id, 'legacy-delivered');
      expect(upgraded.inbox(session).single.id, 'legacy-pending');
      expect(upgraded.subagentParent(session), isNull);
      expect(upgraded.restartAttempts(session), 0);
      expect(upgraded.promote(session, includeQueued: true), 1);
      expect(upgraded.events(session).last.sequence, 4);
      expect(upgraded.messages(session).last.id, 'legacy-pending');
      expect(upgraded.savedToolPermissions('workspace'), [
        if (version == 2) ('read', 'saved.md'),
      ]);
    });
  }

  test(
    'saved permissions are workspace-specific, atomic and revocable',
    () async {
      store.setSavedToolPermissions('workspace', 'read', [
        'a.md',
        'b.md',
      ], allow: true);
      store.setSavedToolPermissions('another workspace', 'read', [
        'a.md',
      ], allow: true);
      await reopen();
      expect(
        store.savedToolPermissions('workspace'),
        unorderedEquals([('read', 'a.md'), ('read', 'b.md')]),
      );
      store.setSavedToolPermissions('workspace', 'read', [
        'a.md',
      ], allow: false);
      final fault = sqlite3.open(file.path);
      try {
        fault.execute(
          '''CREATE TRIGGER reject_second_permission BEFORE INSERT ON session_permission
        WHEN NEW.resource = 'blocked.md' BEGIN SELECT RAISE(ABORT, 'fixture failure'); END''',
        );
        expect(
          () => store.setSavedToolPermissions('workspace', 'read', [
            'not-written.md',
            'blocked.md',
          ], allow: true),
          throwsA(
            isA<AppError>().having(
              (error) => error.code,
              'code',
              AppErrorCode.storageFailed,
            ),
          ),
        );
      } finally {
        fault.close();
      }
      await reopen();
      expect(store.savedToolPermissions('workspace'), [('read', 'b.md')]);
      expect(store.savedToolPermissions('another workspace'), [
        ('read', 'a.md'),
      ]);
    },
  );

  // runner/llm.ts:428–457 appends the length continuation directly.
  test('a direct synthetic notice does not touch the pending inbox', () async {
    final stagedInput = await prompt('still pending');
    final event = store.recordSynthetic(session, 'Continue the response');
    await reopen();
    final notice = store.messages(session).single;
    expect(notice.id, event.id.replaceFirst('evt_', 'msg_'));
    expect(notice.sequence, event.sequence);
    expect(notice.kind, SessionMessageKind.synthetic);
    expect(notice.payload['text'], 'Continue the response');
    expectAdmission(store.inbox(session).single, stagedInput);
    expect(store.events(session).map((e) => e.kind), [
      SessionEventKind.created,
      SessionEventKind.inboxEnqueued,
      SessionEventKind.synthetic,
    ]);
  });

  for (final restageSameTarget in [false, true]) {
    test('preparation does not commit a later revert '
        '(already staged: $restageSameTarget)', () async {
      final keep = await prompt('keep');
      final boundary = await prompt('behind the boundary');
      store.promote(session, includeQueued: false);
      if (restageSameTarget) await store.stageRevert(session, boundary.id);
      final prepared = Completer<Map<String, Object?>>();
      final waiting = store.prompt(
        sessionId: session,
        prepare: (_) => prepared.future,
      );

      final another = await OpenCodeSessionStore.open(file);
      addTearDown(another.close);
      await another.stageRevert(session, boundary.id);
      prepared.complete({'text': 'new user input'});
      final admitted = await waiting;

      expect(another.stagedBoundary(session), boundary.id);
      expect(another.messages(session).single.id, keep.id);
      expect(
        another.messages(session, includeStaged: true).last.id,
        boundary.id,
      );
      expect(another.inbox(session).single.id, admitted.id);
      expect(
        another.events(session).map((event) => event.kind),
        isNot(contains(SessionEventKind.revertCommitted)),
      );
    });
  }

  // session/session.ts:174–194 commits the captured revert before admission.
  test(
    'rewind survives a subsequent SQLite admission failure and reopen',
    () async {
      final keep = await prompt('visible prefix');
      final boundary = await prompt('removed on commit');
      store.promote(session, includeQueued: false);
      await store.stageRevert(session, boundary.id);
      store.synthetic(
        sessionId: session,
        text: 'discarded when rewind commits',
      );
      final injector = sqlite3.open(file.path);
      addTearDown(injector.close);
      injector.execute('''
      CREATE TRIGGER refuse_admission BEFORE INSERT ON session_inbox
      BEGIN SELECT RAISE(ABORT, 'injected admission failure'); END
      ''');
      await expectLater(
        prompt('cannot be admitted'),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.storageFailed,
          ),
        ),
      );
      await reopen();
      expect(store.stagedBoundary(session), isNull);
      expect(store.messages(session, includeStaged: true).single.id, keep.id);
      final committed = store.events(session).last;
      expect(committed.kind, SessionEventKind.revertCommitted);
      expect(committed.data['to'], boundary.id);
      expect(store.inbox(session), isEmpty);
    },
  );

  test(
    'rewind survives an ID acquired by another session during preparation',
    () async {
      final keep = await prompt('visible prefix');
      final boundary = await prompt('removed on commit');
      store.promote(session, includeQueued: false);
      await store.stageRevert(session, boundary.id);
      store.synthetic(
        sessionId: session,
        text: 'discarded when rewind commits',
      );

      final prepared = Completer<Map<String, Object?>>();
      const id = 'cross-session-race';
      final waiting = store.prompt(
        sessionId: session,
        messageId: id,
        prepare: (_) => prepared.future,
      );
      final rejected = expectLater(waiting, throwsA(invalid));
      final otherConnection = await OpenCodeSessionStore.open(file);
      addTearDown(otherConnection.close);
      final winner = await otherConnection.prompt(
        sessionId: other,
        messageId: id,
        prepare: (_) => {'text': 'winning input'},
      );
      prepared.complete({'text': 'losing input'});
      await rejected;
      await reopen();

      expect(store.stagedBoundary(session), isNull);
      expect(store.messages(session, includeStaged: true).single.id, keep.id);
      final committed = store.events(session).last;
      expect(committed.kind, SessionEventKind.revertCommitted);
      expect(committed.data['to'], boundary.id);
      expect(store.inbox(session), isEmpty);
      expectAdmission(store.inbox(other).single, winner);
      expect(store.events(other).last.kind, SessionEventKind.inboxEnqueued);
    },
  );

  test(
    'an old asynchronous clear cannot clear a newly staged revert',
    () async {
      final boundary = await prompt('stage the same target twice');
      store.promote(session, includeQueued: false);
      await store.stageRevert(session, boundary.id);
      final release = Completer<void>();
      final clearing = store.clearRevert(
        session,
        beforeClear: () => release.future,
      );
      final another = await OpenCodeSessionStore.open(file);
      addTearDown(another.close);
      await another.stageRevert(session, boundary.id);
      release.complete();
      await clearing;

      expect(another.stagedBoundary(session), boundary.id);
      expect(another.messages(session), isEmpty);
      expect(
        another.messages(session, includeStaged: true).single.id,
        boundary.id,
      );
      expect(
        another.events(session).map((event) => event.kind),
        isNot(contains(SessionEventKind.revertCleared)),
      );
    },
  );

  // revert.ts:61-75. Applies only to event state here, not worktree restoration.
  test('clears a staged boundary without deleting any messages', () async {
    final input = await prompt('becomes visible again');
    store.promote(session, includeQueued: false);
    await store.stageRevert(session, input.id);
    await expectLater(
      store.clearRevert(
        session,
        beforeClear: () => throw StateError('restore failed'),
      ),
      throwsStateError,
    );
    expect(store.stagedBoundary(session), input.id);
    expect(store.messages(session), isEmpty);
    await store.clearRevert(
      session,
      beforeClear: () {
        expect(store.stagedBoundary(session), input.id);
      },
    );
    await store.clearRevert(session);
    await reopen();
    expect(
      store
          .events(session)
          .where((event) => event.kind == SessionEventKind.revertCleared),
      hasLength(1),
    );
    expect(store.stagedBoundary(session), isNull);
    expect(store.messages(session).single.id, input.id);
  });
}
