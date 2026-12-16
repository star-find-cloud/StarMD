// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/run-coordinator.ts:63–208 and execution.ts:152–236.
part of 'session_store.dart';

/// How far the runner may reach into pending input at a drain boundary.
enum SessionPromotable { steer, input }

/// Cancellation is cooperative in Dart. The handler must stop its I/O and
/// wait for its own finalizers before returning. The coordinator never races
/// the handler's Future against this cancellation signal.
final class SessionRunCancellation {
  SessionRunCancellation._();

  final _signal = Completer<SessionInterruptionReason>();
  SessionInterruptionReason? _reason;

  SessionInterruptionReason? get reason => _reason;
  Future<SessionInterruptionReason> get whenInterrupted => _signal.future;

  void check() {
    if (_reason case final reason?) throw SessionRunInterrupted(reason);
  }

  void _interrupt(SessionInterruptionReason reason) {
    _reason = reason;
    _signal.complete(reason);
  }
}

/// The interruption observed by a waiter for the stopped busy period.
final class SessionRunInterrupted extends AppError {
  const SessionRunInterrupted(this.reason)
    : super(AppErrorCode.operationCancelled);

  final SessionInterruptionReason reason;
}

/// A runner-owned, structured failure suitable for the durable transcript.
final class SessionRunFailure implements Exception {
  SessionRunFailure(Map<String, Object?> error)
    : error = Map.unmodifiable(error);

  final Map<String, Object?> error;
}

typedef SessionDrain = FutureOr<void> Function(SessionDrainContext context);

typedef SessionDrainContext = ({
  SessionExecution execution,
  bool force,
  SessionPromotable promotable,
  bool continued,
  SessionRunCancellation cancellation,
});

typedef SessionRunTerminal = ({
  SessionExecutionOutcome outcome,
  SessionInterruptionReason? reason,
  Map<String, Object?>? error,
});

typedef _RunExit = ({Object error, StackTrace stack});

final class _RunPeriod {
  _RunPeriod(this.owner, this.sessionId, this.promotable);

  final SessionRunCoordinator owner;
  final String sessionId;
  // A value, not a rejected Future: wake-only callers need not attach a waiter.
  final done = Completer<_RunExit?>();
  final cancellation = SessionRunCancellation._();
  SessionPromotable promotable;
  // One coalesced wake, while retaining its requesting connections so closing
  // the old owner cannot discard another live connection's accepted intent.
  final pending = <SessionRunCoordinator, SessionPromotable>{};
  bool settling = false;
  bool reportSubagentCancellation = true;

  SessionPromotable? get pendingScope => pending.isEmpty
      ? null
      : pending.containsValue(SessionPromotable.input)
      ? SessionPromotable.input
      : SessionPromotable.steer;

  void wake(SessionRunCoordinator requester, SessionPromotable scope) {
    final previous = pending.remove(requester);
    pending[requester] = previous == SessionPromotable.input
        ? previous!
        : scope;
  }
}

/// Coordinates actual handler drains, not model requests. One busy period per
/// session coalesces wakes until the handler, cleanup, and SQLite settlement
/// are all finished. Distinct sessions do not wait on one another.
final class SessionRunCoordinator {
  SessionRunCoordinator(
    this._store, {
    required this._drain,
    required this._reportLifecycleFailure,
    this._beforeTerminal,
  }) {
    _bindings.putIfAbsent(_store._location, () => {})[_store] = this;
  }

  final OpenCodeSessionStore _store;
  final SessionDrain _drain;
  final void Function(Object, StackTrace) _reportLifecycleFailure;
  final FutureOr<void> Function(SessionExecution, SessionRunTerminal)?
  _beforeTerminal;

  // Like the upstream coordinator this is isolate-local, not an on-disk lock.
  // Aliases of one local SQLite database share the same busy periods.
  static final _scheduled = <String, Map<String, _RunPeriod>>{};
  static final _bindings =
      <String, Map<OpenCodeSessionStore, SessionRunCoordinator>>{};

  // Local connections share the execution service. Prefer the submitter's
  // binding, or the active owner/location service for a storage-only alias.
  static SessionRunCoordinator? _forSubmission(
    OpenCodeSessionStore store,
    String sessionId,
  ) {
    final bindings = _bindings[store._location];
    final active = _scheduled[store._location]?[sessionId]?.owner;
    return bindings?[store] ??
        (active != null && !active._closed
            ? active
            : bindings?.values.firstOrNull);
  }

  bool _closed = false;

  static bool _isScheduled(String location, String id) =>
      _scheduled[location]?.containsKey(id) ?? false;
  Map<String, _RunPeriod>? get _periods => _scheduled[_store._location];

