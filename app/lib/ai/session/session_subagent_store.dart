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
        'queued',
      ],
    );
    return (
      id: jobId,
      childId: id,
      parentId: parentId,
      owner: owner,
      agent: agent,
      description: description,
      prompt: prompt,
      model: model,
      state: 'queued',
    );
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

  /// Atomically admits an owned prompt and records which attempt may run.
  /// On restart an admitted prompt is found, not inserted a second time.
  bool admitSubagent(SessionSubagentJob job) => _transaction(() {
    _db.execute(
      "UPDATE session_subagent_job SET state = 'running' "
      "WHERE job_id = ? AND state = 'queued'",
      [job.id],
    );
    if (_db.updatedRows != 1) return false;
    _publish(job.childId, SessionEventKind.inboxEnqueued, {
      'inboxID': job.id,
      'item': {
        'type': SessionPromptKind.user.wire,
        'delivery': SessionDelivery.queue.wire,
        'payload': {'text': job.prompt},
      },
    });
    return true;
  });

  bool subagentPromptDelivered(SessionSubagentJob job) =>
      _one('SELECT id FROM session_message WHERE session_id = ? AND id = ?', [
        job.childId,
        job.id,
      ]) !=
      null;

  /// Publishes the outcome into the parent's durable inbox in the same
  /// transaction as completion. There is no separate best-effort send.
  bool completeSubagent(
    SessionSubagentJob job, {
    required bool succeeded,
    required String text,
  }) => _transaction(() {
    final state = succeeded ? 'completed' : 'failed';
    _db.execute(
      "UPDATE session_subagent_job SET state = ? "
      "WHERE job_id = ? AND state = 'running'",
      [state, job.id],
    );
    if (_db.updatedRows != 1) return false;
    _publish(job.parentId, SessionEventKind.inboxEnqueued, {
      'inboxID': OpenCodeSessionStore._newId('msg'),
      'wakeOnRestart': true,
      'item': {
        'type': SessionPromptKind.synthetic.wire,
        'delivery': SessionDelivery.steer.wire,
        'payload': {
          'text': text,
          'description': job.description,
          'metadata': {
            'source': 'subagent',
            'childID': job.childId,
            'agent': job.agent,
            'state': state,
          },
        },
      },
    });
    return true;
  });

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

  Future<void> stopSubagentTree(String sessionId) => _stopSubagentJobs(
    () => _db.select(
      'WITH RECURSIVE children(id) AS (SELECT ? UNION ALL '
      'SELECT child_session_id FROM session_subagent JOIN children '
      'ON parent_session_id = children.id) '
      'SELECT job_id, child_session_id, state FROM session_subagent_job '
      "WHERE child_session_id IN children AND state IN ('queued', 'running')",
      [sessionId],
    ),
  );

  Future<void> _stopSubagentJobs(List<Row> Function() select) async {
    final running = <String>{};
    _transaction(() {
      for (final row in select()) {
        final child = row['child_session_id'] as String;
        final jobId = row['job_id'] as String;
        if (row['state'] == 'running') running.add(child);
        _db.execute(
          "UPDATE session_subagent_job SET state = 'cancelled' WHERE job_id = ?",
          [jobId],
        );
        if (_one('SELECT id FROM session_inbox WHERE id = ?', [jobId]) !=
            null) {
          _publish(child, SessionEventKind.inboxCancelled, {'inboxID': jobId});
        }
      }
    });
    for (final child in running) {
      SessionRunCoordinator._forSubmission(this, child)?.interrupt(child);
    }
    for (final child in running) {
      await SessionRunCoordinator._forSubmission(this, child)?.awaitIdle(child);
    }
  }
}
