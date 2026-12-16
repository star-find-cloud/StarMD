// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/execution/restart.ts:45-63,82-108,128-165,982-1012,
// 1101-1138,1367-1409 and session/store.ts:286-322.
part of 'session_store.dart';

const _continueAfterRestart =
    'The server restarted while you were working. Continue from where you left off without repeating completed work.';
const _resumeExhausted = {
  'type': 'aborted',
  'message': 'Execution was interrupted repeatedly and will not be resumed automatically.',
};

enum SessionRestartDisposition { prepared, exhausted, skipped }

/// Startup-only recovery for one application-owned session database.
///
/// As in OpenCode, the application must have exclusive runtime ownership:
/// invoke it only once a predecessor process/isolate is known to be gone.
/// SQLite synchronizes the durable claim/accounting; a database connection,
/// or an old claimed timestamp by itself, does not prove a process is dead.
/// Wake schedules existing coordinator drains; nothing replays a stored call.
final class OpenCodeSessionRestart {
  OpenCodeSessionRestart(
    this._store,
    this._coordinator, {
    this.maxAttempts = 10,
  }) {
    if (!identical(_coordinator._store, _store) || maxAttempts < 0) {
      throw ArgumentError(
        'Restart requires its own coordinator and a valid budget',
      );
    }
  }

  final OpenCodeSessionStore _store;
  final SessionRunCoordinator _coordinator;
  final int maxAttempts;
  final _preparedChildren = <String, String?>{};
  static final _sweeping = <String>{};

  /// Account for direct suspended sessions, then job-owned children through
  /// [prepareJobs], and only then start any drain. [isJobOwned] excludes
  /// children both from direct claim recovery and inbox-only startup wakes.
  /// Children start through their durable job owner, not a second executor.
  void resumeSuspendedSessions({
    bool Function(String sessionId)? isJobOwned,
    void Function(OpenCodeSessionRestart restart)? prepareJobs,
  }) {
    _coordinator._requireOpen();
    if (!_sweeping.add(_store._location)) return;
    try {
      final claimed = _store.claimedSessions().toSet();
      final direct = <String>[];
      for (final id in claimed) {
        if (isJobOwned?.call(id) == true) continue;
        if (_store._prepareRestart(id, maxAttempts: maxAttempts) ==
            SessionRestartDisposition.prepared) {
          direct.add(id);
        }
      }
      prepareJobs?.call(this);
      for (final id in direct) {
        _coordinator._startRecovered(id);
      }
      for (final id in _store._sessionsToWakeOnRestart()) {
        if (claimed.contains(id) ||
            isJobOwned?.call(id) == true ||
            _store.executionActive(id) ||
            _store.stagedBoundary(id) != null) {
          continue;
        }
        _coordinator.wake(id);
      }
    } finally {
      _sweeping.remove(_store._location);
    }
  }

  /// The job owner verified the durable generation and the parent/child
  /// relationship. A running job may have crashed before claiming execution.
  /// [promptId] binds the continuation to the accepted job's exact input.
  SessionRestartDisposition prepareChild(String sessionId, {String? promptId}) {
    _coordinator._requireOpen();
    if (_preparedChildren.containsKey(sessionId)) {
      return _preparedChildren[sessionId] == promptId
          ? SessionRestartDisposition.prepared
          : SessionRestartDisposition.skipped;
    }
    final result = _store._prepareRestart(
      sessionId,
      maxAttempts: maxAttempts,
      jobOwnsChild: true,
    );
    if (result == SessionRestartDisposition.prepared) {
      _preparedChildren[sessionId] = promptId;
    }
    return result;
  }

  /// Schedule after every parent/child's attempt has been accounted for. The
  /// job watcher can await [SessionRunCoordinator.awaitIdle] afterwards.
  bool resumePreparedChild(String sessionId) {
    if (_sweeping.contains(_store._location)) {
      throw StateError('Start recovered children after restart accounting');
    }
    if (!_preparedChildren.containsKey(sessionId)) return false;
    final prompt = _preparedChildren.remove(sessionId);
    // An explicit cancellation can settle a prepared job before its worker
    // starts. Its continuation must not take ownership of the next job.
    if (prompt != null && !_store._isSubagentRestartInput(sessionId, prompt)) {
      return false;
    }
    return _coordinator._startRecovered(sessionId, childPromptId: prompt);
  }
}

