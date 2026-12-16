// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/{subagent-job,subagent-depth,subagent-completion}.ts.
part of 'session_store.dart';

typedef SessionFileOwner = ({String sessionId, String turnId});
typedef SessionSubagentJob = ({
  String id,
  String childId,
  String parentId,
  SessionFileOwner owner,
  String agent,
  String description,
  String prompt,
  String? model,
  String state,
  bool joined,
});

extension OpenCodeSubagentStore on OpenCodeSessionStore {
  String? subagentParent(String sessionId) =>
      _one(
            'SELECT parent_session_id FROM session_subagent WHERE child_session_id = ?',
            [sessionId],
          )?['parent_session_id']
          as String?;

  int subagentDepth(String sessionId) {
    var depth = 0;
    var current = sessionId;
    while (true) {
      final parent = subagentParent(current);
      if (parent == null) return depth;
      current = parent;
      depth++;
    }
  }

  SessionFileOwner? fileMutationOwner(String sessionId, String assistantId) {
    final turn = fileMutationTurn(sessionId, assistantId);
    if (turn == null) return null;
    if (subagentParent(sessionId) == null) {
      return (sessionId: sessionId, turnId: turn);
    }
    final row = _one(
      'SELECT root_session_id, root_turn_id FROM session_subagent_job '
      'WHERE job_id = ? AND child_session_id = ? AND state = ?',
      [turn, sessionId, 'running'],
    );
    if (row == null) return null;
    return _subagentOwner(row);
  }

  SessionFileOwner _subagentOwner(Row row) => (
    sessionId: row['root_session_id'] as String,
    turnId: row['root_turn_id'] as String,
  );

  SessionSubagentJob _subagentJob(Row row) => (
    id: row['job_id'] as String,
    childId: row['child_session_id'] as String,
    parentId: row['parent_session_id'] as String,
    owner: _subagentOwner(row),
    agent: row['agent'] as String,
    description: row['description'] as String,
    prompt: row['prompt'] as String,
    model: row['model'] as String?,
    state: row['state'] as String,
    joined: false,
  );

