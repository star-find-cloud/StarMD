// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/runner/to-llm-message.ts:123–254,274–310.
part of 'session_runner.dart';

SessionModelMessage _textMessage(String role, String text) =>
    SessionModelMessage(
      role: role,
      content: [
        {'type': 'text', 'text': text},
      ],
    );

Iterable<SessionModelMessage> _lowerHistory(
  List<SessionMessage> history,
  SessionModelRef model,
) sync* {
  yield* _priorCompactionInstructions(history);
  for (final entry in _compactionEntries(history, model)) {
    yield* entry.messages;
  }
}

int _checkpointIndex(List<SessionMessage> history) => history.lastIndexWhere(
  (entry) =>
      entry.kind == SessionMessageKind.compaction &&
      entry.payload['status'] == 'completed' &&
      entry.payload['summary'] is String,
);

// Unlike the retained conversation, previously loaded project instructions
// remain effective in their original trusted instruction wrapper.
Iterable<SessionModelMessage> _priorCompactionInstructions(
  List<SessionMessage> history,
) sync* {
  final boundary = _checkpointIndex(history);
  if (boundary < 0) return;
  for (final entry in history.take(boundary)) {
    if (isOpenCodeCompactionInstruction(entry)) {
      yield _textMessage('user', entry.payload['text'] as String);
    }
  }
}

List<SessionCompactionEntry> _compactionEntries(
  List<SessionMessage> history,
  SessionModelRef model,
) {
  final boundary = _checkpointIndex(history);
  return [
    if (boundary >= 0) _checkpointEntry(history, boundary),
    for (final entry in history.skip(boundary + 1))
      if (entry.kind != SessionMessageKind.idle &&
          entry.kind != SessionMessageKind.compaction)
        (
          record: entry,
          messages: _lowerEntry(entry, model).toList(growable: false),
          recent: _recentCompactionText(entry),
        ),
  ];
}

SessionCompactionEntry _checkpointEntry(List<SessionMessage> history, int at) {
  final entry = history[at];
  final keepId = entry.payload['keepID'];
  final keepAt = history.indexWhere((message) => message.id == keepId);
  final recent = keepAt >= 0 && keepAt < at
      ? history
            .getRange(keepAt, at)
            .map(_recentCompactionText)
            .where((text) => text.isNotEmpty)
            .join('\n\n')
      : '';
  return (
    record: entry,
    messages: [
      _textMessage(
        'user',
        openCodeCompactionCheckpoint(
          entry.payload['summary'] as String,
          recent: recent,
        ),
      ),
    ],
    recent: recent,
  );
}

Iterable<SessionModelMessage> _lowerEntry(
  SessionMessage entry,
  SessionModelRef model,
) sync* {
  switch (entry.kind) {
    case SessionMessageKind.idle:
    case SessionMessageKind.compaction:
      break;
    case SessionMessageKind.synthetic:
      yield _textMessage('user', entry.payload['text'] as String);
    case SessionMessageKind.user:
      final text = entry.payload['text'] as String;
      final content = [
        for (final skill in (entry.payload['skills'] as List? ?? const []))
          if ((skill as Map)['text'] case final String text)
            {'type': 'text', 'text': text},
        if (text.isNotEmpty) {'type': 'text', 'text': text},
        ..._textAttachments(entry.payload['files'] as List? ?? const []),
      ];
      if (content.isNotEmpty) {
        yield SessionModelMessage(role: 'user', content: content);
      }
    case SessionMessageKind.assistant:
      yield* _lowerAssistant(entry.payload, model);
  }
}

// Port of recent-text.ts: keep references, serialize calls and terminal
// results as inert text, and never re-open any file to create the checkpoint.
String _recentCompactionText(SessionMessage entry) => switch (entry.kind) {
  SessionMessageKind.compaction || SessionMessageKind.idle => '',
  SessionMessageKind.synthetic =>
    isOpenCodeCompactionInstruction(entry)
        ? ''
        : '[Synthetic context]: ${entry.payload['text']}',
  SessionMessageKind.user => [
    for (final skill
        in (entry.payload['skills'] as List? ?? const []).whereType<Map>())
      if (skill['text'] case final String text)
        '[Skill activated: ${skill['name']}]\n$text',
    '[User]: ${entry.payload['text']}',
    for (final file
        in (entry.payload['files'] as List? ?? const []).whereType<Map>())
      '[Attached ${file['mime']}: ${file['name'] ?? (file['source'] as Map?)?['uri'] ?? 'inline attachment'}]',
  ].join('\n'),
  SessionMessageKind.assistant => [
    for (final part in (entry.payload['content'] as List).whereType<Map>())
      if (part['type'] == 'text')
        '[Assistant]: ${part['text']}'
      else if (part['type'] == 'tool')
        ..._recentCompactionTool(part),
  ].join('\n'),
};

