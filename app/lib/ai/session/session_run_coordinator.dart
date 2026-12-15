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
  SessionPromotable? pendingWake;
  bool settling = false;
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
  });

  final OpenCodeSessionStore _store;
  final SessionDrain _drain;
  final void Function(Object, StackTrace) _reportLifecycleFailure;
  final FutureOr<void> Function(SessionExecution, SessionRunTerminal)?
  _beforeTerminal;

  // Like the upstream coordinator this is isolate-local, not an on-disk lock.
  // Aliases of one local SQLite database share the same busy periods.
  static final _scheduled = <String, Map<String, _RunPeriod>>{};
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
    final current = _periods?[sessionId];
    if (current == null) {
      _start(sessionId, promotable);
    } else if (current.pendingWake != SessionPromotable.input) {
      current.pendingWake = promotable;
    }
  }

  /// Acknowledge the stop now; terminal release is owned by the drain.
  bool interrupt(String sessionId) {
    final current = _periods?[sessionId];
    return current != null &&
        _requestStop(current, SessionInterruptionReason.user);
  }

  bool _requestStop(_RunPeriod period, SessionInterruptionReason reason) {
    if (period.cancellation.reason != null) return false;
    // Stopping while settling cannot change its decided terminal. It still
    // retires any doorbell already recorded for that old intent.
    period.pendingWake = null;
    if (period.settling) return false;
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
    final periods = [
      for (final period in _periods?.values ?? const <_RunPeriod>[])
        if (identical(period.owner, this)) period,
    ];
    for (final period in periods) {
      period.pendingWake = null;
      _requestStop(period, SessionInterruptionReason.shutdown);
    }
    await Future.wait([for (final period in periods) period.done.future]);
  }

  void _requireOpen() {
    if (_closed) throw StateError('Session run coordinator is closed');
  }

  _RunPeriod _start(
    String sessionId,
    SessionPromotable promotable, {
    bool force = false,
    bool continued = false,
  }) {
    final period = _RunPeriod(this, sessionId, promotable);
    _scheduled.putIfAbsent(_store._location, () => {})[sessionId] = period;
    // Next event-loop turn, even if the handler returns synchronously.
    unawaited(Future<void>(() => _execute(period, force, continued)));
    return period;
  }

  Future<void> _execute(_RunPeriod period, bool force, bool continued) async {
    SessionExecution? lease;
    _RunExit? failure;
    try {
      // The SQLite write-ahead claim is committed before any drain starts.
      lease = _store._claimExecution(period.sessionId);
      if (lease == null) throw const AppError(AppErrorCode.invalidInput);
      try {
        while (true) {
          period.cancellation.check();
          await _drain((
            execution: lease,
            force: force,
            promotable: period.promotable,
            continued: continued,
            cancellation: period.cancellation,
          ));
          final next = period.pendingWake;
          if (period.cancellation.reason != null || next == null) break;
          period
            ..promotable = next
            ..pendingWake = null;
          force = false;
          continued = false;
          await Future<void>(() {});
        }
      } catch (error, stack) {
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
        ),
      };
      if (!settled) throw const AppError(AppErrorCode.invalidInput);
    } catch (error, stack) {
      failure = (error: error, stack: stack);
      if (lease != null) _store._forgetExecution(lease);
      _reportLifecycleFailure(error, stack);
    } finally {
      final next = period.pendingWake;
      if (next != null && !_closed) {
        _start(period.sessionId, next);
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
