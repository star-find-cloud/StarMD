import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/file_tool_execution.dart';
import 'package:starmd/ai/file_tools/opencode_file_mutation.dart';
import 'package:starmd/ai/file_tools/opencode_file_queries.dart';
import 'package:starmd/ai/file_tools/opencode_file_workspace.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/file_tools/workspace_file_writer.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';
import 'package:starmd/ai/session/session_tool_runtime.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold reopen examines real file effects without running any old tool',
    () async {
      const id = 'restart-session';
      const oldId = 'previous-assistant';
      final temp = await Directory.systemTemp.createTemp(
        'starmd-restart-files-',
      );
      final root = await Directory(p.join(temp.path, 'workspace')).create();
      final private = await Directory(p.join(temp.path, 'private')).create();
      final transcript = File(p.join(private.path, 'session.sqlite3'));
      final documents = DocumentStore(root, WorkspaceQueue());
      File file(String name) => File(p.join(root.path, name));

      var store = await OpenCodeSessionStore.open(transcript);
      var journal = await OpencodeTurnFileBackup.open(
        workspace: documents,
        privateDirectory: private,
      );
      SessionRunCoordinator? coordinator;
      final lifecycle = <Object>[];
      addTearDown(() async {
        await coordinator?.close();
        journal.close();
        store.close();
        await temp.delete(recursive: true);
      });

      store.create(sessionId: id, workspaceId: 'restart-fixture');
      final first = await store.prompt(
        sessionId: id,
        resume: false,
        prepare: (_) => {'text': 'continue interrupted A'},
      );
      expect(store.startExecution(id), isNotNull);
      expect(store.promote(id, includeQueued: true), 1);
      final step = store.startAssistantStep(
        sessionId: id,
        assistantMessageId: oldId,
        agent: 'build',
        model: const {'providerID': 'local', 'id': 'fixture'},
        dispatchedAt: DateTime.now(),
      );
      void startOldTool(String call, String path, {bool completeInput = true}) {
        store.recordAssistantEvent(step, SessionEventKind.toolInputStarted, {
          'id': call,
          'name': 'write',
        });
        if (!completeInput) return;
        store.recordAssistantEvent(step, SessionEventKind.toolCalled, {
          'id': call,
          'input': {'path': path, 'content': 'old proposed bytes'},
          'executed': false,
        });
      }

      final writer = WorkspaceFileWriter(documents);
      Future<void> priorWrite(
        String path,
        String output, {
        bool receipt = true,
        bool write = true,
      }) async {
        await file(path).writeAsString('before $path');
        final original = await writer.capture(path);
        final mutation = await journal.begin(
          sessionId: id,
          turnId: first.id,
          originals: {path: original},
        );
        if (!write) return;
        final bytes = utf8.encode(output);
        await documents.replaceWorkspaceBytes(
          path,
          bytes,
          createParents: false,
          existed: true,
          check: () => writer.validate(path, original),
          dispatch: () => mutation.markDispatched(path),
          applied: receipt
              ? () => mutation.recordApplied(
                  path,
                  expected: OpencodeTurnFileResult.bytes(
                    bytes,
                    identity: writer.landedIdentity(path),
                  ),
                )
              : null,
        );
        // The process can die after physical replace, before recording the
        // journal receipt or closing the assistant; neither is forged here.
      }

      startOldTool('call-done', 'settled.md');
      await priorWrite('settled.md', 'settled old bytes');
      store.recordAssistantEvent(step, SessionEventKind.toolSuccess, {
        'id': 'call-done',
        'executed': false,
        'content': [
          {'type': 'text', 'text': 'earlier durable success'},
        ],
      });
      startOldTool('call-applied', 'recorded.md');
      await priorWrite('recorded.md', 'independently recorded bytes');
      startOldTool('call-ambiguous', 'ambiguous.md');
      await priorWrite(
        'ambiguous.md',
        'disk changed without receipt',
        receipt: false,
      );
      startOldTool('call-untouched', 'untouched.md');
      await priorWrite('untouched.md', '', write: false);
      startOldTool('call-partial', 'partial.md', completeInput: false);
      await priorWrite('private-evidence.md', 'do not disclose this path');
      await store.prompt(
        sessionId: id,
        delivery: SessionDelivery.queue,
        prepare: (_) => {'text': 'fresh queued B'},
      );

      // Real private SQLite handles are closed with no execution or step
      // terminal. No old runner remains to own the durable claim or calls.
      journal.close();
      store.close();
      store = await OpenCodeSessionStore.open(transcript);
      journal = await OpencodeTurnFileBackup.open(
        workspace: documents,
        privateDirectory: private,
      );
      final permissions = SessionToolPermission(
        rules: [
          const SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
          SessionPermissionRule(
            'read',
            file('private-evidence.md').path,
            SessionPermissionEffect.deny,
          ),
        ],
      );
      SessionToolScope scope(String _) => SessionToolScope.workspace(
        canAccess: (path) =>
            p.equals(root.path, path) || p.isWithin(root.path, path),
      );
      final workspace = OpenCodeFileWorkspace(
        documents: documents,
        permissions: permissions,
        scopeFor: (call) => scope(call.sessionId),
      );
      final mutationTools = OpenCodeFileMutations(
        workspace: workspace,
        execution: FileToolExecution(store, journal),
        locks: OpenCodeFileLocks(),
      );
      final runtime = SessionToolRuntime(
        registry: SessionToolRegistry([
          ...openCodeFileQueries(workspace, sessions: store),
          ...mutationTools.tools,
        ]),
        permissions: permissions,
        accessFor: (_, _) =>
            throw StateError('File tools supply concrete paths'),
      );
      final requests = <String>[];
      final runner = OpenCodeSessionRunner(
        store,
        checkRestartFiles: (sessionId, assistantId) => mutationTools
            .restartEvidence(sessionId, assistantId, scopeForSession: scope),
        select: (sessionId) => runtime.select(
          const SessionRunnerSelection(
            agent: 'build',
            model: SessionModelRef(providerId: 'local', id: 'fixture'),
            system: [],
          ),
          sessionId: sessionId,
        ),
        stream: (request) async* {
          requests.add(
            jsonEncode([
              for (final message in request.messages) message.content,
            ]),
          );
          if (requests.length == 1) {
            // A new explicitly emitted Read is the first real post-restart
            // action. No pre-restart write is replayed or deemed successful.
            yield const SessionToolCall(
              id: 'read-after-reopen',
              name: 'read',
              input: {'path': 'recorded.md'},
            );
            yield const SessionModelFinish(reason: 'tool-calls');
            return;
          }
          yield const SessionTextStart(id: 'answer');
          yield const SessionTextEnd(id: 'answer', text: 'Done');
          yield const SessionModelFinish(reason: 'stop');
        },
      );
      coordinator = SessionRunCoordinator(
        store,
        drain: runner.drain,
        reportLifecycleFailure: (error, _) => lifecycle.add(error),
      );
      OpenCodeSessionRestart(store, coordinator).resumeSuspendedSessions();
      await coordinator.awaitIdle(id);

      expect(lifecycle, isEmpty);
      expect(requests, hasLength(3));
      expect(requests.first, contains('continue interrupted A'));
      expect(requests.first, contains('without repeating completed work'));
      expect(requests.first, contains('earlier durable success'));
      expect(requests.first, contains('Recorded effects still on disk'));
      expect(requests.first, contains('Unverified effects or later changes'));
      expect(
        requests.first,
        contains(
          'Unfinished attempts whose files still match their prior state',
        ),
      );
      expect(requests.first, isNot(contains('private-evidence.md')));
      expect(requests.take(2), everyElement(isNot(contains('fresh queued B'))));
      expect(requests[1], contains('independently recorded bytes'));
      expect(requests[2], contains('fresh queued B'));
      expect(await file('settled.md').readAsString(), 'settled old bytes');
      expect(
        await file('ambiguous.md').readAsString(),
        'disk changed without receipt',
      );
      expect(await file('untouched.md').readAsString(), 'before untouched.md');
      expect(await file('partial.md').exists(), isFalse);

      await coordinator.close();
      coordinator = null;
      store.close();
      store = await OpenCodeSessionStore.open(transcript);
      final events = store.events(id);
      expect(
        events
            .where((e) => e.kind == SessionEventKind.toolCalled)
            .map((e) => e.data['id']),
        [
          'call-done',
          'call-applied',
          'call-ambiguous',
          'call-untouched',
          'read-after-reopen',
        ],
      );
      expect(
        events
            .where((e) => e.kind == SessionEventKind.toolSuccess)
            .map((e) => e.data['id']),
        ['call-done', 'read-after-reopen'],
      );
      expect(
        events
            .where((e) => e.kind == SessionEventKind.toolFailed)
            .map((e) => e.data['id']),
        ['call-applied', 'call-ambiguous', 'call-untouched', 'call-partial'],
      );
      expect(
        store.executionSummary(id).outcome,
        SessionExecutionOutcome.succeeded,
      );
      expect(store.restartAttempts(id), 0);
      expect(store.claimedSessions(), isEmpty);
    },
  );

  // Pinned core/test/session-decline-restart.test.ts:126–199.
  test(
    'a tool declined through the permission broker is not resumed by startup',
    () async {
      const id = 'declined-restart';
      final temp = await Directory.systemTemp.createTemp(
        'starmd-declined-restart-',
      );
      final transcript = File(p.join(temp.path, 'sessions.sqlite3'));
      var store = await OpenCodeSessionStore.open(transcript);
      store.create(sessionId: id, workspaceId: 'fixture');
      final lifecycle = <Object>[];
      final permissions = SessionToolPermission();
      var requests = 0;
      var effects = 0;
      final runtime = SessionToolRuntime(
        registry: SessionToolRegistry([
          SessionToolDefinition(
            name: 'permission_probe',
            description: 'Ordinary fixture action behind user permissions.',
            parameters: const {'type': 'object', 'additionalProperties': false},
            permission: 'permission_probe',
            execute: (_) {
              effects++;
              return const SessionLocalToolResult(
                content: [
                  {'type': 'text', 'text': 'should never be called'},
                ],
              );
            },
          ),
        ]),
        permissions: permissions,
        accessFor: (_, _) => (
          scope: SessionToolScope.workspace(canAccess: (_) => true),
          resources: ['test resource'],
          targets: const [],
          save: const [],
        ),
      );
      SessionRunCoordinator createRunner() => SessionRunCoordinator(
        store,
        drain: OpenCodeSessionRunner(
          store,
          stream: (_) async* {
            requests++;
            yield const SessionToolCall(
              id: 'denied-call',
              name: 'permission_probe',
              input: {},
            );
            yield const SessionModelFinish(reason: 'tool-calls');
          },
          select: (id) => runtime.select(
            const SessionRunnerSelection(
              agent: 'build',
              model: SessionModelRef(providerId: 'local', id: 'fixture'),
              system: [],
            ),
            sessionId: id,
          ),
        ).drain,
        reportLifecycleFailure: (error, _) => lifecycle.add(error),
      );
      var coordinator = createRunner();
      addTearDown(() async {
        await coordinator.close();
        permissions.close();
        store.close();
        await temp.delete(recursive: true);
      });
      await store.prompt(
        sessionId: id,
        prepare: (_) => {'text': 'run one probe'},
      );
      final stopwatch = Stopwatch()..start();
      while (permissions.pending(id).isEmpty) {
        if (stopwatch.elapsed > const Duration(seconds: 3)) {
          fail('The permission broker never received the fixture call');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        permissions.reply(
          permissions.pending(id).single.id,
          SessionPermissionReply.reject,
        ),
        isTrue,
      );
      await coordinator.awaitIdle(id);
      expect(
        store.executionSummary(id).outcome,
        SessionExecutionOutcome.interrupted,
      );
      expect(store.claimedSessions(), isEmpty);
      expect(
        store
            .events(id)
            .singleWhere((event) => event.kind == SessionEventKind.toolFailed)
            .data['error'],
        {'type': 'aborted', 'message': 'The user declined this tool call'},
      );

      await coordinator.close();
      store.close();
      store = await OpenCodeSessionStore.open(transcript);
      coordinator = createRunner();
      OpenCodeSessionRestart(store, coordinator).resumeSuspendedSessions();
      await coordinator.awaitIdle(id);
      expect(requests, 1);
      expect(effects, 0);
      expect(
        store
            .events(id)
            .where((event) => event.kind == SessionEventKind.synthetic),
        isEmpty,
      );
      expect(lifecycle, isEmpty);
    },
  );
}
