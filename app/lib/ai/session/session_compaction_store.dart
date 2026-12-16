// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/{history,projector,runner/llm}.ts: compaction boundaries.
part of 'session_store.dart';

final _compactionBackgrounds = Expando<Map<String, Future<void> Function()>>();

/// Speculative compaction belongs to the workspace, not a completed drain.
final class SessionCompactionBackgroundScope {
  final cancellation = SessionRunCancellation._();

  void stop() {
    if (cancellation.reason == null) {
      cancellation._interrupt(SessionInterruptionReason.shutdown);
    }
  }
}

extension SessionCompactionStorage on OpenCodeSessionStore {
  /// A control, not a user turn. Like synthetic input, it does not commit or
  /// resume across a staged revert. Reusing the ID after delivery is inert.
  SessionAdmission enqueueCompaction(
    String sessionId, {
    String? inputId,
    SessionDelivery delivery = SessionDelivery.queue,
    bool resume = true,
  }) {
    final admitted = _admit(
      sessionId,
      inputId ?? OpenCodeSessionStore._newId('msg'),
      SessionPromptKind.compaction,
      delivery,
      const {},
      wakeOnRestart: resume,
    );
    if (resume &&
        stagedBoundary(sessionId) == null &&
        _one('SELECT id FROM session_inbox WHERE session_id = ? AND id = ?', [
              sessionId,
              admitted.id,
            ]) !=
            null) {
      _wakeExecution(sessionId);
    }
    return admitted;
  }

  /// A pending control never appears in the ordinary prompt promotion slice.
  String? pendingCompaction(String sessionId, {required bool includeQueued}) {
    if (stagedBoundary(sessionId) != null) return null;
    final steer = _one(
      'SELECT id FROM session_inbox WHERE session_id = ? AND type = ? '
      'AND delivery = ? ORDER BY enqueue_sequence LIMIT 1',
      [
        sessionId,
        SessionPromptKind.compaction.wire,
        SessionDelivery.steer.wire,
      ],
    );
    if (steer != null) return steer['id'] as String;
    if (!includeQueued || _hasPendingSteer(sessionId)) return null;
    final head = _one(
      'SELECT id, type FROM session_inbox WHERE session_id = ? AND delivery = ? '
      'ORDER BY enqueue_sequence LIMIT 1',
      [sessionId, SessionDelivery.queue.wire],
    );
    return head?['type'] == SessionPromptKind.compaction.wire
        ? head!['id'] as String
        : null;
  }

  String beginCompaction(
    String sessionId, {
    required String reason,
    String? inputId,
    String? cause,
  }) => _transaction(() {
    _requireSession(sessionId);
    if (reason != 'auto' && reason != 'overflow' && reason != 'manual' ||
        (reason == 'manual') != (inputId != null) ||
        cause != null &&
            (reason != 'overflow' || cause != 'payload-too-large')) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final id = inputId ?? OpenCodeSessionStore._newId('msg');
    if (inputId != null) {
      if (stagedBoundary(sessionId) != null ||
          _one(
                'SELECT id FROM session_inbox WHERE session_id = ? AND id = ? AND type = ?',
                [sessionId, id, SessionPromptKind.compaction.wire],
              ) ==
              null) {
        throw const AppError(AppErrorCode.invalidInput);
      }
      _publish(sessionId, SessionEventKind.inboxDelivered, {'inboxID': id});
    }
    _publish(sessionId, SessionEventKind.compactionStarted, {
      'messageID': id,
      'reason': reason == 'manual' ? 'manual' : 'auto',
      'trigger': reason,
      'cause': ?cause,
      'inputID': ?inputId,
    });
    return id;
  });

  bool registerCompactionBackground(
    String sessionId,
    Future<void> Function() cancel,
  ) {
    final active = _compactionBackgrounds[this] ??= {};
    if (active.containsKey(sessionId)) return false;
    active[sessionId] = cancel;
    return true;
  }

  void releaseCompactionBackground(
    String sessionId,
    Future<void> Function() cancel,
  ) {
    final active = _compactionBackgrounds[this];
    if (identical(active?[sessionId], cancel)) active!.remove(sessionId);
  }

  Future<void> cancelCompactionBackground(String sessionId) async {
    await _compactionBackgrounds[this]?.remove(sessionId)?.call();
  }

  Future<void> cancelCompactionBackgrounds() async {
    final active = _compactionBackgrounds[this];
    if (active == null) return;
    final cancels = active.values.toList();
    active.clear();
    await Future.wait([for (final cancel in cancels) cancel()]);
  }

