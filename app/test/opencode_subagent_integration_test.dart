import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
  late List<String> parentInputs;
  String? child, nextWork;
  Completer<void>? blockedChild;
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
      sessions: sessions,
      backup: journal,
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
            });
          }
        } else {
          child = request.sessionId;
          childRequests++;
          if (blockedChild case final started?) {
            started.complete();
            await request.cancellation.whenInterrupted;
            return;
          }
          final job = subagents.runningJob(child!);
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
          model: const SessionModelRef(providerId: 'local', id: 'fixture'),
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
      profiles: const {'writer': (id: 'writer', model: null)},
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
    nextWork = child = null;
    blockedChild = null;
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
      final mutation = await journal.begin(
        sessionId: _parent,
        turnId: turn.id,
        paths: [_file, 'uncertain.md', 'private.md'],
      );
      await note.writeAsString('recorded');
      await mutation.recordApplied(
        _file,
        expected: OpencodeTurnFileResult.bytes('recorded'.codeUnits),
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
}
