// Adapted from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/{execution,run-coordinator,store,projector,message-updater}.ts.
part of 'session_store.dart';

enum SessionExecutionOutcome {
  succeeded('succeeded'),
  failed('failed'),
  interrupted('interrupted');

  const SessionExecutionOutcome(this.wire);
  final String wire;
}

enum SessionInterruptionReason {
  user('user'),
  shutdown('shutdown');

  const SessionInterruptionReason(this.wire);
  final String wire;
}

/// A lease belonging to one live owner, never reconstructed from SQLite.
final class SessionExecution {
  SessionExecution._(this._owner, this.sessionId, this.startedSequence);

  final OpenCodeSessionStore _owner;
  final String sessionId;
  final int startedSequence;
}

/// Persisted timings in UTC Unix epoch milliseconds; none imply live ownership.
typedef SessionExecutionSummary = ({
  int? busyMs,
  int? idleMs,
  int? claimedMs,
  SessionExecutionOutcome? outcome,
});

extension SessionExecutionLifecycle on OpenCodeSessionStore {
  // Session execution is owned by one Dart isolate. The canonical database
  // path coordinates this isolate's connections; SQLite guards persisted state.
  static final _live = <String, Map<String, SessionExecution>>{};

  /// Includes a turn awaiting terminal settlement; never reads the claim.
  bool executionActive(String sessionId) =>
      (_live[_location]?.containsKey(sessionId) ?? false) ||
      SessionRunCoordinator._isScheduled(_location, sessionId);

  /// Opens one busy period, recording Started and a write-ahead claim together.
  /// Returns null if the caller must join an existing execution instead.
  /// A prior process's claim retains its time but does not reserve a live owner.
  SessionExecution? startExecution(String sessionId) {
    if (executionActive(sessionId) || _pendingFileRevert(sessionId) != null) {
      return null;
    }
    return _claimExecution(sessionId);
  }

  SessionExecution? _claimExecution(String sessionId) {
    if (_live[_location]?.containsKey(sessionId) ?? false) return null;
    final started = _transaction(() {
      _requireSession(sessionId);
      return _publish(
        sessionId,
        SessionEventKind.executionStarted,
        {},
        commit: (event) => _db.execute(
          'UPDATE session SET time_suspended = ? WHERE id = ? AND time_suspended IS NULL',
          [event.createdMs, sessionId],
        ),
      );
    });
    final execution = SessionExecution._(this, sessionId, started.sequence);
    _live.putIfAbsent(_location, () => {})[sessionId] = execution;
    return execution;
  }

  /// Records success after the owner finishes. Duplicate or stale leases
  /// are rejected without publishing an event.
  bool succeedExecution(SessionExecution execution) =>
      _settleExecution(execution, SessionEventKind.executionSucceeded, {});

  /// Records the runner's structured failure after the owner finishes.
  bool failExecution(
    SessionExecution execution, {
    required Map<String, Object?> error,
  }) => _settleExecution(execution, SessionEventKind.executionFailed, {
    'error': error,
  });

  /// Records interruption after the owner finishes cleanup, not at the stop
  /// request. Shutdown keeps the durable claim and does not append idle.
  bool settleInterrupted(
    SessionExecution execution, {
    required SessionInterruptionReason reason,
    bool reportSubagentCancellation = true,
  }) => _settleExecution(
    execution,
    SessionEventKind.executionInterrupted,
    {'reason': reason.wire},
    releaseClaim: reason != SessionInterruptionReason.shutdown,
    reportSubagentCancellation: reportSubagentCancellation,
  );

  SessionExecutionSummary executionSummary(String sessionId) {
    final row = _requireSession(sessionId);
    final outcome = row['idle_outcome'] as String?;
    return (
      busyMs: row['time_busy'] as int?,
      idleMs: row['time_idle'] as int?,
      claimedMs: row['time_suspended'] as int?,
      outcome: outcome == null
          ? null
          : SessionExecutionOutcome.values.firstWhere(
              (item) => item.wire == outcome,
            ),
    );
  }

  /// Durable candidates for a recovery sweep. The caller still decides which
  /// are orphaned and what can resume; reading claims never starts work.
  List<String> claimedSessions() => List.unmodifiable(
    _db
        .select('SELECT id FROM session WHERE time_suspended IS NOT NULL')
        .map((row) => row['id'] as String),
  );