Iterable<String> _recentCompactionTool(Map part) sync* {
  final state = part['state'] as Map;
  final input = state['input'];
  yield '[Assistant tool call]: ${part['name']}(${input is String ? input : jsonEncode(input)})';
  if (state['status'] == 'completed') {
    final text = openCodeCompactionToolText(state['content']);
    final prefix = String.fromCharCodes(text.runes.take(1250));
    yield '[Tool result]: $prefix${prefix.length < text.length ? '\n[truncated]' : ''}';
  } else if (state['status'] == 'error') {
    final error = state['error'] as Map;
    yield '[Tool error]: ${error['message']}';
  }
}

extension _RunnerCompaction on OpenCodeSessionRunner {
  Future<SessionCompactionOutcome> _compactSession({
    required String sessionId,
    required SessionRunnerSelection selection,
    required SessionRunCancellation cancellation,
    required SessionCompactionTrigger trigger,
    String? inputId,
  }) async {
    const skipped = (status: SessionCompactionStatus.skipped, error: null);
    final manual = trigger == SessionCompactionTrigger.manual;
    if (!manual && selection.compaction == null) return skipped;
    final settings = selection.compaction ?? const SessionCompactionSettings();
    if (!manual && !settings.auto) return skipped;

    String? checkpoint;
    final spent = _CompactionSpending();
    try {
      cancellation.check();
      final raw = _store.messages(sessionId);
      if (manual) {
        checkpoint = _store.beginCompaction(
          sessionId,
          reason: trigger.name,
          inputId: inputId,
        );
      }
      final history = _compactionEntries(raw, selection.model);
      final system = [
        ...(selection.system ??
            [
              _textMessage(
                'system',
                openCodeSystemPrompt(selection.tools.map((t) => t.name)),
              ),
            ]),
        ..._priorCompactionInstructions(raw),
      ];
      final estimate = OpenCodeSessionCompaction.estimate(
        history,
        system,
        selection.tools,
        selection.model,
      );
      if (!OpenCodeSessionCompaction.due(
        trigger,
        settings,
        history,
        estimate,
      )) {
        return skipped;
      }
      final id = checkpoint ??= _store.beginCompaction(
        sessionId,
        reason: trigger.name,
      );
      final policy = _SessionRetry(_clock, _retryRandom);
      final summary = await OpenCodeSessionCompaction(_stream).summarize(
        sessionId: sessionId,
        checkpointId: id,
        agent: selection.agent,
        model: selection.model,
        cancellation: cancellation,
        history: history,
        system: system,
        tools: selection.tools,
        settings: settings,
        trigger: trigger,
        estimate: estimate,
        effort: selection.effort,
        retry: (error) async {
          final decision = policy.decide(error, started: false);
          if (decision == null) return false;
          await _waitForRetry(decision.delay, cancellation);
          return true;
        },
        onUsage: spent.add,
        onDelta: (text) => _onLiveDelta?.call((
          sessionId: sessionId,
          assistantMessageId: id,
          kind: 'compaction',
          callId: null,
          ordinal: 0,
          text: text,
        )),
      );
      cancellation.check();
      _store.completeCompaction(
        sessionId,
        id,
        summary: summary.text,
        keepId: summary.keepId,
        model: {
          'providerID': selection.model.providerId,
          'id': selection.model.id,
        },
        usage: spent.usage,
        cost: spent.cost,
      );
      return (status: SessionCompactionStatus.completed, error: null);
    } catch (error, stack) {
      final reason =
          cancellation.reason ??
          (error is SessionRunInterrupted ? error.reason : null);
      if (reason != null) {
        if (checkpoint != null &&
            reason != SessionInterruptionReason.shutdown) {
          _store.failCompaction(
            sessionId,
            checkpoint,
            error: const {
              'type': 'compaction.interrupted',
              'message': 'Compaction was interrupted',
            },
            usage: spent.usage,
            cost: spent.cost,
          );
        }
        Error.throwWithStackTrace(SessionRunInterrupted(reason), stack);
      }
      // A failed SQLite publication is not a generation error. Never try to
      // replace a possibly committed record with a fabricated stream failure.
      if (error is AppError) rethrow;
      final failure = error is SessionRunFailure
          ? error.error
          : const <String, Object?>{
              'type': 'compaction.failed',
              'message': 'Compaction generation failed',
            };
      if (checkpoint != null) {
        _store.failCompaction(
          sessionId,
          checkpoint,
          error: failure,
          usage: spent.usage,
          cost: spent.cost,
        );
      }
      return (status: SessionCompactionStatus.failed, error: failure);
    }
  }
}

final class _CompactionSpending {
  int _input = 0, _output = 0, _reasoning = 0, _read = 0, _write = 0;
  bool _present = false;
  num cost = 0;

  Map<String, Object?>? get usage => !_present
      ? null
      : {
          'input': _input,
          'output': _output,
          'reasoning': _reasoning,
          'cache': {'read': _read, 'write': _write},
        };

  void add(SessionModelFinish event) {
    cost += event.cost;
    final amounts = event.usage;
    if (amounts == null) return;
    _present = true;
    _input += _tokens(amounts['input']);
    _output += _tokens(amounts['output']);
    _reasoning += _tokens(amounts['reasoning']);
    final cache = amounts['cache'] as Map?;
    _read += _tokens(cache?['read']);
    _write += _tokens(cache?['write']);
  }