extension SessionRestartStorage on OpenCodeSessionStore {
  /// Per-turn restart count; released and reset atomically with its terminal.
  int restartAttempts(String sessionId) =>
      _requireSession(sessionId)['resume_attempts'] as int;

  /// The job input may still be parked when its predecessor died after
  /// claiming execution but before delivering input. The recovered owner
  /// admits that one job input, not other queued work, after claiming.
  void _deliverRecoveredChildPrompt(String sessionId, String promptId) {
    _transaction(() {
      if (!_isSubagentRestartInput(sessionId, promptId)) {
        throw SessionRunFailure(const {
          'type': 'aborted',
          'message': 'The delegated input no longer belongs to this execution.',
        });
      }
      if (_one(
            'SELECT 1 FROM session_message WHERE session_id = ? AND id = ? AND type = ?',
            [sessionId, promptId, SessionMessageKind.user.wire],
          ) !=
          null) {
        return;
      }
      if (_one(
            'SELECT 1 FROM session_inbox WHERE session_id = ? AND id = ? AND type = ?',
            [sessionId, promptId, SessionPromptKind.user.wire],
          ) ==
          null) {
        throw SessionRunFailure(const {
          'type': 'aborted',
          'message': 'The accepted delegated input is unavailable.',
        });
      }
      _publish(sessionId, SessionEventKind.inboxDelivered, {
        'inboxID': promptId,
      });
    });
  }

  SessionRestartDisposition _prepareRestart(
    String sessionId, {
    required int maxAttempts,
    bool jobOwnsChild = false,
  }) {
    if (executionActive(sessionId) || _pendingFileRevert(sessionId) != null) {
      return SessionRestartDisposition.skipped;
    }
    return _transaction(() {
      final session = _session(sessionId);
      if (session == null ||
          (!jobOwnsChild && session['time_suspended'] == null) ||
          session['revert_message_id'] != null) {
        return SessionRestartDisposition.skipped;
      }
      final attempts = (session['resume_attempts'] as int) + 1;
      if (attempts > maxAttempts) {
        _publish(
          sessionId,
          SessionEventKind.executionFailed,
          {'error': _resumeExhausted},
          commit: (event) => _releaseExecutionClaim(sessionId, event.sequence),
        );
        if (jobOwnsChild) _failSubagentRestart(sessionId);
        return SessionRestartDisposition.exhausted;
      }
      _publish(
        sessionId,
        SessionEventKind.synthetic,
        {
          'text': _continueAfterRestart,
          'description': 'Continuing after restart',
          'metadata': {'notice': 'restart'},
        },
        commit: (_) => _db.execute(
          'UPDATE session SET resume_attempts = ? WHERE id = ?',
          [attempts, sessionId],
        ),
      );
      return SessionRestartDisposition.prepared;
    });
  }

  void _markRestartWake(String sessionId, String id) => _db.execute(
    'UPDATE session_inbox SET wake_on_restart = 1 WHERE session_id = ? AND id = ?',
    [sessionId, id],
  );

  List<String> _sessionsToWakeOnRestart() => [
    for (final row in _db.select(
      'SELECT DISTINCT session_id FROM session_inbox WHERE wake_on_restart = 1 ORDER BY session_id',
    ))
      row['session_id'] as String,
  ];

  void _retireRestartWakes(String sessionId, {int? throughSequence}) {
    _db.execute(
      'UPDATE session_inbox SET wake_on_restart = 0 '
      'WHERE session_id = ? AND wake_on_restart = 1'
      '${throughSequence == null ? '' : ' AND enqueue_sequence <= ?'}',
      [sessionId, ?throughSequence],
    );
  }
}
