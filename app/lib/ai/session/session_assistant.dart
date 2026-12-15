// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/{message-updater,projector}.ts and runner/publish-stream-event.ts.
part of 'session_store.dart';

/// Identifies the publisher of one step. A step retry can reuse the assistant
/// message ID but receives a new durable Started sequence.
typedef SessionAssistantStep = ({
  String sessionId,
  String assistantMessageId,
  int startedSequence,
});

enum _PartKind {
  text('text'),
  reasoning('reasoning'),
  tool('tool');

  const _PartKind(this.wire);
  final String wire;
}

enum _ToolStatus {
  streaming('streaming'),
  running('running'),
  completed('completed'),
  error('error');

  const _ToolStatus(this.wire);
  final String wire;
}

extension SessionAssistantProjection on OpenCodeSessionStore {
  /// Append the canonical Step.Started event and bind later events to this
  /// publisher. [dispatchedAt] records request dispatch, not first output.
  SessionAssistantStep startAssistantStep({
    required String sessionId,
    required String assistantMessageId,
    required String agent,
    required Map<String, Object?> model,
    required DateTime dispatchedAt,
    String? snapshot,
    Map<String, Object?>? metadata,
  }) => _transaction(() {
    _requireSession(sessionId);
    final event = _publish(sessionId, SessionEventKind.stepStarted, {
      'assistantMessageID': assistantMessageId,
      'agent': agent,
      'model': model,
      'started': dispatchedAt.millisecondsSinceEpoch,
      'snapshot': ?snapshot,
      'metadata': ?metadata,
    });
    return (
      sessionId: sessionId,
      assistantMessageId: assistantMessageId,
      startedSequence: event.sequence,
    );
  });

  /// Apply one canonical, durable assistant event. Live deltas and progress
  /// are not durable kinds; Ended and terminal payloads must be self-contained.
  /// Returns null if the message was reverted or a retry replaced this step.
  SessionEvent? recordAssistantEvent(
    SessionAssistantStep step,
    SessionEventKind kind, [
    Map<String, Object?> fields = const {},
  ]) {
    if (!kind._assistant || kind == SessionEventKind.stepStarted) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    return _transaction(() {
      final row = _assistantRow(step.sessionId, step.assistantMessageId);
      if (row?['assistant_started_sequence'] != step.startedSequence) {
        return null;
      }
      final data = {...fields, 'assistantMessageID': step.assistantMessageId};
      _validateAssistantEvent(kind, data);
      return _publish(step.sessionId, kind, data);
    });
  }

  // The upstream bus decodes typed event payloads before projection. Check
  // the required fields of this storage entry point, not model/provider policy.
  void _validateAssistantEvent(
    SessionEventKind kind,
    Map<String, Object?> data,
  ) {
    final ordinal = data['ordinal'];
    final content = data['content'];
    final valid = switch (kind) {
      SessionEventKind.textStarted ||
      SessionEventKind.reasoningStarted => ordinal is int && ordinal >= 0,
      SessionEventKind.textEnded || SessionEventKind.reasoningEnded =>
        ordinal is int && ordinal >= 0 && data['text'] is String,
      SessionEventKind.toolInputStarted =>
        data['id'] is String && data['name'] is String,
      SessionEventKind.toolInputEnded =>
        data['id'] is String && data['text'] is String,
      SessionEventKind.toolCalled =>
        data['id'] is String &&
            data['input'] is Map &&
            data['executed'] is bool,
      SessionEventKind.toolDurable =>
        data['id'] is String && data.containsKey('data'),
      SessionEventKind.toolSuccess =>
        data['id'] is String &&
            data['executed'] is bool &&
            content is List &&
            content.isNotEmpty,
      SessionEventKind.toolFailed =>
        data['id'] is String &&
            data['executed'] is bool &&
            data['error'] is Map &&
            (content == null || content is List && content.isNotEmpty),
      SessionEventKind.stepEnded =>
        data['finish'] is String &&
            data['cost'] is num &&
            data['tokens'] is Map,
      SessionEventKind.stepFailed => data['error'] is Map,
      SessionEventKind.retryScheduled =>
        data['attempt'] is int && data['at'] is int && data['error'] is Map,
      _ => true,
    };
    if (!valid) throw const AppError(AppErrorCode.invalidInput);
  }

