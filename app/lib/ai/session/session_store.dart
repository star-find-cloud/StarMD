// Adapted from OpenCode v2.5.0 (e6b216fd824d02493c7696e0dd012ddead3e6135).
// See app/assets/opencode_session/LICENSE.opencode.
// Source: core/src/bus.ts, session/{session,inbox,projector,sql,revert}.ts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../core/errors/app_error.dart';

part 'session_execution.dart';
part 'session_assistant.dart';
part 'session_run_coordinator.dart';
part 'session_subagent_store.dart';
part 'session_restart.dart';
part 'session_compaction_store.dart';

enum SessionDelivery {
  steer('steer'),
  queue('queue');

  const SessionDelivery(this.wire);
  final String wire;
}

enum SessionPromptKind {
  user('user'),
  synthetic('synthetic'),
  compaction('compaction');

  const SessionPromptKind(this.wire);
  final String wire;
}

enum SessionMessageKind {
  user('user'),
  synthetic('synthetic'),
  assistant('assistant'),
  idle('idle'),
  compaction('compaction');

  const SessionMessageKind(this.wire);
  final String wire;
}

enum SessionEventKind {
  created('session.created'),
  inboxEnqueued('session.inbox.enqueued'),
  inboxDelivered('session.inbox.delivered'),
  inboxCancelled('session.inbox.cancelled'),
  inboxDeliveryChanged('session.inbox.delivery.changed'),
  synthetic('session.synthetic'),
  executionStarted('session.execution.started'),
  executionSucceeded('session.execution.succeeded'),
  executionFailed('session.execution.failed'),
  executionInterrupted('session.execution.interrupted'),
  stepStarted('session.step.started', true),
  stepFirstToken('session.step.first-token', true),
  stepStreamed('session.step.streamed', true),
  stepEnded('session.step.ended', true),
  stepFailed('session.step.failed', true),
  retryScheduled('session.retry.scheduled', true),
  textStarted('session.text.started', true),
  textEnded('session.text.ended', true),
  reasoningStarted('session.reasoning.started', true),
  reasoningEnded('session.reasoning.ended', true),
  toolInputStarted('session.tool.input.started', true),
  toolInputEnded('session.tool.input.ended', true),
  toolCalled('session.tool.called', true),
  toolDurable('session.tool.durable', true),
  toolSuccess('session.tool.success', true),
  toolFailed('session.tool.failed', true),
  compactionStarted('session.compaction.started'),
  compactionEnded('session.compaction.ended'),
  compactionUsage('session.compaction.usage'),
  compactionFailed('session.compaction.failed'),
  revertStaged('session.revert.staged'),
  revertCleared('session.revert.cleared'),
  revertCommitted('session.revert.committed');

  const SessionEventKind(this.wire, [this._assistant = false]);
  final String wire;
  final bool _assistant;
}

/// A durable event in its session's zero-based sequence.
typedef SessionEvent = ({
  String id,
  int sequence,
  int createdMs,
  SessionEventKind kind,
  Map<String, Object?> data,
});

/// Either a pending row, or a previously delivered prompt returned on retry.
typedef SessionAdmission = ({
  String sessionId,
  String id,
  int createdMs,
  SessionPromptKind kind,
  SessionDelivery delivery,
  Map<String, Object?> payload,
});

/// A projected transcript entry, including idle lifecycle markers.
typedef SessionMessage = ({
  String id,
  int sequence,
  int createdMs,
  SessionMessageKind kind,
  Map<String, Object?> payload,
});

/// Owns an application-private SQLite connection. Exposes only committed state.
/// A caller supplies workspace identity and prepared payloads, not credentials.
/// This module does not run the model, acquire access grants, or restore files.
final class OpenCodeSessionStore {
  OpenCodeSessionStore._(this._db, this._location, this._clock);
  final Database _db;
  final String _location;
  final DateTime Function() _clock;

