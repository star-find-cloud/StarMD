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
  late int now;
  const parent = 'parent';
  const remote = 'other';
  const model = {'providerID': 'provider', 'id': 'model'};
  const tokens = {
    'input': 4,
    'output': 2,
    'reasoning': 1,
    'cache': {'read': 0, 'write': 0},
  };
  const succeeded = {'finish': 'stop', 'cost': 1.25, 'tokens': tokens};
  const aborted = {'type': 'aborted', 'message': 'Tool execution interrupted'};
  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true);

  setUp(() async {
    now = 10;
    final directory = await Directory.systemTemp.createTemp(
      'assistant-sqlite-',
    );
    file = File('${directory.path}/session.sqlite3');
    store = await OpenCodeSessionStore.open(file, clock: clock);
    store.create(sessionId: parent, workspaceId: 'workspace');
    store.create(sessionId: remote, workspaceId: 'workspace');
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

  SessionAssistantStep start(
    String id, {
    String owner = parent,
    String? snapshot,
  }) => store.startAssistantStep(
    sessionId: owner,
    assistantMessageId: id,
    agent: 'build',
    model: model,
    dispatchedAt: DateTime.fromMillisecondsSinceEpoch(now - 1, isUtc: true),
    snapshot: snapshot,
  );

  Map<String, Object?> assistant(SessionAssistantStep step) => store
      .messages(step.sessionId)
      .singleWhere((message) => message.id == step.assistantMessageId)
      .payload;

  List<Map<String, Object?>> parts(SessionAssistantStep step) =>
      (assistant(step)['content'] as List).cast();

  Map<String, Object?> state(Map<String, Object?> tool) =>
      tool['state'] as Map<String, Object?>;

  void toolStart(SessionAssistantStep step, String id, String name) {
    store.recordAssistantEvent(step, SessionEventKind.toolInputStarted, {
      'id': id,
      'name': name,
    });
  }

  void called(
    SessionAssistantStep step,
    String id, {
    bool provider = false,
    Map<String, Object?>? native,
  }) {
    store.recordAssistantEvent(step, SessionEventKind.toolCalled, {
      'id': id,
      'input': {'request': id},
      'executed': provider,
      'native': ?native,
    });
  }

  void succeedTool(
    SessionAssistantStep step,
    String id,
    String result, {
    Map<String, Object?>? native,
    Map<String, Object?>? metadata,
  }) {
    store.recordAssistantEvent(step, SessionEventKind.toolSuccess, {
      'id': id,
      'content': [
        {'type': 'text', 'text': result},
      ],
      'executed': false,
      'native': ?native,
      'metadata': ?metadata,
    });
  }

  // session-projector.test.ts:898,1112,2821 and tool-subagent.test.ts:426.
  test(
    'reopen preserves the ordered parts and both kinds of tool settlement',
    () async {
      final step = start('assistant', snapshot: 'before');
      now = 11;
      store.recordAssistantEvent(step, SessionEventKind.stepFirstToken);
      store.recordAssistantEvent(step, SessionEventKind.reasoningStarted, {
        'ordinal': 0,
        'native': {'signature': 'start'},
      });
      store.recordAssistantEvent(step, SessionEventKind.textStarted, {
        'ordinal': 0,
      });
      toolStart(step, 'hosted', 'web_search');
      toolStart(step, 'local', 'subagent');
      store.recordAssistantEvent(step, SessionEventKind.toolInputEnded, {
        'id': 'hosted',
        'text': '{"request":"hosted"}',
      });
      called(step, 'hosted', provider: true, native: {'call': 'provider'});
      called(step, 'local');
      store.recordAssistantEvent(step, SessionEventKind.toolDurable, {
        'id': 'local',
        'data': {'binding': 'persisted'},
      });
      expect(state(parts(step).last)['data'], {'binding': 'persisted'});
      now = 12;
      store.recordAssistantEvent(step, SessionEventKind.reasoningEnded, {
        'ordinal': 0,
        'text': 'Full reasoning',
        'native': {'signature': 'end'},
      });
      store.recordAssistantEvent(step, SessionEventKind.textEnded, {
        'ordinal': 0,
        'text': 'Full text',
      });
      store.recordAssistantEvent(step, SessionEventKind.stepStreamed);
      await reopen();

      expect(parts(step).map((part) => part['type']), [
        'reasoning',
        'text',
        'tool',
        'tool',
      ]);
      expect(state(parts(step)[2])['status'], 'running');
      expect(state(parts(step)[3])['data'], {'binding': 'persisted'});
      now = 13;
      succeedTool(
        step,
        'local',
        'child running',
        metadata: {'sessionID': 'ses_child', 'status': 'running'},
      );
      succeedTool(
        step,
        'hosted',
        'provider result',
        native: {'result': 'provider'},
      );
      now = 14;
      final ended = store.recordAssistantEvent(
        step,
        SessionEventKind.stepEnded,
        {
          ...succeeded,
          'rawFinish': 'end_turn',
          'snapshot': 'after',
          'files': ['notes.md'],
        },
      )!;
      await reopen();
      final data = assistant(step);
      expect(data['time'], {
        'created': 9,
        'firstToken': 11,
        'streamed': 12,
        'completed': 14,
      });
      expect(data['finish'], 'stop');
      expect(data['rawFinish'], 'end_turn');
      expect(data['tokens'], tokens);
      expect(data['cost'], 1.25);
      expect(data['snapshot'], {
        'start': 'before',
        'end': 'after',
        'files': ['notes.md'],
      });
      final content = parts(step);
      expect(content[0], {
        'type': 'reasoning',
        'text': 'Full reasoning',
        'native': {'signature': 'end'},
        'time': {'created': 11, 'completed': 12},
      });
      expect(content[1], {'type': 'text', 'text': 'Full text'});
      expect(content[2]['executed'], true);
      expect(content[2]['native'], {'call': 'provider', 'result': 'provider'});
      expect(state(content[2]), {
        'status': 'completed',
        'input': {'request': 'hosted'},
        'content': [
          {'type': 'text', 'text': 'provider result'},
        ],
      });
      expect(content[3]['executed'], false);
      expect(state(content[3])['metadata'], {
        'sessionID': 'ses_child',
        'status': 'running',
      });
      expect(store.messages(parent).single.sequence, step.startedSequence);
      expect(
        store.events(parent, afterSequence: ended.sequence - 1).single.kind,
        SessionEventKind.stepEnded,
      );
    },
  );

  // session-runner-tool-events.test.ts:273; message-updater.ts:382–400.
  test('retains malformed raw input and a child handle in durable failure, without reopening settled state', () async {
    final step = start('assistant');
    toolStart(step, 'malformed', 'write');
    const partial = '{"path":"a';
    final raw = store.recordAssistantEvent(
      step,
      SessionEventKind.toolInputEnded,
      {'id': 'malformed', 'text': partial},
    )!;
    expect(state(parts(step).single)['input'], partial);
    store.recordAssistantEvent(step, SessionEventKind.toolFailed, {
      'id': 'malformed',
      'error': {'type': 'tool.input.invalid', 'message': 'Malformed'},
      'executed': false,
    });
    toolStart(step, 'interrupted', 'subagent');
    called(step, 'interrupted');
    store.recordAssistantEvent(step, SessionEventKind.toolFailed, {
      'id': 'interrupted',
      'error': aborted,
      'executed': false,
      'metadata': {'sessionID': 'ses_running_child', 'status': 'running'},
    });
    succeedTool(step, 'interrupted', 'late success');
    store.recordAssistantEvent(step, SessionEventKind.stepFailed, {
      'error': aborted,
    });
    await reopen();

    final content = parts(step);
    expect(
      store.events(parent, afterSequence: raw.sequence - 1).first.data['text'],
      partial,
    );
    expect(state(content[0])['status'], 'error');
    expect(state(content[0])['input'], isEmpty);
    expect(content[0]['time'], isNot(contains('ran')));
    expect(state(content[1])['status'], 'error');
    expect(state(content[1])['metadata'], {
      'sessionID': 'ses_running_child',
      'status': 'running',
    });
    expect(assistant(step)['finish'], 'error');
    expect(assistant(step)['error'], aborted);
  });

  // message-updater.ts:276–305; projector.ts:1140–1156.
  test(
    'an ended event after failure still projects finish, usage and files',
    () async {
      final step = start('assistant', snapshot: 'before');
      const failure = {
        'error': aborted,
        'rawFinish': 'transport_interrupted',
        'native': {'response': 'partial'},
        'snapshot': 'partial',
        'files': ['earlier.md'],
      };
      final failed = store.recordAssistantEvent(
        step,
        SessionEventKind.stepFailed,
        failure,
      )!;
      final firstProjection = assistant(step);
      expect(firstProjection['finish'], 'error');
      expect(firstProjection['error'], aborted);
      expect(firstProjection['time'], {'created': 9, 'completed': 10});

      now = 11;
      final repeated = store.recordAssistantEvent(
        step,
        SessionEventKind.stepFailed,
        failure,
      )!;
      expect(repeated.data, failed.data);
      expect(repeated.id, isNot(failed.id));
      expect(assistant(step), firstProjection);

      now = 12;
      const finish = {
        ...succeeded,
        'rawFinish': 'end_turn',
        'native': {'response': 'finished'},
        'snapshot': 'after',
        'files': ['notes.md'],
      };
      final ended = store.recordAssistantEvent(
        step,
        SessionEventKind.stepEnded,
        finish,
      )!;
      now = 13;
      final late = store.recordAssistantEvent(
        step,
        SessionEventKind.stepFailed,
        {
          'error': {'type': 'aborted', 'message': 'Later interruption'},
          'snapshot': 'discarded',
          'files': ['discarded.md'],
        },
      )!;

      await reopen();
      final terminal = store.events(
        parent,
        afterSequence: step.startedSequence,
      );
      final emitted = [failed, repeated, ended, late];
      expect(
        terminal.map((event) => event.id),
        emitted.map((event) => event.id),
      );
      expect(terminal.map((event) => event.sequence), [
        step.startedSequence + 1,
        step.startedSequence + 2,
        step.startedSequence + 3,
        step.startedSequence + 4,
      ]);
      expect(terminal.map((event) => event.kind), [
        SessionEventKind.stepFailed,
        SessionEventKind.stepFailed,
        SessionEventKind.stepEnded,
        SessionEventKind.stepFailed,
      ]);
      expect(
        terminal.map((event) => event.data),
        emitted.map((event) => event.data),
      );
      final projected = assistant(step);
      expect(projected['time'], {'created': 9, 'completed': 12});
      expect(projected['finish'], 'stop');
      expect(projected['rawFinish'], 'end_turn');
      expect(projected['native'], {'response': 'finished'});
      expect(projected['cost'], 1.25);
      expect(projected['tokens'], tokens);
      expect(projected['snapshot'], {
        'start': 'before',
        'end': 'after',
        'files': ['notes.md'],
      });
      // The upstream Ended updater does not erase an already recorded error.
      expect(projected['error'], aborted);

      final db = sqlite3.open(file.path);
      addTearDown(db.close);
      final row = db.select(
        'SELECT sequence, payload FROM session_message WHERE session_id = ? AND id = ?',
        [step.sessionId, step.assistantMessageId],
      ).single;
      expect(row['sequence'], step.startedSequence);
      expect(
        jsonDecode(row['payload'] as String),
        Map.of(projected)..remove('content'),
      );
    },
  );

  // projector.ts:491–506,742–781 and message-updater.ts:220–266.
  test('isolates call identity across messages and sessions, including a reused assistant ID', () async {
    final old = start('first');
    final other = start('elsewhere', owner: remote);
    toolStart(old, 'same', 'first tool');
    called(old, 'same');
    succeedTool(old, 'same', 'old result');
    toolStart(other, 'same', 'other tool');
    called(other, 'same');
    store.recordAssistantEvent(old, SessionEventKind.stepEnded, succeeded);
    store.recordAssistantEvent(old, SessionEventKind.stepFailed, {
      'error': aborted,
    });
    expect(assistant(old)['finish'], 'stop');
    expect(assistant(old), isNot(contains('error')));

    now = 20;
    final newer = start('second');
    toolStart(newer, 'same', 'new tool');
    called(newer, 'same');
    succeedTool(newer, 'same', 'new result');
    final retried = start('second');
    expect(retried.startedSequence, greaterThan(newer.startedSequence));
    toolStart(retried, 'same', 'retry tool');
    called(retried, 'same');
    final before = store.events(parent).length;
    expect(
      store.recordAssistantEvent(newer, SessionEventKind.toolSuccess, {
        'id': 'same',
        'content': [
          {'type': 'text', 'text': 'old retry'},
        ],
        'executed': false,
      }),
      isNull,
    );
    expect(
      store.recordAssistantEvent(newer, SessionEventKind.stepFailed, {
        'error': aborted,
      }),
      isNull,
    );
    expect(store.events(parent), hasLength(before));
    expect(state(parts(retried).last)['status'], 'running');
    succeedTool(retried, 'same', 'right retry');
    await reopen();

    expect(parts(old).single['name'], 'first tool');
    expect(state(parts(other).single)['status'], 'running');
    expect(parts(retried).map((part) => part['name']), [
      'new tool',
      'retry tool',
    ]);
    expect(state(parts(retried).last)['content'], [
      {'type': 'text', 'text': 'right retry'},
    ]);
    expect(store.messages(parent).last.sequence, newer.startedSequence);
  });

  // session-projector.test.ts:713–797; message-updater.ts:42–96,144–150.
  test('user execution terminal seals the newest unfinished assistant; shutdown leaves it open', () async {
    final execution = store.startExecution(parent)!;
    final first = start('first');
    store.recordAssistantEvent(first, SessionEventKind.retryScheduled, {
      'attempt': 1,
      'at': 20,
      'error': aborted,
    });
    final second = start('second');
    expect((assistant(first)['time'] as Map)['completed'], 10);
    expect(assistant(first), isNot(contains('retry')));
    store.recordAssistantEvent(second, SessionEventKind.retryScheduled, {
      'attempt': 1,
      'at': 30,
      'error': aborted,
    });
    now = 21;
    expect(
      store.settleInterrupted(
        execution,
        reason: SessionInterruptionReason.shutdown,
      ),
      true,
    );
    await reopen();
    expect(assistant(second), isNot(contains('retry')));
    expect((assistant(second)['time'] as Map)['completed'], isNull);
    final resumed = store.startExecution(parent)!;
    now = 22;
    expect(
      store.settleInterrupted(resumed, reason: SessionInterruptionReason.user),
      true,
    );
    expect((assistant(first)['time'] as Map)['completed'], 10);
    expect((assistant(second)['time'] as Map)['completed'], 22);
    expect(assistant(second)['finish'], 'error');
    expect(store.messages(parent).last.kind, SessionMessageKind.idle);
  });

  // session-projector.test.ts:2638 plus the durable transaction boundary.
  test(
    'revert cascades only the affected parts and leaves their durable events',
    () async {
      final first = start('keep');
      store.recordAssistantEvent(first, SessionEventKind.textStarted, {
        'ordinal': 0,
      });
      store.recordAssistantEvent(first, SessionEventKind.textEnded, {
        'ordinal': 0,
        'text': 'Survives',
      });
      final second = start('rewind');
      final other = start('foreign', owner: remote);
      for (final step in [second, other]) {
        toolStart(step, 'same', 'subagent');
        called(step, 'same');
        succeedTool(
          step,
          'same',
          'background',
          metadata: {'sessionID': 'ses_child'},
        );
      }
      await store.stageRevert(parent, second.assistantMessageId);
      expect(store.messages(parent).single.id, first.assistantMessageId);
      expect(store.messages(parent, includeStaged: true), hasLength(2));
      store.commitRevert(parent);
      await reopen();
      expect(parts(first).single['text'], 'Survives');
      expect(state(parts(other).single)['metadata'], {
        'sessionID': 'ses_child',
      });
      expect(
        store
            .events(parent)
            .any((event) => event.data['assistantMessageID'] == 'rewind'),
        true,
      );
      expect(
        store.recordAssistantEvent(second, SessionEventKind.stepFailed, {
          'error': aborted,
        }),
        isNull,
      );
      final db = sqlite3.open(file.path);
      addTearDown(db.close);
      expect(
        db.select(
          "SELECT ordinal FROM session_part WHERE message_id = 'rewind'",
        ),
        isEmpty,
      );
    },
  );

  test('bad canonical payload and failed event append leave parts and log unchanged', () {
    final step = start('assistant');
    toolStart(step, 'validate', 'tool');
    called(step, 'validate');
    final count = store.events(parent).length;
    expect(
      () => store.recordAssistantEvent(step, SessionEventKind.toolSuccess, {
        'id': 'validate',
        'executed': false,
        'content': [],
      }),
      throwsA(
        isA<AppError>().having(
          (error) => error.code,
          'code',
          AppErrorCode.invalidInput,
        ),
      ),
    );
    final db = sqlite3.open(file.path);
    addTearDown(db.close);
    db.execute("""
      CREATE TRIGGER reject_tool_terminal BEFORE INSERT ON session_event
      WHEN NEW.type = 'session.tool.success'
      BEGIN SELECT RAISE(ABORT, 'fixture failure'); END
    """);
    expect(
      () => succeedTool(step, 'validate', 'discard'),
      throwsA(isA<AppError>()),
    );
    expect(store.events(parent), hasLength(count));
    expect(state(parts(step).single)['status'], 'running');
  });
}
