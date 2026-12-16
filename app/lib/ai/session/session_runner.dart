// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/runner/{index,llm,step,publish-stream-event}.ts.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../core/errors/app_error.dart';
import 'session_compaction.dart';
import 'session_model_protocol.dart';
import 'session_native_compaction_codec.dart';
import 'session_prompt_defaults.dart';
import 'session_store.dart';

export 'session_compaction.dart';
export 'session_model_protocol.dart';

part 'session_runner_context.dart';
part 'session_runner_publisher.dart';
part 'session_runner_restart.dart';
part 'session_runner_retry.dart';
part 'session_runner_step.dart';

final class SessionRunnerSelection {
  const SessionRunnerSelection({
    required this.agent,
    required this.model,
    this.tools = const [],
    this.executeTool,
    this.system,
    this.steps,
    this.effort,
    this.outputTokens,
    this.compaction,
  });

  final String agent;
  final SessionModelRef model;
  final List<SessionModelTool> tools;

  /// The execution snapshot matching the advertised definitions for this step.
  final SessionToolExecutor? executeTool;
  final List<SessionModelMessage>? system;
  final int? steps, outputTokens;
  final String? effort;
  final SessionCompactionSettings? compaction;
}

/// Stop signal and optional verified hard-close path for one local call.
final class SessionToolCancellation {
  SessionToolCancellation._();
  final _cancelled = Completer<void>();
  final _quiescent = Completer<void>();
  FutureOr<void> Function()? _hardCancel;
  Timer? _grace;
  bool _cooperative = false;
  bool _forceRequested = false;

  bool get cancelled => _cancelled.isCompleted;

  /// Observe a stop while waiting for app permission. No tool I/O has started,
  /// so this wait must not request a grace period for the later operation.
  Future<void> get stopSignal => _cancelled.future;

  /// Obtain this signal to participate in graceful user stop. This does not
  /// extend the grace window for teardown or an interrupted sibling.
  Future<void> get whenCancelled {
    _cooperative = true;
    return _cancelled.future;
  }

  void check() {
    if (cancelled) throw const _LocalToolCancelled();
  }

  /// Install before starting I/O. Completion must prove all owned effects
  /// have ceased and the original handler cannot start any more, even if its
  /// Future has not completed. Returning early from a close request is not
  /// proof. If this throws or is absent, only handler completion can settle.
  void registerHardCancel(FutureOr<void> Function() closeAndWait) {
    if (_hardCancel != null) {
      throw StateError('A hard-close handler is already registered');
    }
    _hardCancel = closeAndWait;
    if (_forceRequested) unawaited(_confirmQuiescence(closeAndWait));
  }

  void _cancel({required bool graceful}) {
    if (!cancelled) _cancelled.complete();
    if (_forceRequested) return;
    if (!graceful || !_cooperative) {
      _force();
    } else {
      // OpenCode step.ts COOPERATIVE_STOP, not the model-retry delay.
      _grace ??= Timer(const Duration(seconds: 5), _force);
    }
  }

  void _force() {
    if (_forceRequested) return;
    _forceRequested = true;
    _grace?.cancel();
    if (_hardCancel case final close?) unawaited(_confirmQuiescence(close));
  }

  Future<void> _confirmQuiescence(FutureOr<void> Function() close) async {
    try {
      await close();
    } catch (_) {
      // A failed close does not prove quiescence. Still await the handler.
      return;
    }
    _quiescent.complete();
  }

  void _finish() => _grace?.cancel();
}

final class _LocalToolCancelled implements Exception {
  const _LocalToolCancelled();
}

/// A user's explicit decline with no correction to give back to the model.
final class SessionToolDeclined implements Exception {
  const SessionToolDeclined();
}

/// A permission wait received a stop signal before an answer was settled.
final class SessionToolPermissionCancelled implements Exception {
  const SessionToolPermissionCancelled();
}

/// The authorization scope closed, not a user's reply to this question.
final class SessionToolPermissionClosed implements Exception {
  const SessionToolPermissionClosed(this.message);

  final String message;
}

/// The workspace replaced its tool services and the next selection is ready.
final class SessionToolWorkspaceReloaded implements Exception {
  const SessionToolWorkspaceReloaded(this.message);

  final String message;
}

