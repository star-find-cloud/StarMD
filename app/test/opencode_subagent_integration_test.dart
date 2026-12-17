import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/file_tools/file_tool_execution.dart';
import 'package:starmd/ai/file_tools/workspace_file_image.dart';
import 'package:starmd/ai/file_tools/workspace_file_writer.dart';
import 'package:starmd/ai/file_tools/opencode_file_mutation.dart';
import 'package:starmd/ai/file_tools/opencode_file_revert.dart';
import 'package:starmd/ai/file_tools/opencode_file_workspace.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_subagent.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';
import 'package:starmd/ai/session/session_tool_runtime.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';

const _parent = 'parent';
const _file = 'note.md';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporary, root, private;
  late File db, note;
  late OpenCodeSessionStore sessions;
  late OpencodeTurnFileBackup journal;
  late SessionRunCoordinator coordinator;
  late OpenCodeSubagents subagents;
  late SessionToolPermission permission;
  late List<Object> lifecycle;
  late Set<String> acted;
  late List<String> parentInputs, childInputs, childModels;
  String? child, nextWork;
  Completer<void>? blockedChild, childReached, letChildWork;
  String? chosenModel;
  bool sentFollowups = false, crossTurnFollowup = false;
  var childRequests = 0;
  var resumeChild = false, nested = false;

  SessionToolScope scope(String id) =>
      SessionToolScope.workspace(canAccess: (_) => true);
  SessionToolCall call(String id, String name, Map<String, Object?> input) =>
      SessionToolCall(id: id, name: name, input: input);

  Future<void> open() async {
    sessions = await OpenCodeSessionStore.open(db);
    sessions.create(sessionId: _parent, workspaceId: 'fixture');
    permission = SessionToolPermission(
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
      ],
    );
    final documents = DocumentStore(root, WorkspaceQueue());
    final locks = OpenCodeFileLocks();
    final workspace = OpenCodeFileWorkspace(
      documents: documents,
      permissions: permission,
      scopeFor: (invocation) => scope(invocation.sessionId),
    );
    journal = await OpencodeTurnFileBackup.open(
      workspace: documents,
      privateDirectory: private,
      hasUnsavedChanges: (_) => false,
      withPaths: <T>(paths, action) =>
          locks.run(paths.map(workspace.canonical), action),
    );
    final files = OpenCodeFileMutations(
      workspace: workspace,
      execution: FileToolExecution(sessions, journal),
      locks: locks,
    );
    late SessionToolRuntime runtime;
    final runner = OpenCodeSessionRunner(
      sessions,
      checkRestartFiles: (id, assistant) =>
          files.restartEvidence(id, assistant, scopeForSession: scope),
      stream: (request) async* {
        if (request.toolsDisabled) {
          yield const SessionTextStart(id: 'summary');
          yield const SessionTextEnd(
            id: 'summary',
            text: '## Work State\nThe workspace note was edited by a child.',
          );
        } else if (request.sessionId == _parent) {
          parentInputs.add(request.messages.map((m) => m.content).join());
          if (nextWork case final work?) {
            nextWork = null;
            yield call('delegate-$work', 'subagent', {
              'agent': 'writer',
              'description': 'Edit fixture note',
              'prompt': work,
              if (resumeChild) 'sessionID': child,
              'model': ?chosenModel,
            });
          } else if (!crossTurnFollowup &&
              childReached != null &&
              !sentFollowups) {
            await childReached!.future;
            sentFollowups = true;
            for (final work in ['middle edit', 'final edit']) {
              yield call('delegate-$work', 'subagent', {
                'agent': 'writer',
                'description': 'Update the active note',
                'prompt': work,
                'sessionID': child,
              });
            }
          } else if (!crossTurnFollowup && letChildWork?.isCompleted == false) {
            letChildWork!.complete();
          }
        } else {
          child = request.sessionId;
          childRequests++;
          childInputs.add(request.messages.map((m) => m.content).join());
          childModels.add(request.model.id);
          if (blockedChild case final started?) {
            started.complete();
            await request.cancellation.whenInterrupted;
            return;
          }
          final job = subagents.runningJob(child!);
          if (childReached case final reached?
              when !reached.isCompleted &&
                  (!crossTurnFollowup ||
                      (job != null && acted.contains(job.id)))) {
            reached.complete();
            await letChildWork!.future;
          }
          if (job != null && acted.add(job.id)) {
            yield call('write-${job.id}', 'write', {
              'path': _file,
              'content': job.prompt,
            });
            if (nested) {
              yield call('nested-${job.id}', 'subagent', {
                'agent': 'writer',
                'description': 'Nested fixture',
                'prompt': 'no',
              });
            }
          } else {
            yield const SessionTextStart(id: 'text');
            yield const SessionTextEnd(
              id: 'text',
              text: 'Delegated fixture complete.',
            );
          }
        }
        yield const SessionModelFinish(reason: 'stop');
      },
      select: (id) => runtime.select(
        SessionRunnerSelection(
          agent: subagents.runningJob(id)?.agent ?? 'parent',
          model: SessionModelRef(
            providerId: 'local',
            id: subagents.runningJob(id)?.model?.split('/').last ?? 'fixture',
          ),
          system: const [],
          compaction: const SessionCompactionSettings(auto: false, keep: 0),
        ),
        sessionId: id,
      ),
      retryWait: (_) async {},
    );
    coordinator = SessionRunCoordinator(
      sessions,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycle.add(error),
    );
    subagents = OpenCodeSubagents(
      sessions: sessions,
      coordinator: coordinator,
      permissions: permission,
      scopeForSession: scope,
      profiles: const {'writer': (id: 'writer', model: 'local/default')},
      resolveModel: (value) => value == 'local/selected' ? value : null,
      reportFailure: (error, _) => lifecycle.add(error),
    );
    runtime = SessionToolRuntime(
      registry: SessionToolRegistry([subagents.tool, ...files.tools]),
      permissions: permission,
      accessFor: (_, _) =>
          throw StateError('File and delegation tools own access'),
    );
  }

  Future<void> close() async {
    await coordinator.close();
    await subagents.close();
    journal.close();
    sessions.close();
  }

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('starmd-subagent-');
    root = await Directory(p.join(temporary.path, 'workspace')).create();
    private = await Directory(p.join(temporary.path, 'private')).create();
    db = File(p.join(private.path, 'session.sqlite3'));
    note = await File(p.join(root.path, _file)).writeAsString('initial');
    lifecycle = [];
    acted = {};
    parentInputs = [];
    childInputs = [];
    childModels = [];
    nextWork = child = chosenModel = null;
    blockedChild = childReached = letChildWork = null;
    sentFollowups = crossTurnFollowup = false;
    childRequests = 0;
    resumeChild = nested = false;
    await open();
  });

  tearDown(() async {
    await close();
    await temporary.delete(recursive: true);
  });

  Future<SessionAdmission> run(String work) async {
    nextWork = work;
    final turn = await sessions.prompt(
      sessionId: _parent,
      resume: false,
      prepare: (_) => {'text': 'Work: $work'},
    );
    await coordinator.run(_parent);
    final stop = Stopwatch()..start();
    while (child == null && stop.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(child, isNotNull);
    await subagents.awaitIdle(child!);
    await coordinator.awaitIdle(_parent);
    expect(lifecycle, isEmpty);
    return turn;
  }

  test(
    'Compaction, reopen and two parent rewinds restore actual child writes',
    () async {
      final first = await run('first edit');
      final originalChild = child;
      expect(await note.readAsString(), 'first edit');
      resumeChild = true;
      final second = await run('second edit');
      expect(await note.readAsString(), 'second edit');
      expect(child, originalChild);
      expect(acted, hasLength(2));
      final reports = sessions
          .messages(_parent)
          .where(
            (message) =>
                (message.payload['metadata'] as Map?)?['source'] == 'subagent',
          );
      expect(reports, hasLength(2));
      expect(
        reports.last.payload['text'],
        contains('Delegated fixture complete.'),
      );
      final checkpoint = sessions.enqueueCompaction(_parent, resume: false);
      await coordinator.run(_parent);
      final summary = sessions
          .messages(_parent)
          .singleWhere((message) => message.id == checkpoint.id);
      expect(summary.kind, SessionMessageKind.compaction);
      expect(summary.payload['status'], 'completed');
      await close();
      await open();
      expect(
        sessions
            .messages(_parent)
            .any(
              (message) =>
                  message.id == checkpoint.id &&
                  message.payload['status'] == 'completed',
            ),
        isTrue,
      );
      final restore = OpenCodeFileRevert(sessions, journal);
      expect((await restore.stage(_parent, second.id)).complete, isTrue);
      expect(await note.readAsString(), 'first edit');
      restore.commit(_parent);
      expect((await restore.stage(_parent, first.id)).complete, isTrue);
      expect(await note.readAsString(), 'initial');
      restore.commit(_parent);
      expect(acted, hasLength(2));
    },
  );

  test(
    'Child inherits parent file denial and cannot exceed the default depth',
    () async {
      nested = true;
      permission.setSessionRules(_parent, [
        SessionPermissionRule('edit', note.path, SessionPermissionEffect.deny),
      ]);
      await run('not allowed');
      expect(await note.readAsString(), 'initial');
      final errors = sessions
          .events(child!)
          .where((e) => e.kind == SessionEventKind.toolFailed);
      expect(
        errors.map((e) => e.data.toString()).join(),
        contains('permission.rejected'),
      );
      expect(
        errors.map((e) => e.data.toString()).join(),
        contains('depth limit'),
      );
    },
  );

  test(
    'Restart reports a settled child without repeating its file write',
    () async {
      final turn = await sessions.prompt(
        sessionId: _parent,
        resume: false,
        prepare: (_) => {'text': 'Run durable job'},
      );
      expect(sessions.startExecution(_parent), isNotNull);
      sessions.promote(_parent, includeQueued: true);
      const assistant = 'delegation-before-restart';
      sessions.startAssistantStep(
        sessionId: _parent,
        assistantMessageId: assistant,
        agent: 'parent',
        model: const {'providerID': 'local', 'id': 'fixture'},
        dispatchedAt: DateTime.now(),
      );
      final job = sessions.enqueueSubagent(
        parentId: _parent,
        assistantId: assistant,
        invocationId: 'delegation',
        maxDepth: 1,
        agent: 'writer',
        description: 'Write fixture before restart',
        prompt: 'saved before restart',
      );
      expect(job.owner, (sessionId: _parent, turnId: turn.id));
      expect(sessions.admitSubagent(job), isTrue);
      // The app exits after the child terminal, before the background result
      // reaches the parent. Leave the job row at that persisted boundary.
      await coordinator.run(job.childId);
      expect(await note.readAsString(), 'saved before restart');
      expect(sessions.pendingSubagents(), [job.childId]);
      final before = childRequests;
      await close();
      await open();
      subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
      await subagents.awaitIdle(job.childId);
      await coordinator.awaitIdle(_parent);
      expect(childRequests, before);
      expect(parentInputs.first, contains('Delegated fixture complete.'));
      expect(await note.readAsString(), 'saved before restart');
      expect(sessions.pendingSubagents(), isEmpty);
      expect(
        sessions
            .messages(_parent)
            .where(
              (message) =>
                  (message.payload['metadata'] as Map?)?['source'] ==
                  'subagent',
            ),
        hasLength(1),
      );
      expect(lifecycle, isEmpty);
    },
  );

  test('Parent rewind cancels and joins an active delegated writer', () async {
    final started = blockedChild = Completer<void>();
    nextWork = 'must not be written';
    final turn = await sessions.prompt(
      sessionId: _parent,
      resume: false,
      prepare: (_) => {'text': 'Delegate then undo'},
    );
    await coordinator.run(_parent);
    await started.future.timeout(const Duration(seconds: 4));
    expect(coordinator.isActive(child!), isTrue);
    final result = await OpenCodeFileRevert(
      sessions,
      journal,
    ).stage(_parent, turn.id);
    expect(result.complete, isTrue);
    await subagents.awaitIdle(child!);
    expect(coordinator.isActive(child!), isFalse);
    expect(sessions.pendingSubagents(), isEmpty);
    expect(await note.readAsString(), 'initial');
    expect(
      sessions
          .events(_parent)
          .where(
            (event) =>
                event.kind == SessionEventKind.inboxEnqueued &&
                event.data.toString().contains('state: cancelled'),
          ),
      isEmpty,
    );
    expect(lifecycle, isEmpty);
  });

  test(
    'Restart reports only authorized journal facts from an interrupted write',
    () async {
      final uncertain = await File(p.join(root.path, 'uncertain.md'))
          .writeAsString('before');
      final hidden = await File(p.join(root.path, 'private.md'))
          .writeAsString('before');
      final turn = await sessions.prompt(
        sessionId: _parent,
        resume: false,
        prepare: (_) => {'text': 'Save files'},
      );
      expect(sessions.startExecution(_parent), isNotNull);
      sessions.promote(_parent, includeQueued: true);
      final step = sessions.startAssistantStep(
        sessionId: _parent,
        assistantMessageId: 'interrupted-write',
        agent: 'parent',
        model: const {'providerID': 'local', 'id': 'fixture'},
        dispatchedAt: DateTime.now(),
      );
      sessions.recordAssistantEvent(step, SessionEventKind.toolInputStarted, {
        'id': 'write-receipt',
        'name': 'write',
      });
      sessions.recordAssistantEvent(step, SessionEventKind.toolCalled, {
        'id': 'write-receipt',
        'input': {'path': _file, 'content': 'planned'},
        'executed': false,
      });
      final documents = DocumentStore(root, WorkspaceQueue());
      final mutation = await journal.begin(
        sessionId: _parent,
        turnId: turn.id,
        originals: {
          for (final path in [_file, 'uncertain.md', 'private.md'])
            path: await WorkspaceFileImage.capture(documents, path),
        },
      );
      await note.writeAsString('recorded');
      await mutation.recordApplied(
        _file,
        expected: OpencodeTurnFileResult.bytes(
          'recorded'.codeUnits,
          identity: WorkspaceFileWriter(documents).landedIdentity(_file),
        ),
      );
      await uncertain.writeAsString('unconfirmed');
      await hidden.writeAsString('not model-visible');
      await close();
      await open();

      permission.setSessionRules(_parent, [
        SessionPermissionRule(
          'read',
          hidden.path,
          SessionPermissionEffect.deny,
        ),
      ]);
      subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
      await coordinator.awaitIdle(_parent);
      final notice =
          sessions
                  .messages(_parent)
                  .singleWhere(
                    (m) =>
                        (m.payload['metadata'] as Map?)?['notice'] ==
                        'restart-files',
                  )
                  .payload['text']
              as String;
      expect(notice, contains('Recorded effects still on disk: ["note.md"]'));
      expect(
        notice,
        contains('Unverified effects or later changes: ["uncertain.md"]'),
      );
      expect(notice, isNot(contains('private.md')));
      expect(await note.readAsString(), 'recorded');
      expect(await uncertain.readAsString(), 'unconfirmed');
      expect(
        sessions
            .events(_parent)
            .where(
              (e) =>
                  e.kind == SessionEventKind.toolCalled &&
                  e.data['id'] == 'write-receipt',
            ),
        hasLength(1),
      );
      expect(
        sessions
            .events(_parent)
            .where(
              (e) =>
                  e.kind == SessionEventKind.toolSuccess &&
                  e.data['id'] == 'write-receipt',
            ),
        isEmpty,
      );
      expect(lifecycle, isEmpty);
    },
  );

  test(
    'Two follow-ups to an active child share one background result',
    () async {
      childReached = Completer<void>();
      letChildWork = Completer<void>();
      final turn = await run('original edit')
          .timeout(const Duration(seconds: 6));
      expect(await note.readAsString(), 'final edit');
      final sent = sessions
          .messages(child!)
          .where((message) => message.kind == SessionMessageKind.user)
          .map((message) => message.payload['text'])
          .toList();
      expect(sent, [
        'You are a subagent spawned by another session.\noriginal edit',
        'middle edit',
        'final edit',
      ]);
      final reports = sessions
          .messages(_parent)
          .where(
            (message) =>
                (message.payload['metadata'] as Map?)?['source'] == 'subagent',
          );
      expect(reports, hasLength(1));
      final immediate = sessions
          .events(_parent)
          .where(
            (event) =>
                event.kind == SessionEventKind.toolSuccess &&
                (event.data['id'] as String?)?.startsWith('delegate-') == true,
          )
          .toList();
      expect(immediate, hasLength(3));
      expect(
        immediate.first.data.toString(),
        contains('follow-up instructions'),
      );
      final restored = await OpenCodeFileRevert(
        sessions,
        journal,
      ).stage(_parent, turn.id);
      expect(restored.complete, isTrue);
      expect(await note.readAsString(), 'initial');
    },
  );

  test(
    'An explicit child model persists when the same profile resumes',
    () async {
      chosenModel = 'local/selected';
      await run('selected model edit');
      expect(childModels, isNotEmpty);
      expect(childModels, everyElement('selected'));
      await close();
      await open();
      final original = child;
      resumeChild = true;
      chosenModel = null;
      await run('follow-up after reopen');
      expect(child, original);
      expect(childModels, everyElement('selected'));
      expect(await note.readAsString(), 'follow-up after reopen');
    },
  );

  Future<SessionSubagentJob> admitBeforeChildClaim(String work) async {
    await sessions.prompt(
      sessionId: _parent,
      resume: false,
      prepare: (_) => {'text': 'Delegate'},
    );
    sessions.promote(_parent, includeQueued: true);
    const assistant = 'startup-delegation';
    sessions.startAssistantStep(
      sessionId: _parent,
      assistantMessageId: assistant,
      agent: 'parent',
      model: const {'providerID': 'local', 'id': 'fixture'},
      dispatchedAt: DateTime.now(),
    );
    final job = sessions.enqueueSubagent(
      parentId: _parent,
      assistantId: assistant,
      invocationId: 'startup-delegate',
      maxDepth: 1,
      agent: 'writer',
      description: 'Recover admitted child input',
      prompt: work,
    );
    expect(sessions.admitSubagent(job), isTrue);
    expect(sessions.startExecution(job.childId), isNotNull);
    return job;
  }

  test('A follow-up joins a durable running child before its recovery executor wakes', () async {
    final job = await admitBeforeChildClaim('original before reopen');
    await close();
    await open();
    final follow = sessions.enqueueSubagent(
      parentId: _parent,
      assistantId: 'startup-delegation',
      invocationId: 'steer-before-executor',
      childId: job.childId,
      maxDepth: 1,
      agent: 'writer',
      description: 'Steer the recovering child',
      prompt: 'latest task before start',
    );
    expect(follow.joined, isTrue);
    expect(coordinator.isActive(job.childId), isFalse);
    subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
    await subagents.awaitIdle(job.childId);
    await coordinator.awaitIdle(_parent);
    expect(childInputs.first, contains('original before reopen'));
    expect(childInputs.first, contains('latest task before start'));
    expect(await note.readAsString(), 'latest task before start');
    expect(sessions.pendingSubagents(), isEmpty);
    final reports = sessions
        .messages(_parent)
        .where((m) => (m.payload['metadata'] as Map?)?['source'] == 'subagent');
    expect(reports, hasLength(1));
  });

  test(
    'A new parent turn steers the next child request and owns its actual edit',
    () async {
      crossTurnFollowup = true;
      final reached = childReached = Completer<void>();
      letChildWork = Completer<void>();
      addTearDown(() {
        if (letChildWork?.isCompleted == false) letChildWork!.complete();
      });

      nextWork = 'first owner edit';
      final first = await sessions.prompt(
        sessionId: _parent,
        resume: false,
        prepare: (_) => {'text': 'First parent turn'},
      );
      await coordinator.run(_parent);
      await reached.future.timeout(const Duration(seconds: 4));
      expect(await note.readAsString(), 'first owner edit');
      final before = childInputs.length;
      resumeChild = true;
      nextWork = 'second owner edit';
      final second = await sessions.prompt(
        sessionId: _parent,
        resume: false,
        prepare: (_) => {'text': 'Second parent turn'},
      );
      await coordinator.run(_parent);
      expect(
        sessions.inbox(child!).single.payload['text'],
        'second owner edit',
      );
      letChildWork!.complete();
      await subagents.awaitIdle(child!);
      await coordinator.awaitIdle(_parent);
      expect(childInputs[before], contains('second owner edit'));
      expect(await note.readAsString(), 'second owner edit');

      final restore = OpenCodeFileRevert(sessions, journal);
      expect((await restore.stage(_parent, second.id)).complete, isTrue);
      expect(await note.readAsString(), 'first owner edit');
      restore.commit(_parent);
      expect((await restore.stage(_parent, first.id)).complete, isTrue);
      expect(await note.readAsString(), 'initial');
    },
  );

  test(
    'A recovered child sees its original task in its first model request',
    () async {
      final job = await admitBeforeChildClaim('original child task');
      await close();
      await open();
      subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
      await subagents.awaitIdle(job.childId);
      await coordinator.awaitIdle(_parent);
      expect(childInputs.first, contains('original child task'));
      expect(childInputs.first, contains('You are a subagent spawned'));
      expect(await note.readAsString(), 'original child task');
    },
  );

  test('Restart exhaustion terminates the child job without another write or replay', () async {
    final job = await admitBeforeChildClaim('must never write');
    await close();
    await open();
    final fault = sqlite3.open(db.path);
    try {
      fault.execute("""
        CREATE TRIGGER stop_exhaustion_receipt BEFORE INSERT ON session_event
        WHEN NEW.session_id = 'parent' AND NEW.type = 'session.inbox.enqueued'
          AND instr(NEW.data, '"source":"subagent"') > 0
        BEGIN SELECT RAISE(ABORT, 'receipt not durable'); END
      """);
      expect(
        () => subagents.resumeJobs(
          OpenCodeSessionRestart(sessions, coordinator, maxAttempts: 0),
        ),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.storageFailed,
          ),
        ),
      );
      expect(sessions.executionSummary(job.childId).claimedMs, isNotNull);
      expect(sessions.subagentLatest(job.childId)?.state, 'running');
      expect(childRequests, 0);
      fault.execute('DROP TRIGGER stop_exhaustion_receipt');
    } finally {
      fault.close();
    }
    subagents.resumeJobs(
      OpenCodeSessionRestart(sessions, coordinator, maxAttempts: 0),
    );
    await subagents.awaitIdle(job.childId);
    await coordinator.awaitIdle(_parent);
    expect(childRequests, 0);
    expect(sessions.subagentLatest(job.childId)?.state, 'failed');
    expect(sessions.inbox(job.childId), isEmpty);
    expect(await note.readAsString(), 'initial');
    await close();
    await open();
    subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
    await subagents.awaitIdle(job.childId);
    await coordinator.awaitIdle(_parent);
    expect(childRequests, 0);
    expect(await note.readAsString(), 'initial');
    final reports = sessions
        .messages(_parent)
        .where(
          (message) =>
              (message.payload['metadata'] as Map?)?['source'] == 'subagent',
        );
    expect(reports, hasLength(1));
    expect(
      reports.single.payload['text'],
      contains('restart budget exhausted'),
    );
    expect((reports.single.payload['metadata'] as Map)['state'], 'error');
  });

  Iterable<SessionMessage> subagentReports() => sessions
      .messages(_parent)
      .where(
        (message) =>
            (message.payload['metadata'] as Map?)?['source'] == 'subagent',
      );

  Future<String> launchBlockedChild() async {
    final started = blockedChild = Completer<void>();
    nextWork = 'write only if resumed';
    await sessions.prompt(
      sessionId: _parent,
      resume: false,
      prepare: (_) => {'text': 'Delegate'},
    );
    await coordinator.run(_parent);
    await started.future.timeout(const Duration(seconds: 4));
    final id = child!;
    expect(coordinator.isActive(id), isTrue);
    return id;
  }

  for (final stopTree in [false, true]) {
    test(
      'Independently cancelling a child through ${stopTree ? 'stopTree' : 'interrupt'} is reported once',
      () async {
        final id = await launchBlockedChild();
        if (stopTree) {
          await subagents.stopTree(id);
        } else {
          expect(coordinator.interrupt(id), isTrue);
        }
        await subagents.awaitIdle(id);
        await coordinator.awaitIdle(_parent);
        expect(sessions.subagentLatest(id)?.state, 'cancelled');
        expect(subagentReports(), hasLength(1));
        final report = subagentReports().single.payload;
        expect(
          report['text'],
          allOf(contains('state="cancelled"'), contains('Subagent cancelled')),
        );
        expect((report['metadata'] as Map)['state'], 'cancelled');
        expect(await note.readAsString(), 'initial');
        final before = childRequests;

        await close();
        await open();
        subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
        await subagents.awaitIdle(id);
        await coordinator.awaitIdle(_parent);
        expect(subagentReports(), hasLength(1));
        expect(sessions.subagentLatest(id)?.state, 'cancelled');
        expect(childRequests, before);
        expect(await note.readAsString(), 'initial');
        expect(lifecycle, isEmpty);
      },
    );
  }

  for (final scheduleRecovery in [false, true]) {
    test(
      'Cancelling a parked child ${scheduleRecovery ? 'after' : 'before'} recovery is scheduled lets the same child run new work',
      () async {
        final id = await launchBlockedChild();
        final before = childRequests;
        await close();
        await open();
        blockedChild = null;

        expect(sessions.executionSummary(id).claimedMs, isNotNull);
        final restart = OpenCodeSessionRestart(sessions, coordinator);
        if (scheduleRecovery) {
          subagents.resumeJobs(restart);
          expect(sessions.restartAttempts(id), 1);
        }
        expect(coordinator.isActive(id), isFalse);
        await subagents.stopTree(id);
        await subagents.awaitIdle(id);
        await coordinator.awaitIdle(_parent);

        expect(childRequests, before);
        expect(sessions.executionSummary(id).claimedMs, isNull);
        expect(sessions.restartAttempts(id), 0);
        expect(sessions.subagentLatest(id)?.state, 'cancelled');
        expect(
          (subagentReports().single.payload['metadata'] as Map)['state'],
          'cancelled',
        );
        expect(await note.readAsString(), 'initial');
        expect(restart.resumePreparedChild(id), isFalse);

        await close();
        await open();
        expect(sessions.executionSummary(id).claimedMs, isNull);
        expect(sessions.restartAttempts(id), 0);
        resumeChild = true;
        await run('new work after cancelling recovery');
        expect(child, id);
        expect(childRequests - before, 2);
        expect(sessions.subagentLatest(id)?.state, 'completed');
        expect(await note.readAsString(), 'new work after cancelling recovery');
        expect(
          subagentReports().map(
            (report) => (report.payload['metadata'] as Map)['state'],
          ),
          ['cancelled', 'completed'],
        );
      },
    );
  }

  test('Host shutdown does not report a child cancellation', () async {
    final id = await launchBlockedChild();
    final before = childRequests;
    await close();
    await open();
    expect(sessions.subagentLatest(id)?.state, 'running');
    expect(subagentReports(), isEmpty);
    blockedChild = null;
    subagents.resumeJobs(OpenCodeSessionRestart(sessions, coordinator));
    await subagents.awaitIdle(id);
    await coordinator.awaitIdle(_parent);
    expect(childRequests, greaterThan(before));
    expect(await note.readAsString(), 'write only if resumed');
    expect(sessions.subagentLatest(id)?.state, 'completed');
    expect(
      (subagentReports().single.payload['metadata'] as Map)['state'],
      'completed',
    );
    expect(lifecycle, isEmpty);
  });
}