  static const _version = 3;
  static const _subagentTables = ['session_subagent', 'session_subagent_job'];
  static const _permissionTable = 'session_permission';
  static const _tables = [
    'session',
    'session_event',
    'session_inbox',
    'session_message',
    'session_part',
    _permissionTable,
    ..._subagentTables,
  ];

  /// Open the app-private file; the owner must call [close].
  static Future<OpenCodeSessionStore> open(
    File file, {
    DateTime Function() clock = DateTime.now,
  }) async {
    Database? db;
    try {
      await file.parent.create(recursive: true);
      final connection = db = sqlite3.open(file.path);
      connection.execute('PRAGMA foreign_keys = ON');
      if (connection.select('PRAGMA foreign_keys').single.values.first != 1) {
        throw const AppError(AppErrorCode.storageFailed);
      }
      final store = OpenCodeSessionStore._(
        connection,
        file.resolveSymbolicLinksSync(),
        clock,
      );
      if (connection.userVersion != _version) {
        final schemas = {
          for (final table in _tables)
            table: await rootBundle.loadString(
              'assets/opencode_session/$table.sql',
            ),
        };
        store._transaction(() {
          // Another connection may have initialized the database while assets
          // were loading. Unknown schemas are never written or replaced.
          if (connection.userVersion == _version) return;
          switch (connection.userVersion) {
            case 0
                when connection
                    .select('SELECT name FROM sqlite_schema')
                    .isEmpty:
              for (final sql in schemas.values) {
                connection.execute(sql);
              }
            case 1:
            case 2:
              if (connection.userVersion == 1) {
                connection.execute(schemas[_permissionTable]!);
              }
              connection.execute(
                'ALTER TABLE session ADD COLUMN resume_attempts INTEGER NOT NULL DEFAULT 0',
              );
              connection.execute(
                'ALTER TABLE session_inbox ADD COLUMN wake_on_restart INTEGER NOT NULL DEFAULT 0 CHECK (wake_on_restart IN (0, 1))',
              );
              for (final table in _subagentTables) {
                connection.execute(schemas[table]!);
              }
            default:
              throw const AppError(AppErrorCode.storageFailed);
          }
          connection.userVersion = _version;
        });
      }
      return store;
    } on SqliteException {
      db?.close();
      throw const AppError(AppErrorCode.storageFailed);
    } on FileSystemException {
      db?.close();
      throw const AppError(AppErrorCode.storageFailed);
    } catch (_) {
      db?.close();
      rethrow;
    }
  }

  /// Closes the connection and loses its in-memory ownership. Unsettled
  /// durable claims survive, just as they would on unclean process exit.
  void close() {
    _db.close();
    _forgetConnectionExecutions();
  }

