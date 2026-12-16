import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold child continuation delivers only its accepted original input first',
    () async {
      const parent = 'cold-child-parent';
      final temp = await Directory.systemTemp.createTemp(
        'starmd-child-startup-',
      );
      final database = File('${temp.path}/session.sqlite3');
      var store = await OpenCodeSessionStore.open(database);
      SessionRunCoordinator? coordinator;
      addTearDown(() async {
        await coordinator?.close();
        store.close();
        await temp.delete(recursive: true);
      });
      store.create(sessionId: parent, workspaceId: 'fixture');
      await store.prompt(
        sessionId: parent,
        resume: false,
        prepare: (_) => {'text': 'delegate this one task'},
      );
      store.promote(parent, includeQueued: true);
      SessionAssistantStep startAssistant(String sessionId, String messageId) =>
          store.startAssistantStep(
            sessionId: sessionId,
            assistantMessageId: messageId,
            agent: 'build',
            model: const {'providerID': 'local', 'id': 'fixture'},
            dispatchedAt: DateTime.now(),
          );
      final parentStep = startAssistant(parent, 'parent-assistant');
      final job = store.enqueueSubagent(
        parentId: parent,
        assistantId: parentStep.assistantMessageId,
        invocationId: 'accepted-delegation',
        maxDepth: 1,
        agent: 'writer',
        description: 'Delegated task',
        prompt: 'the original accepted child prompt',
      );
      final id = job.childId;
      final unrelated = await store.prompt(
        sessionId: id,
        resume: false,
        delivery: SessionDelivery.queue,
        prepare: (_) => {'text': 'unrelated pending queue head'},
      );
      expect(store.admitSubagent(job), isTrue);
      expect(store.startExecution(id), isNotNull);
      expect(store.inbox(id).map((entry) => entry.id), [unrelated.id, job.id]);
      // Persist an interrupted tool in the old transcript. Its input is not
      // a dispatch request to the new owner, even when no terminal was written.
      final interrupted = startAssistant(id, 'old-unfinished-assistant');
      store.recordAssistantEvent(
        interrupted,
        SessionEventKind.toolInputStarted,
        {'id': 'stale-write', 'name': 'write'},
      );
      store.recordAssistantEvent(interrupted, SessionEventKind.toolCalled, {
        'id': 'stale-write',
        'input': {'path': 'note.md', 'content': 'never re-run'},
        'executed': false,
      });
      store.close();
      store = await OpenCodeSessionStore.open(database);

      var effects = 0;
      final requests = <String>[];
      final inspected = <(String, String)>[];
      final lifecycleErrors = <Object>[];
      final runner = OpenCodeSessionRunner(
        store,
        stream: (request) async* {
          requests.add(
            jsonEncode([
              for (final message in request.messages) message.content,
            ]),
          );
          yield const SessionTextStart(id: 'reply');
          yield const SessionTextEnd(id: 'reply', text: 'Fixture replied');
          yield const SessionModelFinish(reason: 'stop');
        },
        select: (_) => const SessionRunnerSelection(
          agent: 'build',
          model: SessionModelRef(providerId: 'local', id: 'fixture'),
          system: [],
        ),
        checkRestartFiles: (sessionId, assistantId) {
          inspected.add((sessionId, assistantId));
          return (
            confirmed: const <String>[],
            unchanged: const <String>[],
            ambiguous: const ['possibly-written.md'],
          );
        },
        executeTool: (_) {
          effects++;
          return const SessionLocalToolResult(
            content: [
              {'type': 'text', 'text': 'unexpected replay'},
            ],
          );
        },
      );
      coordinator = SessionRunCoordinator(
        store,
        drain: runner.drain,
        reportLifecycleFailure: (error, _) => lifecycleErrors.add(error),
      );
      final recovery = OpenCodeSessionRestart(store, coordinator);
      recovery.resumeSuspendedSessions(
        isJobOwned: (sessionId) => sessionId == id,
        prepareJobs: (startup) {
          expect(
            startup.prepareChild(id, promptId: job.id),
            SessionRestartDisposition.prepared,
          );
          // Accounting did not publish InboxDelivered under an old or absent
          // claim. The newly scheduled execution will own this transition.
          expect(store.inbox(id).map((entry) => entry.id), [
            unrelated.id,
            job.id,
          ]);
        },
      );
      expect(recovery.resumePreparedChild(id), isTrue);
      await coordinator.awaitIdle(id);
      expect(lifecycleErrors, isEmpty);
      expect(requests, hasLength(2));
      expect(requests.first, contains('the original accepted child prompt'));
      expect(requests.first, isNot(contains('unrelated pending queue head')));
      expect(requests.first, contains('possibly-written.md'));
      expect(inspected, [(id, 'old-unfinished-assistant')]);
      expect(requests[1], contains('unrelated pending queue head'));
      expect(effects, 0);
      final events = store.events(id);
      expect(
        events
            .where((event) => event.kind == SessionEventKind.inboxDelivered)
            .map((event) => event.data['inboxID']),
        [job.id, unrelated.id],
      );
      expect(
        events
            .singleWhere((event) => event.kind == SessionEventKind.toolFailed)
            .data['id'],
        'stale-write',
      );
      expect(
        events.where((event) => event.kind == SessionEventKind.toolSuccess),
        isEmpty,
      );
      expect(store.claimedSessions(), isEmpty);
    },
  );
}