  void recordBackgroundCompactionUsage(
    String sessionId, {
    required Map<String, Object?> model,
    required Map<String, Object?>? usage,
    required num cost,
  }) {
    if (usage == null && cost == 0) return;
    _transaction(() {
      _publish(sessionId, SessionEventKind.compactionUsage, {
        'model': model,
        'usage': ?usage,
        'cost': cost,
        'background': true,
      });
    });
  }

  void completeCompaction(
    String sessionId,
    String id, {
    required String summary,
    String? keepId,
    required Map<String, Object?> model,
    List<Map<String, Object?>>? nativeWindow,
    Map<String, Object?>? usage,
    num cost = 0,
  }) => _transaction(() {
    if ((nativeWindow == null
            ? summary.trim().isEmpty
            : summary.isNotEmpty || nativeWindow.isEmpty || keepId != null) ||
        keepId != null &&
            _boundary(sessionId, keepId) >= _boundary(sessionId, id)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    _publish(sessionId, SessionEventKind.compactionEnded, {
      'messageID': id,
      'summary': summary,
      'keepID': ?keepId,
      'model': model,
      'nativeWindow': ?nativeWindow,
      'usage': ?usage,
      'cost': cost,
    });
  });

  void failCompaction(
    String sessionId,
    String id, {
    required Map<String, Object?> error,
    Map<String, Object?>? usage,
    num cost = 0,
  }) => _transaction(() {
    _publish(sessionId, SessionEventKind.compactionFailed, {
      'messageID': id,
      'error': error,
      'usage': ?usage,
      'cost': cost,
    });
  });

  /// A dead process may miss its finalizer. An unfinished summary cannot
  /// replace history, is never regenerated by this sweep, and no tool runs.
  void settleInterruptedCompactions(String sessionId) => _transaction(() {
    for (final row in _db.select(
      'SELECT id, payload FROM session_message WHERE session_id = ? AND type = ? ORDER BY sequence',
      [sessionId, SessionMessageKind.compaction.wire],
    )) {
      final payload = OpenCodeSessionStore._jsonMap(row['payload'] as String);
      if (payload['status'] != 'running') continue;
      _publish(sessionId, SessionEventKind.compactionFailed, {
        'messageID': row['id'],
        'error': const {
          'type': 'compaction.interrupted',
          'message': 'Compaction was interrupted',
        },
      });
    }
  });

  void _projectCompaction(String sessionId, SessionEvent event) {
    final data = event.data;
    final id = data['messageID'] as String;
    final type = SessionMessageKind.compaction.wire;
    if (event.kind == SessionEventKind.compactionStarted) {
      final payload = jsonEncode({
        'status': 'running',
        'reason': data['reason'],
        'trigger': data['trigger'],
        'cause': ?data['cause'],
        'inputID': ?data['inputID'],
      });
      if (data['inputID'] != null) {
        _db.execute(
          'UPDATE session_message SET payload = ? WHERE session_id = ? AND id = ? AND type = ?',
          [payload, sessionId, id, type],
        );
        if (_db.updatedRows != 1) {
          throw const AppError(AppErrorCode.invalidInput);
        }
      } else {
        _db.execute(
          'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload) VALUES (?, ?, ?, ?, ?, ?)',
          [id, sessionId, type, event.sequence, event.createdMs, payload],
        );
      }
      return;
    }
    final row = _one(
      'SELECT payload FROM session_message WHERE session_id = ? AND id = ? AND type = ?',
      [sessionId, id, type],
    );
    if (row == null) throw const AppError(AppErrorCode.invalidInput);
    final prior = OpenCodeSessionStore._jsonMap(row['payload'] as String);
    if (prior['status'] != 'running') {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final complete = event.kind == SessionEventKind.compactionEnded;
    _db.execute(
      'UPDATE session_message SET payload = ? WHERE session_id = ? AND id = ? AND type = ?',
      [
        jsonEncode({
          ...prior,
          'status': complete ? 'completed' : 'failed',
          'completedAt': event.createdMs,
          if (complete) ...{
            'summary': data['summary'],
            'keepID': ?data['keepID'],
            'model': data['model'],
            'nativeWindow': ?data['nativeWindow'],
          } else
            'error': data['error'],
          'usage': ?data['usage'],
          'cost': ?data['cost'],
        }),
        sessionId,
        id,
        type,
      ],
    );
  }
}