  Row? _assistantRow(String sessionId, String id) => _one(
    'SELECT * FROM session_message WHERE session_id = ? AND id = ? AND type = ?',
    [sessionId, id, SessionMessageKind.assistant.wire],
  );

  Row? _latestAssistant(String sessionId) => _one(
    'SELECT * FROM session_message WHERE session_id = ? AND type = ? '
    'ORDER BY sequence DESC LIMIT 1',
    [sessionId, SessionMessageKind.assistant.wire],
  );

  Map<String, List<Map<String, Object?>>> _readAssistantParts(
    String sessionId,
    int? cutoff,
  ) {
    final parts = <String, List<Map<String, Object?>>>{};
    final through = cutoff == null ? '' : 'AND message.sequence < ? ';
    for (final row in _db.select(
      'SELECT part.message_id, part.data FROM session_part AS part '
      'JOIN session_message AS message ON message.id = part.message_id '
      'WHERE part.session_id = ? ${through}ORDER BY message.sequence, part.ordinal',
      [sessionId, ?cutoff],
    )) {
      parts
          .putIfAbsent(row['message_id'] as String, () => [])
          .add(OpenCodeSessionStore._jsonMap(row['data'] as String));
    }
    return parts;
  }

  Map<String, Object?> _messagePayload(
    Row row,
    List<Map<String, Object?>>? parts,
  ) {
    final envelope = OpenCodeSessionStore._jsonMap(row['payload'] as String);
    if (row['type'] != SessionMessageKind.assistant.wire) return envelope;
    return Map.unmodifiable({
      ...envelope,
      'content': List.unmodifiable(parts ?? const []),
    });
  }

  Map<String, Object?> _assistantData(Row row) =>
      Map.of(OpenCodeSessionStore._jsonMap(row['payload'] as String));

  Map<String, Object?> _partData(Row row) =>
      Map.of(OpenCodeSessionStore._jsonMap(row['data'] as String));

  Map<String, Object?> _time(Map<String, Object?> payload) =>
      Map.of(payload['time'] as Map<String, Object?>);

  void _writeAssistant(Row row, Map<String, Object?> data) => _db.execute(
    'UPDATE session_message SET payload = ? WHERE session_id = ? AND id = ?',
    [jsonEncode(data), row['session_id'], row['id']],
  );

  void _clearAssistantRetry(Row? row) {
    if (row == null) return;
    final data = _assistantData(row);
    if (data.remove('retry') == null) return;
    _writeAssistant(row, data);
  }

  void _settleCurrentAssistant(String sessionId, SessionEvent event) {
    final row = _latestAssistant(sessionId);
    if (row == null) return;
    final data = _assistantData(row);
    final time = _time(data);
    var changed = data.remove('retry') != null;
    if (time['completed'] == null) {
      data['time'] = {...time, 'completed': event.createdMs};
      data['finish'] ??= 'error';
      data['error'] ??=
          event.data['error'] ??
          {'type': 'aborted', 'message': 'Step interrupted'};
      changed = true;
    }
    if (changed) _writeAssistant(row, data);
  }