  bool _settleExecution(
    SessionExecution execution,
    SessionEventKind kind,
    Map<String, Object?> data, {
    bool releaseClaim = true,
    bool reportSubagentCancellation = false,
  }) {
    final id = execution.sessionId;
    final owners = _live[_location];
    if (!identical(execution._owner, this) ||
        !identical(owners?[id], execution)) {
      return false;
    }
    String? cancellationParent;
    final settled = _transaction(() {
      final current = _one(
        'SELECT sequence FROM session_event WHERE session_id = ? AND type = ? '
        'ORDER BY sequence DESC LIMIT 1',
        [id, SessionEventKind.executionStarted.wire],
      );
      if (current?['sequence'] != execution.startedSequence ||
          _requireSession(id)['time_suspended'] == null) {
        return false;
      }
      _publish(
        id,
        kind,
        data,
        commit: releaseClaim
            // A fresh inbox admission during this period can survive a crash
            // between terminal commit and its successor's claim.
            ? (_) => _releaseExecutionClaim(id, execution.startedSequence)
            : null,
      );
      if (reportSubagentCancellation &&
          kind == SessionEventKind.executionInterrupted &&
          data['reason'] == SessionInterruptionReason.user.wire) {
        cancellationParent = _recordChildCancellation(id);
      }
      return true;
    });
    // A failed write throws before here. It does not free the lease while
    // the previous transaction still owns the claim and has no terminal.
    _forgetExecution(execution);
    if (cancellationParent case final parent?
        when stagedBoundary(parent) == null) {
      _wakeExecution(parent);
    }
    return settled;
  }

  void _releaseExecutionClaim(String sessionId, int wakeThroughSequence) {
    _retireRestartWakes(sessionId, throughSequence: wakeThroughSequence);
    _db.execute(
      'UPDATE session SET time_suspended = NULL, resume_attempts = 0 WHERE id = ?',
      [sessionId],
    );
  }

  /// Loses only live ownership. An unsettled durable claim remains available
  /// for recovery after a lifecycle or storage failure.
  void _forgetExecution(SessionExecution execution) {
    final owners = _live[_location];
    if (!identical(owners?[execution.sessionId], execution)) return;
    owners!.remove(execution.sessionId);
    if (owners.isEmpty) _live.remove(_location);
  }

  void _forgetConnectionExecutions() {
    final owners = _live[_location];
    if (owners == null) return;
    owners.removeWhere((_, execution) => identical(execution._owner, this));
    if (owners.isEmpty) _live.remove(_location);
  }

  void _requireIdle(String sessionId) {
    if (executionActive(sessionId)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
  }

  void _projectIdle(
    String sessionId,
    SessionEvent event,
    SessionExecutionOutcome outcome,
  ) {
    _settleCurrentAssistant(sessionId, event);
    // Upstream derives the idle message ID from the originating event ID.
    final id = event.id.replaceFirst('evt_', 'msg_');
    _db.execute(
      'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        id,
        sessionId,
        SessionMessageKind.idle.wire,
        event.sequence,
        event.createdMs,
        jsonEncode({'outcome': outcome.wire, 'error': ?event.data['error']}),
      ],
    );
    _refreshTerminalSummary(sessionId, advance: true);
  }

  // Mirrors projector.ts terminalSummary. A new terminal advances the
  // displayed idle time, even when two events share the same millisecond.
  // Revert uses the newest surviving terminal's original event time.
  void _refreshTerminalSummary(String sessionId, {required bool advance}) {
    final terminal = _one(
      'SELECT created_ms, payload FROM session_message WHERE session_id = ? AND type = ? '
      'ORDER BY sequence DESC LIMIT 1',
      [sessionId, SessionMessageKind.idle.wire],
    );
    final session = _requireSession(sessionId);
    final busy = session['time_busy'] as int?;
    final idle = session['time_idle'] as int?;
    final time = terminal?['created_ms'] as int?;
    final stillBusy = busy != null && busy > (idle ?? -1);
    _db.execute(
      'UPDATE session SET idle_outcome = ?, time_idle = ?, time_busy = ? WHERE id = ?',
      [
        if (terminal != null)
          OpenCodeSessionStore._jsonMap(
            terminal['payload'] as String,
          )['outcome']
        else
          null,
        advance && time != null ? max(time, (idle ?? time - 1) + 1) : time,
        stillBusy ? busy : (time == null ? null : min(busy ?? time, time)),
        sessionId,
      ],
    );
  }
}