  static int _tokens(Object? value) => switch (value) {
    final num n when n >= 0 && n.isFinite => n.toInt(),
    _ => 0,
  };
}

Iterable<Map<String, Object?>> _textAttachments(List<Object?> files) sync* {
  for (final file in files.cast<Map>()) {
    final directory = file['mime'] == 'application/x-directory';
    if (file['mime'] != 'text/plain' && !directory) {
      // Native file/media preparation belongs to the file/tool integration.
      // Do not silently omit an attachment or interpret an authorized URI as a path.
      throw SessionRunFailure(const {
        'type': 'provider.unsupported-operation',
        'message': 'This session adapter cannot prepare the requested media attachment.',
      });
    }
    final source = file['source'] as Map?;
    final name =
        file['name'] ??
        source?['uri'] ??
        (directory ? 'directory' : 'inline attachment');
    final content = utf8.decode(
      base64Decode(file['data'] as String),
      allowMalformed: true,
    );
    yield {
      'type': 'text',
      'text':
          '\n\n${[
            'Attached ${directory ? 'directory' : 'file'}: $name',
            if (file['description'] case final String description) 'Description: $description',
            if (!directory || content.isNotEmpty) ...['', content],
          ].join('\n')}',
    };
  }
}

Iterable<SessionModelMessage> _lowerAssistant(
  Map<String, Object?> assistant,
  SessionModelRef model,
) sync* {
  final source = assistant['model'] as Map;
  final sameProvider = source['providerID'] == model.providerId;
  final sameModel = sameProvider && source['id'] == model.id;
  final all = (assistant['content'] as List).cast<Map<String, Object?>>();
  final error = assistant['error'] as Map?;
  final cut = error != null || assistant['finish'] == null;
  final tail = cut ? all.lastOrNull : null;
  final keep = error == null || error['type'] == 'aborted'
      ? all
      : all.take(
          all.lastIndexWhere(
                (item) =>
                    item['type'] == 'tool' &&
                    item['executed'] != true &&
                    _ranTool(item),
              ) +
              1,
        );
  final items = [
    for (final item in keep)
      if (!cut ||
          item['type'] != 'tool' ||
          _ranTool(item) ||
          _isInputError(item))
        item,
  ];
  final parts = <Map<String, Object?>>[];
  final laterResults = <SessionModelMessage>[];
  for (final (index, item) in items.indexed) {
    final native = _nativeForModel(
      item,
      model,
      sameModel && !identical(item, tail),
    );
    switch (item['type']) {
      case 'text':
        final text = item['text'] as String;
        if ((cut ? text.trim() : text).isNotEmpty) {
          parts.add({'type': 'text', 'text': text, 'native': ?native});
        }
      case 'reasoning':
        final text = item['text'] as String;
        final reasoningNative = _nativeForModel(item, model, sameModel);
        if (cut &&
            !items
                .skip(index + 1)
                .any(
                  (after) =>
                      after['type'] == 'tool' ||
                      after['type'] == 'text' &&
                          (after['text'] as String).trim().isNotEmpty,
                )) {
          continue;
        }
        if (text.isNotEmpty ||
            reasoningNative != null && reasoningNative.isNotEmpty) {
          parts.add({
            'type': 'reasoning',
            'text': text,
            'native': ?reasoningNative,
          });
        }
      case 'tool':
        final state = item['state'] as Map;
        final hosted = item['executed'] == true;
        // A raw, partial input may be recorded, but its only model-visible
        // replay is a settled input error; no stored call is executed here.
        final input = state['input'];
        if (state['status'] == 'streaming' || state['status'] == 'running') {
          continue;
        }
        final id = item['id'];
        final name = item['name'];
        final callNative = _nativeForModel(item, model, sameModel);
        final resultNative = _nativeForModel(
          item,
          model,
          hosted ? sameProvider : sameModel,
        );
        parts.add({
          'type': 'tool-call',
          'id': id,
          'name': name,
          'input': input,
          'providerExecuted': hosted,
          'native': ?callNative,
        });
        final result = <String, Object?>{
          'type': 'tool-result',
          'id': id,
          'name': name,
          'providerExecuted': hosted,
          'native': ?resultNative,
          'content': state['content'] ?? const [],
          'error': ?state['error'],
        };
        if (hosted) {
          parts.add(result);
        } else {
          laterResults.add(
            SessionModelMessage(role: 'tool', content: [result]),
          );
        }
    }
  }
  if (parts.isNotEmpty) {
    yield SessionModelMessage(role: 'assistant', content: parts);
  }
  yield* laterResults;
}

Map<String, Object?>? _nativeForModel(
  Map<String, Object?> item,
  SessionModelRef model,
  bool keep,
) =>
    keep && item['native'] != null ? {model.metadataKey: item['native']} : null;

bool _ranTool(Map<String, Object?> item) =>
    (item['time'] as Map)['ran'] != null ||
    (item['state'] as Map)['status'] == 'completed';

bool _isInputError(Map<String, Object?> item) {
  final state = item['state'] as Map;
  return state['status'] == 'error' &&
      ((state['error'] as Map)['type'] as String).startsWith('tool.input');
}