  SessionSubagentJob enqueueSubagent({
    required String parentId,
    required String assistantId,
    required String invocationId,
    String? childId,
    required int maxDepth,
    required String agent,
    required String description,
    required String prompt,
    String? model,
  }) => _transaction(() {
    final prior = _one(
      'SELECT j.*, c.parent_session_id FROM session_subagent_job j '
      'JOIN session_subagent c USING (child_session_id) '
      'WHERE assistant_id = ? AND invocation_id = ? AND parent_session_id = ?',
      [assistantId, invocationId, parentId],
    );
    if (prior != null) return _subagentJob(prior);
    final owner = fileMutationOwner(parentId, assistantId);
    if (owner == null ||
        _pendingFileRevert(owner.sessionId) != null ||
        subagentDepth(parentId) >= maxDepth) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final workspace = _requireSession(parentId)['workspace_id'] as String;
    final id = childId ?? OpenCodeSessionStore._newId('sub');
    if (childId == null) {
      _publish(id, SessionEventKind.created, {'workspaceId': workspace});
      _db.execute('INSERT INTO session_subagent VALUES (?, ?)', [id, parentId]);
    } else if (subagentParent(id) != parentId) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final current = subagentNext(id);
    final joined = current?.state == 'running';
    final state = joined ? 'running' : 'queued';
    final jobId = OpenCodeSessionStore._newId('msg');
    _db.execute(
      'INSERT INTO session_subagent_job (job_id, child_session_id, '
      'root_session_id, root_turn_id, assistant_id, invocation_id, '
      'agent, description, prompt, model, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        jobId,
        id,
        owner.sessionId,
        owner.turnId,
        assistantId,
        invocationId,
        agent,
        description,
        prompt,
        model,
        state,
      ],
    );
    final job = (
      id: jobId,
      childId: id,
      parentId: parentId,
      owner: owner,
      agent: agent,
      description: description,
      prompt: prompt,
      model: model,
      state: state,
      joined: joined,
    );
    if (joined) {
      _admitSubagentPrompt(job, SessionDelivery.steer);
      // A running job is durable before there is necessarily a live drain.
      // Keep its original input and new steer together on the first wake.
      final parked = _one(
        "SELECT delivery FROM session_inbox WHERE session_id = ? AND id = ?",
        [id, current!.id],
      );
      if (parked?['delivery'] == SessionDelivery.queue.wire) {
        _publish(id, SessionEventKind.inboxDeliveryChanged, {
          'inboxID': current.id,
          'delivery': SessionDelivery.steer.wire,
        });
      }
    }
    return job;
  });

  List<String> pendingSubagents() => [
    for (final row in _db.select(
      "SELECT DISTINCT child_session_id FROM session_subagent_job "
      "WHERE state IN ('queued', 'running')",
    ))
      row['child_session_id'] as String,
  ];

  SessionSubagentJob? subagentNext(String childId) {
    final row = _one(
      "SELECT j.*, c.parent_session_id FROM session_subagent_job j "
      "JOIN session_subagent c USING (child_session_id) "
      "WHERE child_session_id = ? AND state IN ('queued', 'running') "
      "ORDER BY sequence LIMIT 1",
      [childId],
    );
    return row == null ? null : _subagentJob(row);
  }

  /// The currently installed settings are the latest accepted input for the
  /// active child. Queued inputs from a later parent turn cannot retune it.
  SessionSubagentJob? subagentLatest(
    String childId, {
    bool runningOnly = false,
  }) {
    final row = _one(
      'SELECT j.*, c.parent_session_id FROM session_subagent_job j '
      'JOIN session_subagent c USING (child_session_id) '
      'WHERE child_session_id = ? '
      "${runningOnly ? "AND state = 'running' " : ''}"
      'ORDER BY sequence DESC LIMIT 1',
      [childId],
    );
    return row == null ? null : _subagentJob(row);
  }

  bool _firstSubagentPrompt(SessionSubagentJob job) =>
      _one(
        'SELECT 1 FROM session_subagent_job WHERE child_session_id = ? '
        'AND sequence < (SELECT sequence FROM session_subagent_job WHERE job_id = ?) LIMIT 1',
        [job.childId, job.id],
      ) ==
      null;

  void _admitSubagentPrompt(SessionSubagentJob job, SessionDelivery delivery) {
    _publish(job.childId, SessionEventKind.inboxEnqueued, {
      'inboxID': job.id,
      'item': {
        'type': SessionPromptKind.user.wire,
        'delivery': delivery.wire,
        'payload': {
          'text': _firstSubagentPrompt(job)
              ? 'You are a subagent spawned by another session.\n${job.prompt}'
              : job.prompt,
        },
      },
    });
  }

  /// Atomically admits an owned prompt and records which attempt may run.
  /// On restart an admitted prompt is found, not inserted a second time.
  bool admitSubagent(SessionSubagentJob job) => _transaction(() {
    _db.execute(
      "UPDATE session_subagent_job SET state = 'running' "
      "WHERE job_id = ? AND state = 'queued'",
      [job.id],
    );
    if (_db.updatedRows != 1) return false;
    _admitSubagentPrompt(job, SessionDelivery.queue);
    return true;
  });

  bool subagentPromptDelivered(SessionSubagentJob job) =>
      _one('SELECT id FROM session_message WHERE session_id = ? AND id = ?', [
        job.childId,
        job.id,
      ]) !=
      null;

  bool _isSubagentRestartInput(String sessionId, String promptId) =>
      _one(
        "SELECT 1 FROM session_subagent_job WHERE child_session_id = ? "
        "AND job_id = ? AND state = 'running'",
        [sessionId, promptId],
      ) !=
      null;

  String? subagentPendingPrompt(String childId) =>
      _one(
            'SELECT i.id FROM session_inbox i JOIN session_subagent_job j ON j.job_id = i.id '
            "WHERE i.session_id = ? AND j.state = 'running' ORDER BY i.enqueue_sequence LIMIT 1",
            [childId],
          )?['id']
          as String?;

  // Called inside the same transaction which releases the exhausted claim.
  // A crash cannot clear the count but leave a runnable child job behind.
  void _failSubagentRestart(String childId) {
    final job = subagentNext(childId);
    if (job?.state != 'running') return;
    _completeSubagent(
      job!,
      state: 'failed',
      discardPending: true,
      body: 'Subagent restart budget exhausted. No further task or write was executed.',
    );
  }

  /// A parked child can be stopped before a local executor is started.
  void cancelParkedSubagent(String childId) {
    final parent = _transaction(() {
      if (executionActive(childId)) return null;
      final job = subagentNext(childId);
      final parent = _recordChildCancellation(childId);
      if (parent != null && job?.state == 'running') {
        // Retire only the cancelled execution's claim and its old wakes.
        final started = _one(
          'SELECT sequence FROM session_event WHERE session_id = ? AND type = ? '
          'ORDER BY sequence DESC LIMIT 1',
          [childId, SessionEventKind.executionStarted.wire],
        );
        _releaseExecutionClaim(childId, started?['sequence'] as int? ?? 0);
      }
      return parent;
    });
    if (parent != null && stagedBoundary(parent) == null) {
      _wakeExecution(parent);
    }
  }

  // Called in the child terminal transaction on explicit user interruption.
  // Rewind/shutdown do not call it for an active delegated group.
  String? _recordChildCancellation(String childId) {
    final job = subagentNext(childId);
    if (job == null) return null;
    return _completeSubagent(
          job,
          state: 'cancelled',
          discardPending: true,
          body: 'Subagent cancelled',
        )
        ? job.parentId
        : null;
  }

  /// Publishes the outcome into the parent's durable inbox in the same
  /// transaction as completion. There is no separate best-effort send.
  bool completeSubagent(
    SessionSubagentJob job, {
    required bool succeeded,
    required String body,
  }) => _transaction(
    () => _completeSubagent(
      job,
      state: succeeded ? 'completed' : 'failed',
      body: body,
      discardPending: false,
    ),
  );

  bool _completeSubagent(
    SessionSubagentJob job, {
    required String state,
    required String body,
    required bool discardPending,
  }) {
    final cancelled = state == 'cancelled';
    final eligible = cancelled
        ? "state IN ('queued', 'running')"
        : "state = 'running'";
    if (_one(
          'SELECT 1 FROM session_subagent_job WHERE job_id = ? AND $eligible',
          [job.id],
        ) ==
        null) {
      return false;
    }
    final group = _db.select(
      'SELECT job_id FROM session_subagent_job WHERE child_session_id = ? AND $eligible',
      [job.childId],
    );
    for (final row in group) {
      final id = row['job_id'] as String;
      if (discardPending &&
          _one('SELECT 1 FROM session_inbox WHERE id = ?', [id]) != null) {
        _publish(job.childId, SessionEventKind.inboxCancelled, {'inboxID': id});
      }
      _db.execute(
        'UPDATE session_subagent_job SET state = ? WHERE job_id = ?',
        [state, id],
      );
    }
    final status = state == 'failed' ? 'error' : state;
    _publish(job.parentId, SessionEventKind.inboxEnqueued, {
      'inboxID': OpenCodeSessionStore._newId('msg'),
      'wakeOnRestart': true,
      'item': {
        'type': SessionPromptKind.synthetic.wire,
        'delivery': SessionDelivery.steer.wire,
        'payload': {
          'text':
              '<background-result kind="subagent" sessionID=${jsonEncode(job.childId)} '
              'state="$status" description=${jsonEncode(job.description)}>\n'
              '$body\n</background-result>',
          'description': job.description,
          'metadata': {
            'source': 'subagent',
            'childID': job.childId,
            'agent': job.agent,
            'state': status,
          },
        },
      },
    });
    return true;
  }

  /// Stop jobs by durable journal ownership and wait for their child
  /// writers, so file rewind cannot race a late delegated edit.
  Future<void> stopSubagentsForTurns(
    String sessionId,
    List<String> turns,
  ) => _stopSubagentJobs(
    () => [
      for (final turn in turns.toSet())
        ..._db.select(
          "SELECT job_id, child_session_id, state FROM session_subagent_job "
          "WHERE root_session_id = ? AND root_turn_id = ? "
          "AND state IN ('queued', 'running')",
          [sessionId, turn],
        ),
    ],
  );

  Future<void> stopSubagentTree(
    String sessionId, {
    bool includeSelf = true,
  }) => _stopSubagentJobs(
    () => _db.select(
      'WITH RECURSIVE children(id) AS (SELECT ? UNION ALL '
      'SELECT child_session_id FROM session_subagent JOIN children '
      'ON parent_session_id = children.id) '
      'SELECT job_id, child_session_id, state FROM session_subagent_job '
      "WHERE child_session_id IN children AND state IN ('queued', 'running')"
      "${includeSelf ? '' : ' AND child_session_id <> ?'}",
      [sessionId, if (!includeSelf) sessionId],
    ),
  );

  Future<void> _stopSubagentJobs(List<Row> Function() select) async {
    final running = <String>{};
    _transaction(() {
      void retire(String child, String jobId) {
        _db.execute(
          "UPDATE session_subagent_job SET state = 'cancelled' WHERE job_id = ?",
          [jobId],
        );
        if (_one('SELECT id FROM session_inbox WHERE id = ?', [jobId]) !=
            null) {
          _publish(child, SessionEventKind.inboxCancelled, {'inboxID': jobId});
        }
      }

      for (final row in select()) {
        final child = row['child_session_id'] as String;
        final jobId = row['job_id'] as String;
        if (row['state'] == 'running') running.add(child);
        retire(child, jobId);
      }
      // A live child has one shared execution period. Stop its accepted
      // steers together; keep their already-written files in their own turns.
      for (final child in running) {
        for (final row in _db.select(
          "SELECT job_id FROM session_subagent_job WHERE child_session_id = ? AND state = 'running'",
          [child],
        )) {
          retire(child, row['job_id'] as String);
        }
      }
    });
    for (final child in running) {
      SessionRunCoordinator._forSubmission(
        this,
        child,
      )?.interrupt(child, reportSubagentCancellation: false);
    }
    for (final child in running) {
      await SessionRunCoordinator._forSubmission(this, child)?.awaitIdle(child);
    }
  }
}