  void _startAssistant(
    String sessionId,
    SessionEvent event,
    String id,
    Row? row,
  ) {
    final started = event.data['started'] as int;
    if (row != null) {
      // Retry of this same message preserves its sequence and previous parts.
      final data = _assistantData(row);
      data
        ..['agent'] = event.data['agent']
        ..['model'] = event.data['model']
        ..['time'] = {'created': started}
        ..remove('retry')
        ..remove('error')
        ..remove('finish')
        ..remove('rawFinish')
        ..remove('native');
      if (event.data['snapshot'] case final String start) {
        data['snapshot'] = {
          ...?data['snapshot'] as Map<String, Object?>?,
          'start': start,
        };
      }
      _db.execute(
        'UPDATE session_message SET payload = ?, created_ms = ?, assistant_started_sequence = ? '
        'WHERE id = ? AND session_id = ?',
        [jsonEncode(data), started, event.sequence, id, sessionId],
      );
      return;
    }
    final latest = _latestAssistant(sessionId);
    if (latest != null) {
      final previous = _assistantData(latest);
      final time = _time(previous);
      if (time['completed'] == null) {
        previous
          ..remove('retry')
          ..['time'] = {...time, 'completed': event.createdMs};
        _writeAssistant(latest, previous);
      } else {
        _clearAssistantRetry(latest);
      }
    }
    _db.execute(
      'INSERT INTO session_message (id, session_id, type, sequence, created_ms, payload, assistant_started_sequence) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        id,
        sessionId,
        SessionMessageKind.assistant.wire,
        event.sequence,
        started,
        jsonEncode({
          'agent': event.data['agent'],
          'model': event.data['model'],
          'metadata': ?event.data['metadata'],
          'time': {'created': started},
          if (event.data['snapshot'] case final String start)
            'snapshot': {'start': start},
        }),
        event.sequence,
      ],
    );
  }

  void _projectAssistant(String sessionId, SessionEvent event) {
    final fields = event.data;
    final id = fields['assistantMessageID'] as String;
    final row = _assistantRow(sessionId, id);
    final kind = event.kind;
    if (kind == SessionEventKind.stepStarted) {
      _startAssistant(sessionId, event, id, row);
      return;
    }
    if (row == null) return;
    switch (kind) {
      case SessionEventKind.stepFirstToken:
      case SessionEventKind.stepStreamed:
      case SessionEventKind.stepEnded:
      case SessionEventKind.stepFailed:
      case SessionEventKind.retryScheduled:
        _updateAssistantStep(row, event);
      case SessionEventKind.textStarted:
      case SessionEventKind.reasoningStarted:
        final reasoning = kind == SessionEventKind.reasoningStarted;
        _appendAssistantPart(
          row,
          reasoning ? _PartKind.reasoning : _PartKind.text,
          {
            'text': '',
            if (reasoning) 'time': {'created': event.createdMs},
            if (reasoning && fields['native'] != null)
              'native': fields['native'],
          },
          streamOrdinal: fields['ordinal'] as int,
        );
      case SessionEventKind.textEnded:
      case SessionEventKind.reasoningEnded:
        _endAssistantText(row, event, kind == SessionEventKind.reasoningEnded);
      case SessionEventKind.toolInputStarted:
        _appendAssistantPart(row, _PartKind.tool, {
          'id': fields['id'],
          'name': fields['name'],
          'time': {'created': event.createdMs},
          'state': {'status': _ToolStatus.streaming.wire, 'input': ''},
        }, callId: fields['id'] as String);
      case SessionEventKind.toolInputEnded:
      case SessionEventKind.toolCalled:
      case SessionEventKind.toolDurable:
      case SessionEventKind.toolSuccess:
      case SessionEventKind.toolFailed:
        _updateAssistantTool(row, event);
      default:
        throw StateError('Not an assistant projection event');
    }
  }

  void _updateAssistantStep(Row row, SessionEvent event) {
    final data = _assistantData(row);
    final time = _time(data);
    final fields = event.data;
    switch (event.kind) {
      case SessionEventKind.stepFirstToken:
        time['firstToken'] = event.createdMs;
      case SessionEventKind.stepStreamed:
        time['streamed'] = event.createdMs;
      case SessionEventKind.retryScheduled:
        data['retry'] = {
          'attempt': fields['attempt'],
          'at': fields['at'],
          'error': fields['error'],
        };
      case SessionEventKind.stepEnded:
      case SessionEventKind.stepFailed:
        final failed = event.kind == SessionEventKind.stepFailed;
        // Asymmetric upstream terminals: a late failure cannot replace a
        // completed projection, but an Ended event still supplies final data.
        if (failed && time['completed'] != null) return;
        time['completed'] = event.createdMs;
        data['finish'] = fields['finish'] ?? 'error';
        for (final key in ['rawFinish', 'native']) {
          if (fields[key] case final Object value) {
            data[key] = value;
          } else {
            data.remove(key);
          }
        }
        if (failed) {
          data['error'] = fields['error'];
          data.remove('retry');
        }
        if (fields['cost'] != null && fields['tokens'] != null) {
          data['cost'] = fields['cost'];
          data['tokens'] = fields['tokens'];
        }
        if (fields['snapshot'] != null || fields['files'] != null) {
          data['snapshot'] = {
            'start': ?(data['snapshot'] as Map<String, Object?>?)?['start'],
            'end': ?fields['snapshot'],
            'files': ?fields['files'],
          };
        }
      default:
        throw StateError('Not an assistant step event');
    }
    data['time'] = time;
    _writeAssistant(row, data);
  }

  void _appendAssistantPart(
    Row row,
    _PartKind kind,
    Map<String, Object?> data, {
    int? streamOrdinal,
    String? callId,
  }) {
    final ordinal = _one(
      'SELECT COALESCE(MAX(ordinal) + 1, 0) AS ordinal FROM session_part WHERE message_id = ?',
      [row['id']],
    )!['ordinal'];
    _db.execute(
      'INSERT INTO session_part '
      '(message_id, session_id, ordinal, type, started_sequence, stream_ordinal, call_id, data) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        row['id'],
        row['session_id'],
        ordinal,
        kind.wire,
        row['assistant_started_sequence'],
        streamOrdinal,
        callId,
        jsonEncode({'type': kind.wire, ...data}),
      ],
    );
  }

  Row? _assistantPart(
    Row owner,
    _PartKind kind, {
    String? callId,
    int? streamOrdinal,
  }) {
    final identity = callId == null ? 'stream_ordinal' : 'call_id';
    return _one(
      'SELECT * FROM session_part WHERE session_id = ? AND message_id = ? '
      'AND started_sequence = ? AND type = ? AND $identity = ? '
      'ORDER BY ordinal DESC LIMIT 1',
      [
        owner['session_id'],
        owner['id'],
        owner['assistant_started_sequence'],
        kind.wire,
        callId ?? streamOrdinal,
      ],
    );
  }

  void _writePart(Row row, Map<String, Object?> data, {int? completedMs}) =>
      _db.execute(
        'UPDATE session_part SET data = ?, completed_ms = ? WHERE message_id = ? AND ordinal = ?',
        [jsonEncode(data), completedMs, row['message_id'], row['ordinal']],
      );

  void _endAssistantText(Row owner, SessionEvent event, bool reasoning) {
    final row = _assistantPart(
      owner,
      reasoning ? _PartKind.reasoning : _PartKind.text,
      streamOrdinal: event.data['ordinal'] as int,
    );
    if (row == null || row['completed_ms'] != null) return;
    final data = _partData(row)..['text'] = event.data['text'];
    if (reasoning) {
      data['time'] = {..._time(data), 'completed': event.createdMs};
    }
    if (event.data['native'] case final Object native) {
      data['native'] = native;
    }
    _writePart(row, data, completedMs: event.createdMs);
  }

  void _updateAssistantTool(Row owner, SessionEvent event) {
    final fields = event.data;
    final row = _assistantPart(
      owner,
      _PartKind.tool,
      callId: fields['id'] as String,
    );
    if (row == null) return;
    final data = _partData(row);
    final state = Map<String, Object?>.of(
      data['state'] as Map<String, Object?>,
    );
    final streaming = state['status'] == _ToolStatus.streaming.wire;
    final running = state['status'] == _ToolStatus.running.wire;
    int? completedMs;
    switch (event.kind) {
      case SessionEventKind.toolInputEnded:
        if (!streaming) return;
        state['input'] = fields['text'];
        data['state'] = state;
      case SessionEventKind.toolCalled:
        if (!streaming) return;
        data['executed'] = fields['executed'];
        if (fields['native'] case final Object native) {
          data['native'] = native;
        } else {
          data.remove('native');
        }
        data['time'] = {..._time(data), 'ran': event.createdMs};
        data['state'] = {
          'status': _ToolStatus.running.wire,
          'input': fields['input'],
          'metadata': <String, Object?>{},
        };
      case SessionEventKind.toolDurable:
        if (!running) return;
        state['data'] = fields['data'];
        data['state'] = state;
      case SessionEventKind.toolSuccess:
      case SessionEventKind.toolFailed:
        final failed = event.kind == SessionEventKind.toolFailed;
        if (!(running || failed && streaming)) return;
        completedMs = event.createdMs;
        data['time'] = {..._time(data), 'completed': completedMs};
        data['executed'] =
            fields['executed'] == true || data['executed'] == true;
        if (fields['native'] case final Map<String, Object?> native) {
          data['native'] = {
            ...?data['native'] as Map<String, Object?>?,
            ...native,
          };
        }
        data['state'] = {
          'status': (failed ? _ToolStatus.error : _ToolStatus.completed).wire,
          'input': streaming ? <String, Object?>{} : state['input'],
          if (failed) 'error': fields['error'],
          'content': ?fields['content'],
          'metadata': ?fields['metadata'],
        };
      default:
        throw StateError('Not a tool projection event');
    }
    _writePart(row, data, completedMs: completedMs);
  }
}
