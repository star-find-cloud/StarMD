// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/tool/plugin/subagent.ts and session/{subagent-job,subagent-completion,background-result}.ts.
import 'dart:async';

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
  SessionSubagentJob? runningJob(String sessionId) =>
      sessions.subagentLatest(sessionId, runningOnly: true);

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
        'model': {
          'type': 'string',
          'description': 'Set only when the user explicitly asks for a chat model or variant. Use the available provider/model identifier.',
        },
        'sessionID': {
          'type': 'string',
          'description': 'Omit for a new child. Use the returned ID to send a follow-up to an existing child.',
        },
      },
      'required': ['agent', 'description', 'prompt'],
      'additionalProperties': false,
    },
    outputSchema: const {
      'type': 'object',
      'properties': {
        'sessionID': {'type': 'string'},
        'status': {
          'enum': ['running', 'completed', 'error', 'cancelled'],
        },
        'output': {'type': 'string'},
      },
      'required': ['sessionID', 'status', 'output'],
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
    final override = requested == null || requested.isEmpty
        ? null
        : resolveModel?.call(requested);
    if (requested != null && requested.isNotEmpty && override == null) {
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
      final previous = child == null ? null : sessions.subagentLatest(child);
      final model =
          override ??
          (previous?.agent == agent.id ? previous?.model : agent.model) ??
          previous?.model;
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
        'failed' => 'error',
        _ => job.state,
      };
      if (state == 'running') {
        call.progress({'sessionID': job.childId, 'status': state});
        if (job.joined && coordinator.isActive(job.childId)) {
          coordinator.wake(job.childId, promotable: SessionPromotable.steer);
        } else if (job.state == 'queued' &&
            sessions.subagentNext(job.childId)?.id == job.id &&
            !_workers.containsKey(job.childId)) {
          // Persist the running period before returning its ID. A caller
          // can steer it even if its first executor has not started.
          sessions.admitSubagent(job);
        }
        _start(job.childId);
      }
      final output = state == 'running'
          ? 'The subagent is working in the background (sessionID: ${job.childId}). '
                'A background result arrives when the child is idle. Do not wait, '
                'poll, or duplicate its work. Send follow-up instructions with this sessionID.'
          : 'Subagent session ${job.childId} is $state.';
      return SessionLocalToolResult(
        content: [
          {'type': 'text', 'text': output},
        ],
        output: (
          value: {'sessionID': job.childId, 'status': state, 'output': output},
        ),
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
  void resumeJobs(
    OpenCodeSessionRestart restart, {
    bool Function(String sessionId)? canResume,
  }) {
    final children = sessions.pendingSubagents().where(
      (id) => canResume?.call(id) ?? true,
    );
    final prepared = <String>{}, exhausted = <String>{};
    restart.resumeSuspendedSessions(
      isJobOwned: (id) =>
          sessions.subagentParent(id) != null || canResume?.call(id) == false,
      prepareJobs: (sweep) {
        for (final child in children) {
          final job = sessions.subagentNext(child);
          if (job == null || job.state != 'running') continue;
          final claim = sessions.executionSummary(child).claimedMs;
          final prompting = sessions.subagentPendingPrompt(child);
          if (claim == null &&
              !coordinator.isActive(child) &&
              prompting == null &&
              sessions.subagentPromptDelivered(job)) {
            // Deliver the already-settled result before a suspended parent
            // makes its first resumed model request.
            _completeJob(job, wake: false);
          } else {
            final result = sweep.prepareChild(
              child,
              promptId: prompting ?? job.id,
            );
            switch (result) {
              case SessionRestartDisposition.prepared:
                prepared.add(child);
              case SessionRestartDisposition.exhausted:
                exhausted.add(child);
              case SessionRestartDisposition.skipped:
                break;
            }
          }
        }
      },
    );
    for (final child in sessions.pendingSubagents()) {
      if (!exhausted.contains(child) && canResume?.call(child) != false) {
        _start(child, resumeClaim: prepared.contains(child) ? restart : null);
      }
    }
  }

  /// A user stop applies to the whole delegated subtree.
  Future<void> stopTree(String sessionId) async {
    final child = sessions.subagentParent(sessionId) != null;
    final active = coordinator.isActive(sessionId);
    coordinator.interrupt(sessionId);
    if (child && !active) sessions.cancelParkedSubagent(sessionId);
    await sessions.stopSubagentTree(sessionId, includeSelf: !child);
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
      if (!delivered ||
          execution.claimedMs != null ||
          sessions.subagentPendingPrompt(childId) != null) {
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
      await coordinator.awaitIdle(childId);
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
    final body = _resultBody(job, succeeded);
    if (sessions.completeSubagent(job, succeeded: succeeded, body: body) &&
        wake &&
        sessions.stagedBoundary(job.parentId) == null) {
      coordinator.wake(job.parentId, promotable: SessionPromotable.steer);
    }
  }

  String _resultBody(SessionSubagentJob job, bool succeeded) {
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

    final terminal = succeeded
        ? null
        : sessions
              .events(job.childId)
              .where(
                (event) =>
                    event.kind == SessionEventKind.executionFailed ||
                    event.kind == SessionEventKind.executionInterrupted,
              )
              .lastOrNull;
    final message = (terminal?.data['error'] as Map?)?['message'];
    return !succeeded
        ? message is String
              ? message
              : 'Subagent stopped or failed.'
        : text.isEmpty
        ? 'Subagent completed without a text response.'
        : text;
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
