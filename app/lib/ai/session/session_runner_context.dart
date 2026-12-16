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
  final entries = _compactionEntries(history, model);
  yield* _priorCompactionInstructions(history, entries);
  for (final entry in entries) {
    yield* entry.messages;
  }
}

// Unlike the retained conversation, previously loaded project instructions
// remain effective in their original trusted instruction wrapper.
Iterable<SessionModelMessage> _priorCompactionInstructions(
  List<SessionMessage> history,
  List<SessionCompactionEntry> entries,
) sync* {
  final checkpoint = entries.firstOrNull?.record;
  if (checkpoint?.kind != SessionMessageKind.compaction) return;
  for (final entry in history) {
    if (entry.id == checkpoint!.id) break;
    if (isOpenCodeCompactionInstruction(entry)) {
      yield _textMessage('user', entry.payload['text'] as String);
    }
  }
}

List<SessionCompactionEntry> _compactionEntries(
  List<SessionMessage> history,
  SessionModelRef model, {
  bool allowNative = true,
  bool userOnly = false,
}) {
  var boundary = -1;
  SessionCompactionEntry? checkpoint;
  for (var i = history.length - 1; i >= 0; i--) {
    final entry = history[i];
    if (entry.kind != SessionMessageKind.compaction ||
        entry.payload['status'] != 'completed') {
      continue;
    }
    if (entry.payload['nativeWindow'] case final Object wire) {
      final stamp = entry.payload['model'] as Map?;
      if (!allowNative ||
          stamp?['providerID'] != model.providerId ||
          stamp?['id'] != model.id) {
        continue;
      }
      final window = decodeSessionNativeWindow(wire, model: model);
      if (window == null) continue;
      checkpoint = (record: entry, messages: window, recent: '');
    } else if (entry.payload['summary'] is String) {
      checkpoint = _checkpointEntry(history, i);
    } else {
      continue;
    }
    boundary = i;
    break;
  }
  return [
    ?checkpoint,
    for (final entry in history.skip(boundary + 1))
      if (entry.kind != SessionMessageKind.idle &&
          entry.kind != SessionMessageKind.compaction &&
          (!userOnly || entry.kind == SessionMessageKind.user))
        (
          record: entry,
          messages: _lowerEntry(
            entry,
            model,
            includeSkills: !userOnly,
          ).toList(growable: false),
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
  SessionModelRef model, {
  bool includeSkills = true,
}) sync* {
  switch (entry.kind) {
    case SessionMessageKind.idle:
    case SessionMessageKind.compaction:
      break;
    case SessionMessageKind.synthetic:
      yield _textMessage('user', entry.payload['text'] as String);
    case SessionMessageKind.user:
      final text = entry.payload['text'] as String;
      final content = [
        if (includeSkills)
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

typedef _CompactionSelection = ({
  SessionModelRef model,
  SessionCompactionSettings limits,
  String? effort,
});
typedef _CompactionInput = ({
  List<SessionCompactionEntry> history,
  List<SessionModelMessage> system,
  SessionCompactionEstimate estimate,
});
typedef _HeldSummary = ({
  String text,
  _CompactionSelection producer,
  _CompactionSpending spending,
});

Map<String, Object?> _compactionModelStamp(
  SessionModelRef model,
  String? effort,
) => {
  'providerID': model.providerId,
  'id': model.id,
  'metadataKey': model.metadataKey,
  'variant': ?effort,
};

final class _HeldCompaction {
  _HeldCompaction(this.first, this.anchor, this.tailLimit, this.failures);

  final String first, anchor;
  int tailLimit;
  final int failures;
  final scope = SessionCompactionBackgroundScope();
  late final Future<_HeldSummary?> result;
  late final Future<void> Function() cancel;
  bool failed = false;

  int indexIn(List<SessionCompactionEntry> history) =>
      history.firstOrNull?.record.id != first
      ? -1
      : history.indexWhere((entry) => entry.record.id == anchor);
}

extension _RunnerCompaction on OpenCodeSessionRunner {
  _CompactionInput _compactionInput(
    List<SessionMessage> raw,
    SessionRunnerSelection selection,
    SessionModelRef model,
  ) {
    final history = _compactionEntries(raw, model);
    final system = [
      ...(selection.system ??
          [
            _textMessage(
              'system',
              openCodeSystemPrompt(selection.tools.map((tool) => tool.name)),
            ),
          ]),
      ..._priorCompactionInstructions(raw, history),
    ];
    return (
      history: history,
      system: system,
      estimate: OpenCodeSessionCompaction.estimate(
        history,
        system,
        selection.tools,
        model,
      ),
    );
  }

  Future<_CompactionSelection> _selectCompactionModel(
    String sessionId,
    SessionRunnerSelection selection,
    SessionCompactionSettings settings,
  ) async {
    final alternate = settings.nativeMode == null
        ? await _resolveCompactionModel?.call(sessionId, selection.model)
        : null;
    return alternate == null
        ? (model: selection.model, limits: settings, effort: selection.effort)
        : (
            model: alternate.model,
            limits: settings.forSummaryModel(alternate),
            effort: alternate.effort,
          );
  }

  Future<bool> Function(SessionModelStreamException) _retryCompaction(
    SessionRunCancellation cancellation,
  ) {
    final policy = _SessionRetry(_clock, _retryRandom);
    return (error) async {
      final decision = policy.decide(error, started: false);
      if (decision == null) return false;
      await _waitForRetry(decision.delay, cancellation);
      return true;
    };
  }

  void _precomputeSession(String sessionId, SessionRunnerSelection selection) {
    final settings = selection.compaction;
    if (settings == null ||
        !settings.auto ||
        !settings.background ||
        settings.nativeMode != null ||
        settings.ceiling == null) {
      return;
    }
    final raw = _store.messages(sessionId);
    final active = _compactionInput(raw, selection, selection.model);
    final anchorIndex = OpenCodeSessionCompaction.backgroundAnchor(
      settings,
      active.history,
      selection.model,
      active.estimate,
    );
    if (anchorIndex <= 0) return;
    final anchor = active.history[anchorIndex].record.id;
    final existing = _heldCompactions[sessionId];
    final failures =
        (existing?.failures ?? 0) + (existing?.failed == true ? 1 : 0);
    Future<void>? previous;
    if (existing != null) {
      final oldIndex = existing.indexIn(active.history);
      if (oldIndex >= 0 &&
          (!existing.failed &&
                  OpenCodeSessionCompaction.tailTokens(
                        active.history,
                        oldIndex,
                      ) <=
                      existing.tailLimit ||
              existing.anchor == anchor ||
              failures >= 2)) {
        return;
      }
      _store.releaseCompactionBackground(sessionId, existing.cancel);
      previous = existing.cancel();
    }
    if (!OpenCodeSessionCompaction.backgroundAnchorIsCached(
      active.history[anchorIndex].record,
      selection.model,
      selection.effort,
      settings.cacheTtl,
      _clock(),
    )) {
      return;
    }
    final held = _HeldCompaction(
      active.history.first.record.id,
      anchor,
      OpenCodeSessionCompaction.tailLimit(settings.cap),
      failures,
    );
    held.cancel = () async {
      held.scope.stop();
      if (identical(_heldCompactions[sessionId], held)) {
        _heldCompactions.remove(sessionId);
      }
      await held.result;
    };
    if (!_store.registerCompactionBackground(sessionId, held.cancel)) return;
    _heldCompactions[sessionId] = held;
    held.result = Future(() async {
      final cancellation = held.scope.cancellation;
      try {
        await previous;
        cancellation.check();
        final producer = await _selectCompactionModel(
          sessionId,
          selection,
          settings,
        );
        cancellation.check();
        held.tailLimit = OpenCodeSessionCompaction.tailLimit(
          producer.limits.cap,
        );
        final input = _compactionInput(raw, selection, producer.model);
        final end = input.history.indexWhere(
          (entry) => entry.record.id == anchor,
        );
        if (end <= 0) return null;
        final prefix = input.history.take(end).toList(growable: false);
        final spent = _CompactionSpending();
        final summary = await OpenCodeSessionCompaction(_stream).summarize(
          sessionId: sessionId,
          checkpointId: OpenCodeSessionRunner._newMessageId(),
          agent: selection.agent,
          model: producer.model,
          cancellation: cancellation,
          history: prefix,
          system: input.system,
          tools: selection.tools,
          settings: producer.limits,
          trigger: SessionCompactionTrigger.auto,
          estimate: OpenCodeSessionCompaction.estimate(
            prefix,
            input.system,
            selection.tools,
            producer.model,
          ),
          effort: producer.effort,
          background: true,
          retry: _retryCompaction(cancellation),
          onUsage: (event) {
            spent.add(event);
            _store.recordBackgroundCompactionUsage(
              sessionId,
              model: _compactionModelStamp(producer.model, producer.effort),
              usage: event.usage,
              cost: event.cost,
            );
          },
        );
        cancellation.check();
        return (text: summary.text, producer: producer, spending: spent);
      } catch (_) {
        if (cancellation.reason == null) held.failed = true;
        return null;
      }
    });
  }

  Future<_HeldSummary?> _useHeldCompaction(
    String sessionId,
    _HeldCompaction? held,
    List<SessionCompactionEntry> history,
    int budget,
    SessionRunCancellation cancellation, {
    required bool canSwap,
  }) async {
    if (held == null) return null;
    final index = held.indexIn(history);
    try {
      if (!canSwap ||
          index < 0 ||
          OpenCodeSessionCompaction.tailTokens(history, index) >
              OpenCodeSessionCompaction.tailLimit(budget)) {
        await held.cancel();
        return null;
      }
      final interrupted = Stream.fromFuture(cancellation.whenInterrupted)
          .listen((_) => unawaited(held.cancel()));
      try {
        final result = await held.result;
        cancellation.check();
        return result;
      } finally {
        await interrupted.cancel();
      }
    } finally {
      _store.releaseCompactionBackground(sessionId, held.cancel);
    }
  }

  Future<SessionCompactionOutcome> _compactSession({
    required String sessionId,
    required SessionRunnerSelection selection,
    required SessionRunCancellation cancellation,
    required SessionCompactionTrigger trigger,
    String? inputId,
    SessionModelErrorKind? overflowCause,
  }) async {
    const skipped = (status: SessionCompactionStatus.skipped, error: null);
    final manual = trigger == SessionCompactionTrigger.manual;
    if (!manual && selection.compaction == null) return skipped;
    final settings = selection.compaction ?? const SessionCompactionSettings();
    if (!manual && !settings.auto) return skipped;
    String? checkpoint;
    var spent = _CompactionSpending();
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
      final active = _compactionInput(raw, selection, selection.model);
      if (!OpenCodeSessionCompaction.due(
        trigger,
        settings,
        active.history,
        active.estimate,
      )) {
        return skipped;
      }
      final nativeMode = settings.nativeMode;
      final producer = await _selectCompactionModel(
        sessionId,
        selection,
        settings,
      );
      cancellation.check();
      final id = checkpoint ??= _store.beginCompaction(
        sessionId,
        reason: trigger.name,
        cause: overflowCause == SessionModelErrorKind.payloadTooLarge
            ? overflowCause!.wire
            : null,
      );
      final held = _heldCompactions.remove(sessionId);
      final swapped = await _useHeldCompaction(
        sessionId,
        held,
        active.history,
        producer.limits.budget(
          trigger,
          active.estimate,
          overflowCause: overflowCause,
        ),
        cancellation,
        // A speculative structured summary cannot prove a byte-rejected
        // request received its initial unpruned, media-free conversion.
        canSwap:
            nativeMode == null &&
            overflowCause != SessionModelErrorKind.payloadTooLarge,
      );
      if (swapped != null) {
        spent = swapped.spending;
        _store.completeCompaction(
          sessionId,
          id,
          summary: swapped.text,
          keepId: held!.anchor,
          model: _compactionModelStamp(
            swapped.producer.model,
            swapped.producer.effort,
          ),
          usage: spent.usage,
          cost: spent.cost,
        );
      } else if (nativeMode != null) {
        final native = _nativeCompaction;
        if (native == null) {
          throw SessionRunFailure(const {
            'type': 'provider.unsupported-operation',
            'message': 'The selected model transport does not support native compaction.',
          });
        }
        final result = await OpenCodeSessionCompaction(_stream).compactNatively(
          compact: native,
          mode: nativeMode,
          request: SessionRunnerRequest(
            sessionId: sessionId,
            assistantMessageId: id,
            agent: selection.agent,
            model: selection.model,
            messages: [
              ...active.system,
              for (final entry in active.history) ...entry.messages,
            ],
            tools: selection.tools,
            cancellation: cancellation,
            effort: selection.effort,
          ),
          system: active.system,
          history: active.history,
          budget: settings.budget(
            trigger,
            active.estimate,
            overflowCause: overflowCause,
          ),
          settings: settings,
          overflowCause: overflowCause,
          retry: _retryCompaction(cancellation),
        );
        spent.addUsage(result.usage, result.cost);
        final window = encodeSessionNativeWindow([
          if (nativeMode == SessionNativeCompactionMode.trigger)
            ...OpenCodeSessionCompaction.retainNativeUsers(
              _compactionEntries(
                raw,
                selection.model,
                allowNative: false,
                userOnly: true,
              ).where((entry) => entry.record.kind == SessionMessageKind.user),
              settings.keep,
            ),
          ...result.messages,
        ]);
        if (decodeSessionNativeWindow(window, model: selection.model) == null) {
          throw SessionRunFailure(const {
            'type': 'invalid-response',
            'message':
                'The model returned a malformed native compaction window.',
          });
        }
        cancellation.check();
        _store.completeCompaction(
          sessionId,
          id,
          summary: '',
          nativeWindow: window,
          model: _compactionModelStamp(selection.model, selection.effort),
          usage: spent.usage,
          cost: spent.cost,
        );
      } else {
        final input = _compactionInput(raw, selection, producer.model);
        final summary = await OpenCodeSessionCompaction(_stream).summarize(
          sessionId: sessionId,
          checkpointId: id,
          agent: selection.agent,
          model: producer.model,
          cancellation: cancellation,
          history: input.history,
          system: input.system,
          tools: selection.tools,
          settings: producer.limits,
          trigger: trigger,
          overflowCause: overflowCause,
          estimate: trigger == SessionCompactionTrigger.overflow
              ? active.estimate
              : input.estimate,
          effort: producer.effort,
          retry: _retryCompaction(cancellation),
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
          model: _compactionModelStamp(producer.model, producer.effort),
          usage: spent.usage,
          cost: spent.cost,
        );
      }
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

  void add(SessionModelFinish event) => addUsage(event.usage, event.cost);

  void addUsage(Map<String, Object?>? amounts, num amount) {
    cost += amount;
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
