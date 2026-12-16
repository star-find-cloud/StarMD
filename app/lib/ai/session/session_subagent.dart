// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/tool/plugin/subagent.ts and session/{subagent-job,subagent-completion,background-result}.ts.
import 'dart:async';
import 'dart:convert';

import '../../core/errors/app_error.dart';
import 'session_runner.dart';
import 'session_store.dart';
import 'session_tool_permission.dart';
import 'session_tool_registry.dart';
import 'session_tool_runtime.dart';

typedef SessionSubagentProfile = ({String id, String? model});

/// Application-local, workspace-scoped delegated sessions. No processes,
/// external services or additional file authority are supplied by this adapter.
final class OpenCodeSubagents {
  OpenCodeSubagents({
    required this.sessions,
    required this.coordinator,
    required this.permissions,
    required this.scopeForSession,
    required this.profiles,
    required this.reportFailure,
    this.resolveModel,
    this.maxDepth = 1,
  }) {
    if (maxDepth < 0) throw ArgumentError.value(maxDepth, 'maxDepth');
    permissions.bindSubagentTree(
      parentOf: sessions.subagentParent,
      scopeOf: scopeForSession,
    );
  }

  final OpenCodeSessionStore sessions;
  final SessionRunCoordinator coordinator;
  final SessionToolPermission permissions;
  final SessionToolScope Function(String) scopeForSession;
  final Map<String, SessionSubagentProfile> profiles;
  final void Function(Object, StackTrace) reportFailure;
  final String? Function(String model)? resolveModel;
  final int maxDepth;
  final _workers = <String, Future<void>>{};
  bool _closing = false;

  /// Only app-configured child profiles can be selected. The ordinary runner
  /// uses the active job's profile and model; the tool cannot bind transports.
  SessionSubagentJob? runningJob(String sessionId) {
    final job = sessions.subagentNext(sessionId);
    return job?.state == 'running' ? job : null;
  }

  SessionToolDefinition get tool => SessionToolDefinition(
    name: 'subagent',
    permission: 'subagent',
    handlesPermission: true,
    description:
        'Delegate a workspace task to a child session. It runs in the background '
        'and sends the parent a result. Use sessionID only for a follow-up to '
        'your own child. Do not poll or duplicate its work. Available agents: '
        '${profiles.keys.join(', ')}.',
    parameters: const {
      'type': 'object',
      'properties': {
        'agent': {'type': 'string', 'minLength': 1},
        'description': {'type': 'string', 'minLength': 1},
        'prompt': {'type': 'string', 'minLength': 1},
        'model': {'type': 'string'},
        'sessionID': {'type': 'string'},
      },
      'required': ['agent', 'description', 'prompt'],
      'additionalProperties': false,
    },
    outputSchema: const {
      'type': 'object',
      'properties': {
        'sessionID': {'type': 'string'},
        'status': {
          'enum': ['running', 'completed', 'failed', 'cancelled'],
        },
      },
      'required': ['sessionID', 'status'],
    },
    execute: _execute,
  );

  Future<SessionLocalToolResult> _execute(SessionToolInvocation call) async {
    final input = call.call.recordInput;
    final agent = profiles[input['agent']];
    if (agent == null) return _failure('Choose an available subagent.');
    if (sessions.subagentDepth(call.sessionId) >= maxDepth) {
      return _failure('Subagent depth limit reached.');
    }
    final rawChild = input['sessionID'] as String?;
    final child = rawChild == '' ? null : rawChild;
    if (child != null && sessions.subagentParent(child) != call.sessionId) {
      return _failure('This is not a child of the current session.');
    }
    final requested = input['model'] as String?;
    final model = requested == null || requested.isEmpty
        ? agent.model
        : resolveModel?.call(requested);
    if (requested != null && requested.isNotEmpty && model == null) {
      return _failure('Choose a supported chat model or omit the override.');
    }

    try {
      final grant = await permissions.authorize(
        SessionToolPermissionRequest(
          sessionId: call.sessionId,
          messageId: call.assistantMessageId,
          callId: call.call.id,
          action: 'subagent',
          resources: [agent.id],
          scope: scopeForSession(call.sessionId),
          save: [agent.id],
        ),
        whenCancelled: () => call.cancellation.stopSignal,
        check: call.cancellation.check,
      );
      grant.checkBeforeDispatch();
      if (_closing) return _failure('Subagent service is closing.');
      final job = sessions.enqueueSubagent(
        parentId: call.sessionId,
        assistantId: call.assistantMessageId,
        invocationId: call.call.id,
        childId: child,
        maxDepth: maxDepth,
        agent: agent.id,
        description: input['description'] as String,
        prompt: input['prompt'] as String,
        model: model,
      );
      final state = switch (job.state) {
        'queued' || 'running' => 'running',
        _ => job.state,
      };
      if (state == 'running') {
        call.progress({'sessionID': job.childId, 'status': state});
        _start(job.childId);
      }
      return SessionLocalToolResult(
        output: (value: {'sessionID': job.childId, 'status': state}),
        metadata: {'sessionID': job.childId, 'status': state},
      );
    } on SessionToolPermissionFailure catch (failure) {
      return SessionToolRuntime.permissionFailure(failure);
    } on AppError catch (failure) {
      return _failure(
        failure.code == AppErrorCode.storageFailed
            ? 'Could not record the subagent.'
            : 'The parent turn no longer owns this delegation.',
      );
    }
  }