  /// Includes pending start, cleanup and the settlement hook.
  Set<String> get active =>
      Set.unmodifiable(_periods?.keys ?? const <String>[]);
  bool isActive(String sessionId) => _periods?[sessionId] != null;

  /// Includes a scheduled owner, but not a stopping or settling owner.
  Set<String> get draining => Set.unmodifiable([
    for (final period in _periods?.values ?? const <_RunPeriod>[])
      if (!period.settling && period.cancellation.reason == null)
        period.sessionId,
  ]);

  SessionInterruptionReason? interruption(String sessionId) =>
      _periods?[sessionId]?.cancellation.reason;

  /// Start forced work while idle or join the active drain. A stopping or
  /// settling owner refuses new joiners; wait it out and try the successor.
  Future<void> run(String sessionId, {bool continued = false}) async {
    while (true) {
      _requireOpen();
      if (_store._pendingFileRevert(sessionId) case final pending?) {
        await pending;
        continue;
      }
      final current = _periods?[sessionId];
      if (current != null &&
          (current.settling || current.cancellation.reason != null)) {
        await current.done.future;
        continue;
      }
      final assigned =
          current ??
          _start(
            sessionId,
            SessionPromotable.input,
            force: true,
            continued: continued,
          );
      if (await assigned.done.future case final exit?) {
        Error.throwWithStackTrace(exit.error, exit.stack);
      }
      return;
    }
  }

  /// Do not wait for a drain. Ring once with the widest pending scope.
  void wake(
    String sessionId, {
    SessionPromotable promotable = SessionPromotable.input,
  }) {
    _requireOpen();
    if (_store._pendingFileRevert(sessionId) case final pending?) {
      unawaited(
        pending.then((_) {
          if (!_closed) wake(sessionId, promotable: promotable);
        }),
      );
      return;
    }
    final current = _periods?[sessionId];
    if (current == null) {
      _start(sessionId, promotable);
    } else {
      current.wake(this, promotable);
    }
  }

  /// Start the prepared boot continuation synchronously in this coordinator.
  /// A recovery sweep has already recorded its attempt and notice. A live
  /// owner, including one from another connection, always takes precedence.
  bool _startRecovered(String sessionId, {String? childPromptId}) {
    _requireOpen();
    if (_store.executionActive(sessionId) ||
        _store._pendingFileRevert(sessionId) != null ||
        _store.stagedBoundary(sessionId) != null) {
      return false;
    }
    _start(
      sessionId,
      SessionPromotable.input,
      force: true,
      continued: true,
      recoveredChildPrompt: childPromptId,
    );
    return true;
  }

  /// Acknowledge the stop now; terminal release is owned by the drain.
  /// [resume] re-wakes only pending steering work, not queued next-turn input.
  bool interrupt(
    String sessionId, {
    bool resume = false,
    bool reportSubagentCancellation = true,
  }) {
    unawaited(_store.cancelCompactionBackground(sessionId));
    final current = _periods?[sessionId];
    final interrupted =
        current != null &&
        _requestStop(
          current,
          SessionInterruptionReason.user,
          reportSubagentCancellation: reportSubagentCancellation,
        );
    if (resume &&
        (_store._hasPendingSteer(sessionId) ||
            _store.pendingCompaction(sessionId, includeQueued: true) != null)) {
      wake(sessionId, promotable: SessionPromotable.steer);
    }
    return interrupted;
  }

  bool _requestStop(
    _RunPeriod period,
    SessionInterruptionReason reason, {
    bool reportSubagentCancellation = true,
  }) {
    if (period.cancellation.reason != null) return false;
    // A user stop retires preceding wakes. Scope teardown is not a stop
    // request for the other connections sharing this location.
    if (reason == SessionInterruptionReason.user) {
      // Retire accepted doorbells before interrupting, so a cold boot cannot
      // turn a stopped queued prompt into a fresh execution.
      final store = period.owner._store;
      store._transaction(() => store._retireRestartWakes(period.sessionId));
      period.pending.clear();
    }
    if (period.settling) return false;
    period.reportSubagentCancellation = reportSubagentCancellation;
    period.cancellation._interrupt(reason);
    return true;
  }

  /// Wait without starting work; also waits through a settlement-era wake.
  Future<void> awaitIdle(String sessionId) async {
    while (true) {
      final period = _periods?[sessionId];
      if (period == null) return;
      await period.done.future;
    }
  }