  /// Loads explicit saved allows for one opaque workspace, not an OS grant.
  List<(String action, String resource)> savedToolPermissions(
    String workspaceId,
  ) {
    try {
      return List.unmodifiable([
        for (final row in _db.select(
          'SELECT action, resource FROM session_permission WHERE workspace_id = ?',
          [workspaceId],
        ))
          (row['action'] as String, row['resource'] as String),
      ]);
    } on SqliteException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  /// Saves or revokes a single decision's resource patterns atomically.
  void setSavedToolPermissions(
    String workspaceId,
    String action,
    List<String> resources, {
    required bool allow,
  }) => _transaction(() {
    for (final resource in resources) {
      _db.execute(
        allow
            ? 'INSERT INTO session_permission (workspace_id, action, resource) '
                  'VALUES (?, ?, ?) ON CONFLICT (workspace_id, action, resource) DO NOTHING'
            : 'DELETE FROM session_permission WHERE workspace_id = ? AND action = ? AND resource = ?',
        [workspaceId, action, resource],
      );
    }
  });

  /// Creates a session, or returns the original identity for an ID retry.
  ({String id, String workspaceId}) create({
    required String sessionId,
    required String workspaceId,
  }) => _transaction(() {
    final existing = _session(sessionId);
    if (existing != null) {
      return (id: sessionId, workspaceId: existing['workspace_id'] as String);
    }
    _publish(sessionId, SessionEventKind.created, {'workspaceId': workspaceId});
    return (id: sessionId, workspaceId: workspaceId);
  });

  /// Resolves a retry before calling [prepare], even after promotion. A fresh
  /// prompt commits only the unchanged revert it observed before preparation.
  Future<SessionAdmission> prompt({
    required String sessionId,
    String? messageId,
    SessionDelivery delivery = SessionDelivery.steer,
    bool resume = true,
    required FutureOr<Map<String, Object?>> Function(String id) prepare,
  }) async {
    if (_pendingFileRevert(sessionId) case final pending?) await pending;
    _requireSession(sessionId);
    final id = messageId ?? _newId('msg');
    final existing = _reconcile(
      sessionId,
      id,
      SessionPromptKind.user,
      delivery,
    );
    if (existing != null) {
      if (resume) {
        _markRestartWake(sessionId, id);
        _wakeExecution(sessionId);
      }
      return existing;
    }

    final revertSequence = _stagedRevertSequence(sessionId);
    final payload = _jsonMap(jsonEncode(await prepare(id)));
    if (payload['text'] is! String) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    if (_pendingFileRevert(sessionId) case final pending?) await pending;
    if (revertSequence != null) {
      // A prepared prompt commits its observed revert before inbox admission.
      // A later admission failure must not undo that durable history change.
      _transaction(() {
        if (_stagedRevertSequence(sessionId) == revertSequence) {
          _commitStagedRevert(sessionId);
        }
      });
    }
    final admitted = _admit(
      sessionId,
      id,
      SessionPromptKind.user,
      delivery,
      payload,
      wakeOnRestart: resume,
    );
    if (resume) _wakeExecution(sessionId);
    return admitted;
  }

  /// Records a synthetic notice without committing a staged revert. When
  /// staged, the notice stays pending until a clear or is discarded on commit.
  SessionAdmission synthetic({
    required String sessionId,
    String? messageId,
    SessionDelivery delivery = SessionDelivery.steer,
    bool resume = true,
    required String text,
    String? description,
    Map<String, Object?>? metadata,
  }) {
    final admitted = _admit(
      sessionId,
      messageId ?? _newId('msg'),
      SessionPromptKind.synthetic,
      delivery,
      {'text': text, 'description': ?description, 'metadata': ?metadata},
      wakeOnRestart: resume,
    );
    if (resume && stagedBoundary(sessionId) == null) {
      _markRestartWake(sessionId, admitted.id);
      _wakeExecution(sessionId);
    }
    return admitted;
  }

  /// Publishes a runner notice directly to the transcript without admitting
  /// or waking an inbox item, as for output-limit continuation.
  SessionEvent recordSynthetic(
    String sessionId,
    String text, {
    String? description,
    Map<String, Object?>? metadata,
  }) => _transaction(() {
    _requireSession(sessionId);
    return _publish(sessionId, SessionEventKind.synthetic, {
      'text': text,
      'description': ?description,
      'metadata': ?metadata,
    });
  });

  /// Active durable instructions prevent duplicate loads across reopen.
  /// The staged-away suffix is not active model history.
  Iterable<String> injectedFileInstructionPaths(String sessionId) sync* {
    final to = stagedBoundary(sessionId);
    final cutoff = to == null ? null : _boundary(sessionId, to);
    final rows = _db.select(
      'SELECT payload FROM session_message WHERE session_id = ? AND type = ? '
      '${cutoff == null ? '' : 'AND sequence < ? '}ORDER BY sequence',
      [sessionId, SessionMessageKind.synthetic.wire, ?cutoff],
    );
    for (final row in rows) {
      final payload = _jsonMap(row['payload'] as String);
      if (payload['metadata'] case {
        'instruction': {'paths': final List paths},
      }) {
        yield* paths.whereType<String>();
      }
    }
  }

  void _wakeExecution(String sessionId) =>
      SessionRunCoordinator._forSubmission(this, sessionId)?.wake(sessionId);

  // Control rows are not part of this prompt/synthetic inbox slice. Its
  // interrupt-continuation boundary can reach only pending steering prompts.
  bool _hasPendingSteer(String sessionId) =>
      _one(
        'SELECT 1 FROM session_inbox WHERE session_id = ? AND delivery = ? AND type <> ? LIMIT 1',
        [
          sessionId,
          SessionDelivery.steer.wire,
          SessionPromptKind.compaction.wire,
        ],
      ) !=
      null;

  SessionAdmission _admit(
    String sessionId,
    String id,
    SessionPromptKind kind,
    SessionDelivery delivery,
    Map<String, Object?> payload, {
    bool wakeOnRestart = false,
  }) => _transaction(() {
    _requireSession(sessionId);
    final existing = _reconcile(sessionId, id, kind, delivery);
    if (existing != null) return existing;
    final event = _publish(sessionId, SessionEventKind.inboxEnqueued, {
      'inboxID': id,
      if (wakeOnRestart) 'wakeOnRestart': true,
      'item': {
        'type': kind.wire,
        'delivery': delivery.wire,
        'payload': payload,
      },
    });
    return (
      sessionId: sessionId,
      id: id,
      createdMs: event.createdMs,
      kind: kind,
      delivery: delivery,
      payload: _jsonMap(jsonEncode(payload)),
    );
  });

  SessionAdmission? _reconcile(
    String sessionId,
    String id,
    SessionPromptKind kind,
    SessionDelivery delivery,
  ) {
    final pending = _one('SELECT * FROM session_inbox WHERE id = ?', [id]);
    final row =
        pending ?? _one('SELECT * FROM session_message WHERE id = ?', [id]);
    if (row == null) return null;
    if (row['session_id'] != sessionId || row['type'] != kind.wire) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    return _admission(row, pending == null ? delivery : _delivery(row));
  }

  /// Lists only pending input, in admission order.
  List<SessionAdmission> inbox(String sessionId) => List.unmodifiable(
    _inboxRows(sessionId).map((row) => _admission(row, _delivery(row))),
  );

  List<Row> _inboxRows(String sessionId) => _db.select(
    'SELECT * FROM session_inbox WHERE session_id = ? AND type <> ? ORDER BY enqueue_sequence',
    [sessionId, SessionPromptKind.compaction.wire],
  );

  /// Promote steers together, or one queued prompt at an input boundary with
  /// no steers. Control inputs are not part of this prompt-only slice.
  int promote(String sessionId, {required bool includeQueued}) {
    _requireSession(sessionId);
    final rows = _inboxRows(sessionId);
    final steers = rows.where((row) => _delivery(row) == SessionDelivery.steer);
    if (steers.isNotEmpty) return _deliver(sessionId, steers);
    if (rows.isEmpty || !includeQueued) return 0;
    final promoted = _deliver(sessionId, [rows.first]);
    // OpenCode re-plans after a queued input's publication for newly admitted steers.
    return promoted +
        _deliver(
          sessionId,
          _inboxRows(sessionId)
              .where((row) => _delivery(row) == SessionDelivery.steer),
        );
  }

  int _deliver(String sessionId, Iterable<Row> rows) {
    var count = 0;
    for (final row in rows) {
      final id = row['id'] as String;
      _transaction(() {
        if (_one(
              'SELECT id FROM session_inbox WHERE id = ? AND session_id = ?',
              [id, sessionId],
            ) ==
            null) {
          if (_one(
                'SELECT id FROM session_message WHERE id = ? AND session_id = ?',
                [id, sessionId],
              ) !=
              null) {
            return;
          }
          throw const AppError(AppErrorCode.invalidInput);
        }
        _publish(sessionId, SessionEventKind.inboxDelivered, {'inboxID': id});
      });
      count++;
    }
    return count;
  }

  /// Cancelling pending input does not interrupt an executing turn.
  void cancelInbox(String sessionId, String id) => _transaction(() {
    _publish(sessionId, SessionEventKind.inboxCancelled, {'inboxID': id});
  });

  /// Changes pending delivery without changing its admission order.
  void changeDelivery(String sessionId, String id, SessionDelivery delivery) {
    _transaction(() {
      _publish(sessionId, SessionEventKind.inboxDeliveryChanged, {
        'inboxID': id,
        'delivery': delivery.wire,
      });
    });
    if (delivery == SessionDelivery.steer) {
      _markRestartWake(sessionId, id);
      _wakeExecution(sessionId);
    }
  }

  String? stagedBoundary(String sessionId) =>
      _requireSession(sessionId)['revert_message_id'] as String?;

  // Use the Staged event identity, not just its target message: the same
  // message can be staged again while a preparation or a clear is in flight.
  int? _stagedRevertSequence(String sessionId) =>
      _one(
            'SELECT e.sequence FROM session_event e JOIN session s ON s.id = e.session_id '
            'WHERE s.id = ? AND s.revert_message_id IS NOT NULL AND e.type = ? '
            'ORDER BY e.sequence DESC LIMIT 1',
            [sessionId, SessionEventKind.revertStaged.wire],
          )?['sequence']
          as int?;

  static final _fileReverts = <(String, String), Completer<void>>{};

  Future<void>? _pendingFileRevert(String sessionId) =>
      _fileReverts[(_location, sessionId)]?.future;

  /// Hold this session's idle boundary while restoring its actual files.
  /// Other sessions and workspaces keep normal scheduling.
  Future<T> withFileRevert<T>(
    String sessionId,
    Future<T> Function() operation,
  ) async {
    _requireIdle(sessionId);
    final slot = (_location, sessionId);
    if (_fileReverts.containsKey(slot)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final released = _fileReverts[slot] = Completer<void>();
    try {
      return await operation();
    } finally {
      _fileReverts.remove(slot);
      released.complete();
    }
  }

  /// Identifies all user turns affected by a transcript/file rewind.
  List<String> fileRevertTurns(String sessionId, String messageId) {
    final cutoff = _boundary(sessionId, messageId);
    return List.unmodifiable(
      _db
          .select(
            'SELECT id FROM session_message WHERE session_id = ? AND type = ? '
            'AND sequence >= ? ORDER BY sequence',
            [sessionId, SessionMessageKind.user.wire, cutoff],
          )
          .map((row) => row['id'] as String),
    );
  }

  String? _stagedFileRevertIntent(String sessionId) {
    final sequence = _stagedRevertSequence(sessionId);
    if (sequence == null) return null;
    final data =
        _one(
              'SELECT data FROM session_event WHERE session_id = ? AND sequence = ?',
              [sessionId, sequence],
            )?['data']
            as String?;
    return data == null ? null : _jsonMap(data)['fileRevertIntent'] as String?;
  }

  /// Reconcile the private file ledger after an explicit or implicit prompt
  /// commit. An uncommitted/partially applied restore never appears here.
  Iterable<String> committedFileRevertIntents(String sessionId) sync* {
    for (final row in _db.select(
      'SELECT data FROM session_event WHERE session_id = ? AND type = ?',
      [sessionId, SessionEventKind.revertCommitted.wire],
    )) {
      if (_jsonMap(row['data'] as String)['fileRevertIntent']
          case final String id) {
        yield id;
      }
    }
  }

  /// Validates the boundary before the caller's restore work. Publication does
  /// not itself restore anything. The execution owner must be idle.
  Future<void> stageRevert(
    String sessionId,
    String messageId, {
    FutureOr<void> Function()? beforeStage,
    String? fileRevertIntent,
  }) async {
    _requireIdle(sessionId);
    _boundary(sessionId, messageId);
    if (beforeStage != null) await beforeStage();
    _transaction(() {
      _requireIdle(sessionId);
      _boundary(sessionId, messageId);
      _publish(sessionId, SessionEventKind.revertStaged, {
        'revert': {'messageID': messageId},
        'fileRevertIntent': ?fileRevertIntent,
      });
    });
  }

  /// Restores transcript visibility after the caller has cleared affected paths.
  Future<void> clearRevert(
    String sessionId, {
    FutureOr<void> Function()? beforeClear,
  }) async {
    _requireSession(sessionId);
    _requireIdle(sessionId);
    final sequence = _stagedRevertSequence(sessionId);
    if (sequence == null) {
      _wakeExecution(sessionId);
      return;
    }
    if (beforeClear != null) await beforeClear();
    final cleared = _transaction(() {
      if (_stagedRevertSequence(sessionId) != sequence) return false;
      _requireIdle(sessionId);
      _publish(sessionId, SessionEventKind.revertCleared, {});
      return true;
    });
    if (cleared) _wakeExecution(sessionId);
  }

  /// Deletes projected messages and pending input at or after the boundary.
  /// Keeps the existing durable log and never rewrites file or Git state.
  void commitRevert(String sessionId) {
    _requireIdle(sessionId);
    if (_pendingFileRevert(sessionId) != null) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    _transaction(() => _commitStagedRevert(sessionId));
  }

  void _commitStagedRevert(String sessionId) {
    final to = stagedBoundary(sessionId);
    if (to != null) {
      _publish(sessionId, SessionEventKind.revertCommitted, {
        'to': to,
        'fileRevertIntent': ?_stagedFileRevertIntent(sessionId),
      });
    }
  }

  /// Reads visible transcript, optionally including the staged-away suffix.
  List<SessionMessage> messages(
    String sessionId, {
    bool includeStaged = false,
  }) {
    final to = includeStaged ? null : stagedBoundary(sessionId);
    final cutoff = to == null ? null : _boundary(sessionId, to);
    final parts = _readAssistantParts(sessionId, cutoff);
    return List.unmodifiable(
      _db
          .select(
            'SELECT * FROM session_message WHERE session_id = ? '
            '${cutoff == null ? '' : 'AND sequence < ? '}ORDER BY sequence',
            [sessionId, ?cutoff],
          )
          .map(
            (row) => (
              id: row['id'] as String,
              sequence: row['sequence'] as int,
              createdMs: row['created_ms'] as int,
              kind: SessionMessageKind.values.firstWhere(
                (kind) => kind.wire == row['type'],
              ),
              payload: _messagePayload(row, parts[row['id']]),
            ),
          ),
    );
  }

  /// The last admitted user message before this assistant step. A synthetic
  /// notice cannot own file mutations; a promoted steer is a new user turn.
  String? fileMutationTurn(String sessionId, String assistantMessageId) =>
      _one(
            'SELECT u.id FROM session_message a JOIN session_message u '
            'ON u.session_id = a.session_id AND u.sequence < a.sequence '
            'WHERE a.session_id = ? AND a.id = ? AND a.type = ? AND u.type = ? '
            'ORDER BY u.sequence DESC LIMIT 1',
            [
              sessionId,
              assistantMessageId,
              SessionMessageKind.assistant.wire,
              SessionMessageKind.user.wire,
            ],
          )?['id']
          as String?;

  /// Reads events after an exclusive session sequence; -1 includes creation.
  List<SessionEvent> events(
    String sessionId, {
    int afterSequence = -1,
  }) => List.unmodifiable(
    _db
        .select(
          'SELECT * FROM session_event WHERE session_id = ? AND sequence > ? '
          'ORDER BY sequence',
          [sessionId, afterSequence],
        )
        .map(
          (row) => (
            id: row['event_id'] as String,
            sequence: row['sequence'] as int,
            createdMs: row['created_ms'] as int,
            kind: SessionEventKind.values.firstWhere(
              (kind) => kind.wire == row['type'],
            ),
            data: _jsonMap(row['data'] as String),
          ),
        ),
  );

  /// Must run inside the same transaction as projection and any local
  /// operational commit, such as taking or releasing an execution claim.
  SessionEvent _publish(
    String sessionId,
    SessionEventKind kind,
    Map<String, Object?> data, {
    void Function(SessionEvent)? commit,
  }) {
    final sequence =
        _db
                .select(
                  'SELECT COALESCE(MAX(sequence), -1) + 1 FROM session_event WHERE session_id = ?',
                  [sessionId],
                )
                .single
                .values
                .first
            as int;
    final event = (
      id: _newId('evt'),
      sequence: sequence,
      createdMs: _clock().millisecondsSinceEpoch,
      kind: kind,
      data: data,
    );
    _project(sessionId, event);
    commit?.call(event);
    _db.execute(
      'INSERT INTO session_event (session_id, sequence, event_id, type, created_ms, data) VALUES (?, ?, ?, ?, ?, ?)',
      [
        sessionId,
        sequence,
        event.id,
        kind.wire,
        event.createdMs,
        jsonEncode(data),
      ],
    );
    return event;
  }

  void _project(String sessionId, SessionEvent event) {
    final data = event.data;
    switch (event.kind) {
      case SessionEventKind.compactionUsage:
        break;
      case SessionEventKind.compactionStarted:
      case SessionEventKind.compactionEnded:
      case SessionEventKind.compactionFailed:
        _projectCompaction(sessionId, event);
      case SessionEventKind.created:
        _db.execute('INSERT INTO session (id, workspace_id) VALUES (?, ?)', [
          sessionId,
          data['workspaceId'],
        ]);
      case SessionEventKind.inboxEnqueued:
        final item = data['item'] as Map<String, Object?>;
        _db.execute(
          'INSERT INTO session_inbox (id, session_id, type, delivery, enqueue_sequence, created_ms, payload, wake_on_restart) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          [
            data['inboxID'],
            sessionId,
            item['type'],
            item['delivery'],
            event.sequence,
            event.createdMs,
            jsonEncode(item['payload']),
            data['wakeOnRestart'] == true ? 1 : 0,
          ],
        );
      case SessionEventKind.inboxDelivered:
        final id = data['inboxID'];
        final row = _one(
          'SELECT * FROM session_inbox WHERE id = ? AND session_id = ?',
          [id, sessionId],
        )!;
        _db.execute('DELETE FROM session_inbox WHERE id = ?', [id]);
        _db.execute(
          'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload) VALUES (?, ?, ?, ?, ?, ?)',
          [
            id,
            sessionId,
            row['type'],
            event.sequence,
            event.createdMs,
            row['payload'],
          ],
        );
      case SessionEventKind.inboxCancelled:
        _db.execute(
          'DELETE FROM session_inbox WHERE id = ? AND session_id = ?',
          [data['inboxID'], sessionId],
        );
        _requireOneInboxChange();
      case SessionEventKind.inboxDeliveryChanged:
        _db.execute(
          'UPDATE session_inbox SET delivery = ? WHERE id = ? AND session_id = ? AND delivery <> ?',
          [data['delivery'], data['inboxID'], sessionId, data['delivery']],
        );
        _requireOneInboxChange();
      case SessionEventKind.synthetic:
        _db.execute(
          'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload) VALUES (?, ?, ?, ?, ?, ?)',
          [
            event.id.replaceFirst('evt_', 'msg_'),
            sessionId,
            SessionMessageKind.synthetic.wire,
            event.sequence,
            event.createdMs,
            jsonEncode(data),
          ],
        );
      case SessionEventKind.executionStarted:
        _db.execute('UPDATE session SET time_busy = ? WHERE id = ?', [
          event.createdMs,
          sessionId,
        ]);
      case SessionEventKind.executionSucceeded:
        _projectIdle(sessionId, event, SessionExecutionOutcome.succeeded);
      case SessionEventKind.executionFailed:
        _projectIdle(sessionId, event, SessionExecutionOutcome.failed);
      case SessionEventKind.executionInterrupted:
        if (data['reason'] != SessionInterruptionReason.shutdown.wire) {
          _projectIdle(sessionId, event, SessionExecutionOutcome.interrupted);
        } else {
          _clearAssistantRetry(_latestAssistant(sessionId));
        }
      case SessionEventKind.stepStarted:
      case SessionEventKind.stepFirstToken:
      case SessionEventKind.stepStreamed:
      case SessionEventKind.stepEnded:
      case SessionEventKind.stepFailed:
      case SessionEventKind.retryScheduled:
      case SessionEventKind.textStarted:
      case SessionEventKind.textEnded:
      case SessionEventKind.reasoningStarted:
      case SessionEventKind.reasoningEnded:
      case SessionEventKind.toolInputStarted:
      case SessionEventKind.toolInputEnded:
      case SessionEventKind.toolCalled:
      case SessionEventKind.toolDurable:
      case SessionEventKind.toolSuccess:
      case SessionEventKind.toolFailed:
        _projectAssistant(sessionId, event);
      case SessionEventKind.revertStaged:
        final revert = data['revert'] as Map<String, Object?>;
        _db.execute('UPDATE session SET revert_message_id = ? WHERE id = ?', [
          revert['messageID'],
          sessionId,
        ]);
      case SessionEventKind.revertCleared:
        _db.execute(
          'UPDATE session SET revert_message_id = NULL WHERE id = ?',
          [sessionId],
        );
      case SessionEventKind.revertCommitted:
        final cutoff = _boundary(sessionId, data['to'] as String);
        _db.execute(
          'DELETE FROM session_message WHERE session_id = ? AND sequence >= ?',
          [sessionId, cutoff],
        );
        _db.execute(
          'DELETE FROM session_inbox WHERE session_id = ? AND enqueue_sequence >= ?',
          [sessionId, cutoff],
        );
        _db.execute(
          'UPDATE session SET revert_message_id = NULL WHERE id = ?',
          [sessionId],
        );
        _refreshTerminalSummary(sessionId, advance: false);
    }
  }

  void _requireOneInboxChange() {
    if (_db.updatedRows != 1) throw const AppError(AppErrorCode.invalidInput);
  }

  int _boundary(String sessionId, String messageId) {
    final row = _one(
      'SELECT sequence FROM session_message WHERE id = ? AND session_id = ?',
      [messageId, sessionId],
    );
    if (row == null) throw const AppError(AppErrorCode.invalidInput);
    return row['sequence'] as int;
  }

  Row? _session(String id) => _one('SELECT * FROM session WHERE id = ?', [id]);

  Row _requireSession(String id) =>
      _session(id) ?? (throw const AppError(AppErrorCode.invalidInput));

  Row? _one(String sql, List<Object?> params) =>
      _db.select(sql, params).firstOrNull;

  T _transaction<T>(T Function() work) {
    try {
      _db.execute('BEGIN IMMEDIATE');
      try {
        final result = work();
        _db.execute('COMMIT');
        return result;
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }
    } on SqliteException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  static Map<String, Object?> _jsonMap(String value) =>
      Map.unmodifiable(jsonDecode(value) as Map<String, dynamic>);

  static SessionPromptKind _kind(Row row) =>
      SessionPromptKind.values.firstWhere((kind) => kind.wire == row['type']);

  static SessionDelivery _delivery(Row row) =>
      SessionDelivery.values.firstWhere((mode) => mode.wire == row['delivery']);

  static SessionAdmission _admission(Row row, SessionDelivery delivery) => (
    sessionId: row['session_id'] as String,
    id: row['id'] as String,
    kind: _kind(row),
    delivery: delivery,
    createdMs: row['created_ms'] as int,
    payload: _jsonMap(row['payload'] as String),
  );

  static String _newId(String prefix) {
    final random = Random.secure();
    final hex = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return '${prefix}_$hex';
  }
}