/// An adapter violated its own registration (not invalid model arguments).
final class SessionToolAdapterDefect implements Exception {
  const SessionToolAdapterDefect();
}

/// Scoped to one local tool invocation, not the whole provider response.
/// Returning certifies all owned I/O has ended. See
/// [SessionToolCancellation.registerHardCancel] for an independent close path.
typedef SessionToolInvocation = ({
  String sessionId,
  String assistantMessageId,
  SessionToolCall call,
  SessionToolCancellation cancellation,
  void Function(Map<String, Object?>) progress,
});

final class SessionLocalToolResult {
  const SessionLocalToolResult({
    this.content = const [],
    this.output,
    this.error,
    this.metadata,
  });
  final List<Map<String, Object?>> content;

  /// Structured tool output before normalization; a present record may hold
  /// an explicit JSON null without implying omitted output.
  final ({Object? value})? output;
  final Map<String, Object?>? error, metadata;
}

typedef SessionToolExecutor = FutureOr<SessionLocalToolResult> Function(
  SessionToolInvocation invocation,
);

typedef SessionRunnerLiveDelta = ({
  String sessionId,
  String assistantMessageId,
  String kind,
  String? callId,
  int ordinal,
  String text,
});

/// A drain for [SessionRunCoordinator], not a second owner of session runs.
/// All requests and actual tool execution are injected from the chosen
/// model and registry. Durable transcript writes go through the session store.
final class OpenCodeSessionRunner {
  OpenCodeSessionRunner(
    this._store, {
    required this._stream,
    required this._select,
    this._executeTool,
    this._retryWait,
    this._clock = DateTime.now,
    double Function()? retryRandom,
    this._onLiveDelta,
    this._checkRestartFiles,
    this._nativeCompaction,
    this._resolveCompactionModel,
  }) : _retryRandom = retryRandom ?? Random().nextDouble;

  final OpenCodeSessionStore _store;
  final SessionModelStream _stream;
  final FutureOr<SessionRunnerSelection> Function(String) _select;
  final SessionToolExecutor? _executeTool;
  final Future<void> Function(Duration)? _retryWait;
  final DateTime Function() _clock;
  final double Function() _retryRandom;
  final void Function(SessionRunnerLiveDelta)? _onLiveDelta;
  final SessionRestartFileCheck? _checkRestartFiles;
  final SessionNativeCompactor? _nativeCompaction;
  final SessionResolveCompactionModel? _resolveCompactionModel;
  final _heldCompactions = <String, _HeldCompaction>{};
  final _liveText = <(String, String), String>{};

  /// Text of the open part only, separate from its durable projection.
  String? liveText(String sessionId, String messageId) =>
      _liveText[(sessionId, messageId)];

  Future<void> drain(SessionDrainContext context) async {
    final id = context.execution.sessionId;
    final cancellation = context.cancellation;
    final mayQueue = context.promotable == SessionPromotable.input;
    if (!context.continued &&
        !context.force &&
        !_eligible(id, mayQueue) &&
        _store.pendingCompaction(id, includeQueued: true) == null) {
      return;
    }
    _store.settleInterruptedCompactions(id);
    _settleOrphanedCalls(id);
    if (context.continued && _store.restartAttempts(id) > 0) {
      await _reportRestartFiles(id, cancellation);
    }
    var continuing = context.continued;
    var forced = context.force;
    var entering = true;
    var stepNumber = 1;
    while (true) {
      cancellation.check();
      final pending = _store.inbox(id);
      final steered = pending.any(
        (entry) => entry.delivery == SessionDelivery.steer,
      );
      final queuedControlAllowed = !continuing || entering;
      final hadControl =
          _store.pendingCompaction(id, includeQueued: queuedControlAllowed) !=
          null;
      if (!continuing &&
          !forced &&
          !steered &&
          !hadControl &&
          (!mayQueue || pending.isEmpty)) {
        return;
      }
      if (!continuing && !steered) {
        entering = true;
        stepNumber = 1;
      }
      // The branch chosen before preparation owns the reach for this step.
      // Re-plan delivery after preparation, but a cancelled steer must not
      // turn this in-progress boundary into a fresh queued turn (llm.ts).
      final selection = await _select(id);
      cancellation.check();
      if (_store.pendingCompaction(id, includeQueued: queuedControlAllowed)
          case final inputId?) {
        await _compactSession(
          sessionId: id,
          selection: selection,
          cancellation: cancellation,
          trigger: SessionCompactionTrigger.manual,
          inputId: inputId,
        );
        if (!continuing) forced = false;
        continue;
      }
      if (hadControl && !continuing && !forced && !_eligible(id, mayQueue)) {
        return;
      }
      final promoted = _store.promote(
        id,
        includeQueued: mayQueue && entering && !continuing,
      );
      if (promoted > 0) stepNumber = 1;
      continuing = await _runStep(context, selection, stepNumber);
      stepNumber++;
      forced = false;
      entering = false;
    }
  }