  /// Stops this coordinator's owners and waits for their durable shutdown
  /// terminal. Call before closing the SQLite connection.
  Future<void> close() async {
    _closed = true;
    final backgroundClosed = _store.cancelCompactionBackgrounds();
    final bindings = _bindings[_store._location];
    if (identical(bindings?[_store], this)) {
      bindings!.remove(_store);
      if (bindings.isEmpty) _bindings.remove(_store._location);
    }
    for (final period in _periods?.values ?? const <_RunPeriod>[]) {
      period.pending.remove(this);
    }
    final periods = [
      for (final period in _periods?.values ?? const <_RunPeriod>[])
        if (identical(period.owner, this)) period,
    ];
    for (final period in periods) {
      _requestStop(period, SessionInterruptionReason.shutdown);
    }
    await Future.wait([for (final period in periods) period.done.future]);
    await backgroundClosed;
  }

  void _requireOpen() {
    if (_closed) throw StateError('Session run coordinator is closed');
  }

  _RunPeriod _start(
    String sessionId,
    SessionPromotable promotable, {
    bool force = false,
    bool continued = false,
    String? recoveredChildPrompt,
  }) {
    final period = _RunPeriod(this, sessionId, promotable);
    _scheduled.putIfAbsent(_store._location, () => {})[sessionId] = period;
    // Next event-loop turn, even if the handler returns synchronously.
    unawaited(
      Future<void>(
        () => _execute(period, force, continued, recoveredChildPrompt),
      ),
    );
    return period;
  }

  Future<void> _execute(
    _RunPeriod period,
    bool force,
    bool continued,
    String? recoveredChildPrompt,
  ) async {
    SessionExecution? lease;
    _RunExit? failure;
    try {
      // The SQLite write-ahead claim is committed before any drain starts.
      lease = _store._claimExecution(period.sessionId);
      if (lease == null) throw const AppError(AppErrorCode.invalidInput);
      try {
        if (recoveredChildPrompt != null) {
          period.cancellation.check();
          _store._deliverRecoveredChildPrompt(
            period.sessionId,
            recoveredChildPrompt,
          );
        }
        while (true) {
          period.cancellation.check();
          await _drain((
            execution: lease,
            force: force,
            promotable: period.promotable,
            continued: continued,
            cancellation: period.cancellation,
          ));
          final next = period.pendingScope;
          if (period.cancellation.reason != null || next == null) break;
          period.promotable = next;
          period.pending.clear();
          force = false;
          continued = false;
          await Future<void>(() {});
        }
      } catch (error, stack) {
        if (error is SessionRunInterrupted &&
            error.reason == SessionInterruptionReason.user) {
          _requestStop(period, SessionInterruptionReason.user);
        }
        failure = (error: error, stack: stack);
      }
      period.settling = true;
      final reason = period.cancellation.reason;
      final terminal = _terminal(failure, reason);
      if (reason != null) {
        failure = (
          error: SessionRunInterrupted(reason),
          stack: failure?.stack ?? StackTrace.current,
        );
      }
      if (_beforeTerminal case final before?) await before(lease, terminal);
      final settled = switch (terminal.outcome) {
        SessionExecutionOutcome.succeeded => _store.succeedExecution(lease),
        SessionExecutionOutcome.failed => _store.failExecution(
          lease,
          error: terminal.error!,
        ),
        SessionExecutionOutcome.interrupted => _store.settleInterrupted(
          lease,
          reason: reason!,
          reportSubagentCancellation: period.reportSubagentCancellation,
        ),
      };
      if (!settled) throw const AppError(AppErrorCode.invalidInput);
    } catch (error, stack) {
      failure = (error: error, stack: stack);
      if (lease != null) _store._forgetExecution(lease);
      _reportLifecycleFailure(error, stack);
    } finally {
      final next = period.pendingScope;
      final successor = period.pending.keys.lastOrNull;
      if (next != null && successor != null) {
        successor._start(period.sessionId, next);
      } else {
        final periods = _periods!;
        periods.remove(period.sessionId);
        if (periods.isEmpty) _scheduled.remove(_store._location);
      }
      period.done.complete(failure);
    }
  }

  static SessionRunTerminal _terminal(
    _RunExit? failure,
    SessionInterruptionReason? reason,
  ) {
    final error = failure?.error;
    if (reason != null) {
      return (
        outcome: SessionExecutionOutcome.interrupted,
        reason: reason,
        error: null,
      );
    }
    if (error == null) {
      return (
        outcome: SessionExecutionOutcome.succeeded,
        reason: null,
        error: null,
      );
    }
    return (
      outcome: SessionExecutionOutcome.failed,
      reason: null,
      // An unexpected exception may include credentials, transport data or
      // paths. Report the original to a waiting caller, not to the transcript.
      error: error is SessionRunFailure
          ? error.error
          : {'type': 'unknown', 'message': 'Session drain failed'},
    );
  }
}