  static SessionLocalToolResult _failure(String message) =>
      SessionLocalToolResult(
        error: {'type': 'subagent.failed', 'message': message},
      );

  /// Called only after the app has established that the previous owner exited.
  /// Parent and child use the same workspace lease/restart service.
  void resumeJobs(OpenCodeSessionRestart restart) {
    final children = sessions.pendingSubagents();
    final prepared = <String>{};
    restart.resumeSuspendedSessions(
      isJobOwned: (id) => sessions.subagentParent(id) != null,
      prepareJobs: (sweep) {
        for (final child in children) {
          final job = sessions.subagentNext(child);
          if (job == null || job.state != 'running') continue;
          final claim = sessions.executionSummary(child).claimedMs;
          if (claim == null &&
              !coordinator.isActive(child) &&
              sessions.subagentPromptDelivered(job)) {
            // Deliver the already-settled result before a suspended parent
            // makes its first resumed model request.
            _completeJob(job, wake: false);
          } else if (claim != null &&
              sweep.prepareChild(child) == SessionRestartDisposition.prepared) {
            prepared.add(child);
          }
        }
      },
    );
    for (final child in sessions.pendingSubagents()) {
      _start(child, resumeClaim: prepared.contains(child) ? restart : null);
    }
  }

  /// A user stop applies to the whole delegated subtree.
  Future<void> stopTree(String sessionId) async {
    coordinator.interrupt(sessionId);
    await sessions.stopSubagentTree(sessionId);
    await coordinator.awaitIdle(sessionId);
  }

  void _start(String childId, {OpenCodeSessionRestart? resumeClaim}) {
    if (_closing || _workers.containsKey(childId)) return;
    final work = Future<void>(() => _drain(childId, resumeClaim: resumeClaim))
        .catchError((Object error, StackTrace trace) {
          reportFailure(error, trace);
        })
        .whenComplete(() {
          _workers.remove(childId);
        });
    _workers[childId] = work;
  }

  Future<void> _drain(
    String childId, {
    required OpenCodeSessionRestart? resumeClaim,
  }) async {
    while (!_closing) {
      final job = sessions.subagentNext(childId);
      if (job == null) return;
      final delivered = sessions.subagentPromptDelivered(job);
      if (job.state == 'queued' && !sessions.admitSubagent(job)) continue;
      final execution = sessions.executionSummary(childId);
      // A child may have settled before the parent notification was recorded.
      // Read that terminal result rather than executing its prompt anew.
      if (!delivered || execution.claimedMs != null) {
        try {
          if (resumeClaim?.resumePreparedChild(childId) == true) {
            await coordinator.awaitIdle(childId);
          } else if (execution.claimedMs == null) {
            await coordinator.run(childId);
          } else if (coordinator.isActive(childId)) {
            await coordinator.awaitIdle(childId);
          } else {
            // A durable claim alone is not authorization to take it over.
            return;
          }
        } on SessionRunInterrupted catch (error) {
          if (error.reason == SessionInterruptionReason.shutdown) return;
        } catch (error, trace) {
          if (sessions.executionSummary(childId).claimedMs != null) {
            reportFailure(error, trace);
            return;
          }
        }
      }
      if (_closing || sessions.executionSummary(childId).claimedMs != null) {
        return;
      }
      _completeJob(job);
    }
  }

  void _completeJob(SessionSubagentJob job, {bool wake = true}) {
    final succeeded =
        sessions.executionSummary(job.childId).outcome ==
        SessionExecutionOutcome.succeeded;
    final notification = _result(job, succeeded);
    if (sessions.completeSubagent(
          job,
          succeeded: succeeded,
          text: notification,
        ) &&
        wake &&
        sessions.stagedBoundary(job.parentId) == null) {
      coordinator.wake(job.parentId, promotable: SessionPromotable.steer);
    }
  }

  String _result(SessionSubagentJob job, bool succeeded) {
    final conversation = sessions.messages(job.childId);
    final start = conversation.indexWhere((m) => m.id == job.id);
    final after = start < 0
        ? const <SessionMessage>[]
        : conversation.skip(start + 1);
    final latest = after
        .where((m) => m.kind == SessionMessageKind.assistant)
        .lastOrNull;
    final parts = latest?.payload['content'] as List?;
    final text = [
      for (final part in parts ?? const [])
        if (part is Map && part['type'] == 'text' && part['text'] is String)
          part['text'] as String,
    ].where((value) => value.isNotEmpty).join('\n\n');

    final state = succeeded ? 'completed' : 'error';
    final body = !succeeded
        ? 'Subagent stopped or failed.'
        : text.isEmpty
        ? 'Subagent completed without a text response.'
        : text;
    return '<background-result kind="subagent" sessionID=${jsonEncode(job.childId)} '
        'state="$state" description=${jsonEncode(job.description)}>\n'
        '$body\n</background-result>';
  }

  /// Do not treat a host shutdown like user cancellation of durable work.
  /// The owner closes its coordinator before waiting for this service.
  Future<void> close() async {
    _closing = true;
    await Future.wait(_workers.values.toList());
  }

  Future<void> awaitIdle(String sessionId) async {
    while (true) {
      final active = _workers[sessionId];
      if (active == null) return;
      await active;
    }
  }
}