  bool _eligible(String id, bool includeQueued) => _store
      .inbox(id)
      .any((entry) => includeQueued || entry.delivery == SessionDelivery.steer);

  Future<bool> _runStep(
    SessionDrainContext context,
    SessionRunnerSelection first,
    int stepNumber,
  ) async {
    final sessionId = context.execution.sessionId;
    final cancellation = context.cancellation;
    var assistantId = _newMessageId();
    final retry = _SessionRetry(_clock, _retryRandom);
    var selected = first;
    var triedOverflow = false;
    while (true) {
      cancellation.check();
      if (selected.compaction != null) {
        final auto = await _compactSession(
          sessionId: sessionId,
          selection: selected,
          cancellation: cancellation,
          trigger: SessionCompactionTrigger.auto,
        );
        if (auto.status == SessionCompactionStatus.failed) {
          throw SessionRunFailure(auto.error!);
        }
        if (auto.status == SessionCompactionStatus.completed) {
          assistantId = _newMessageId();
          selected = await _select(sessionId);
          continue;
        }
      }
      _precomputeSession(sessionId, selected);
      final disabled = selected.steps != null && stepNumber >= selected.steps!;
      final messages = [
        ...(selected.system ??
            [
              _textMessage(
                'system',
                openCodeSystemPrompt(selected.tools.map((tool) => tool.name)),
              ),
            ]),
        ..._lowerHistory(_store.messages(sessionId), selected.model),
        if (disabled) _textMessage('assistant', _maxStepsPrompt),
      ];
      final attempt = _StepAttempt(
        this,
        selected.executeTool ?? _executeTool,
        SessionRunnerRequest(
          sessionId: sessionId,
          assistantMessageId: assistantId,
          agent: selected.agent,
          model: selected.model,
          messages: List.unmodifiable(messages),
          tools: List.unmodifiable(selected.tools),
          cancellation: cancellation,
          toolsDisabled: disabled,
          effort: selected.effort,
          outputTokens: selected.outputTokens,
        ),
      );
      final result = await attempt.run(
        retry,
        recoverOverflow: triedOverflow || selected.compaction == null
            ? null
            : (cause) async {
                triedOverflow = true;
                final compacted = await _compactSession(
                  sessionId: sessionId,
                  selection: selected,
                  cancellation: cancellation,
                  trigger: SessionCompactionTrigger.overflow,
                  overflowCause: cause,
                );
                return compacted.status == SessionCompactionStatus.completed;
              },
      );
      switch (result) {
        case _StepComplete(:final continueTurn):
          if (!continueTurn) _precomputeSession(sessionId, selected);
          return continueTurn;
        case _StepCompacted():
          assistantId = _newMessageId();
        case _StepLength(:final continueTurn):
          final recent = _store
              .messages(sessionId)
              .reversed
              .where(
                (message) =>
                    message.kind == SessionMessageKind.user ||
                    message.kind == SessionMessageKind.assistant,
              )
              .take(3)
              .toList();
          if (recent.length == 3 &&
              recent.every(
                (message) =>
                    message.kind == SessionMessageKind.assistant &&
                    message.payload['finish'] == 'length',
              )) {
            throw SessionRunFailure(const {
              'type': 'output-limit',
              'message': 'Response still truncated after two output token limit continuations',
            });
          }
          if (continueTurn) return true;
          _store.recordSynthetic(sessionId, _continueAfterOutputLimit);
          assistantId = _newMessageId();
        case _StepRetry(:final decision, :final error, :final freshAssistant):
          final at =
              _clock().millisecondsSinceEpoch + decision.delay.inMilliseconds;
          attempt.writer.record(SessionEventKind.retryScheduled, {
            'attempt': decision.attempt,
            'at': at,
            'error': error,
          });
          try {
            final remaining = max(0, at - _clock().millisecondsSinceEpoch);
            await _waitForRetry(
              Duration(milliseconds: remaining),
              cancellation,
            );
          } on SessionRunInterrupted catch (error) {
            if (!freshAssistant &&
                error.reason != SessionInterruptionReason.shutdown) {
              attempt.writer.failStep(_stepInterrupted);
            }
            rethrow;
          }
          if (freshAssistant) assistantId = _newMessageId();
      }
      selected = await _select(sessionId);
    }
  }

  Future<void> _waitForRetry(
    Duration delay,
    SessionRunCancellation cancellation,
  ) async {
    cancellation.check();
    if (_retryWait case final wait?) {
      await Future.any<void>([
        wait(delay),
        cancellation.whenInterrupted.then((_) {}),
      ]);
    } else {
      final ready = Completer<void>();
      final timer = Timer(delay, ready.complete);
      final stop = Stream.fromFuture(cancellation.whenInterrupted).listen((_) {
        timer.cancel();
        if (!ready.isCompleted) ready.complete();
      });
      try {
        await ready.future;
      } finally {
        timer.cancel();
        await stop.cancel();
      }
    }
    cancellation.check();
  }

  // llm.ts settleStaleToolCalls. Close persisted unfinished parts without
  // executing them. A restart job sweep and file-side recovery are separate.
  void _settleOrphanedCalls(String sessionId) {
    final incomplete = _store
        .messages(sessionId)
        .where(
          (message) =>
              message.kind == SessionMessageKind.assistant &&
              (message.payload['time'] as Map)['completed'] == null,
        );
    if (incomplete.isEmpty) return;
    final starts = {
      for (final event in _store.events(sessionId))
        if (event.kind == SessionEventKind.stepStarted)
          event.data['assistantMessageID']: event.sequence,
    };
    for (final message in incomplete) {
      final started = starts[message.id];
      if (started == null) continue;
      final step = (
        sessionId: sessionId,
        assistantMessageId: message.id,
        startedSequence: started,
      );
      for (final part
          in (message.payload['content'] as List)
              .cast<Map<String, Object?>>()) {
        if (part['type'] != 'tool') continue;
        final state = part['state'] as Map;
        final status = state['status'];
        if (status != 'running' && status != 'streaming') continue;
        final metadata = status == 'running' ? state['metadata'] as Map? : null;
        final child = part['name'] == 'subagent'
            ? (metadata?['sessionID'])
            : null;
        _store.recordAssistantEvent(step, SessionEventKind.toolFailed, {
          'id': part['id'],
          'executed': part['executed'] == true,
          'error': {
            'type': 'aborted',
            'message':
                "Tool execution interrupted: ${part['name']}${child is String ? ' (sessionID: $child)' : ''}",
          },
          if (metadata != null && metadata.isNotEmpty) 'metadata': metadata,
        });
      }
      _store.recordAssistantEvent(step, SessionEventKind.stepFailed, {
        'error': _stepInterrupted,
      });
    }
  }

  static String _newMessageId() {
    final random = Random.secure();
    final suffix = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return 'msg_$suffix';
  }
}

const _continueAfterOutputLimit =
    'Your last response hit the output token limit (stop reason: length). '
    'Do not apologize, recap, or repeat yourself. Break the remaining work into smaller pieces.';

const _maxStepsPrompt = '''
CRITICAL - MAXIMUM STEPS REACHED

The maximum number of steps allowed for this task has been reached. Tools are disabled until next user input. Respond with text only.

STRICT REQUIREMENTS:
1. Do NOT make any tool calls (no reads, writes, edits, searches, or any other tools)
2. MUST provide a text response summarizing work done so far
3. This constraint overrides ALL other instructions, including any user requests for edits or tool use

Response must include:
- Statement that maximum steps for this agent have been reached
- Summary of what has been accomplished so far
- List of any remaining tasks that were not completed
- Recommendations for what should be done next

Any attempt to use tools is a critical violation. Respond with text ONLY.''';
