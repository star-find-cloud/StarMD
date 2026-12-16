// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/runner/{publish-stream-event,live-text}.ts.
part of 'session_runner.dart';

typedef _Json = Map<String, Object?>;

enum _FragmentKind {
  text('text'),
  reasoning('reasoning'),
  input('tool-input');

  const _FragmentKind(this.wire);
  final String wire;
}

final class _Fragment {
  _Fragment(this.kind, this.id, this.ordinal, this.native);
  final _FragmentKind kind;
  final String id;
  final int ordinal;
  final value = StringBuffer();
  final pending = StringBuffer();
  _Json? native;
  Timer? timer;
}

final class _ToolBlock {
  _ToolBlock(this.name, this.hosted);
  final String name;
  bool hosted;
  _Fragment? input;
  String? raw;
  bool received = false, called = false, settled = false, malformed = false;
  _Json? progress;
}

/// The provider and each started tool can publish independently. Every
/// SQLite mutation and its in-memory state mark run synchronously, without
/// relying on any ordering between different tool completions.
final class _StepWriter {
  _StepWriter(this.runner, this.request, this.dispatchedAt);

  final OpenCodeSessionRunner runner;
  final SessionRunnerRequest request;
  final DateTime dispatchedAt;
  SessionAssistantStep? _step;
  SessionModelFinish? finish;
  _Json? failure;
  bool outputStarted = false;
  bool providerFailed = false;
  final tools = <String, _ToolBlock>{};
  _Fragment? _text, _reasoning;
  int _textOrdinal = 0, _reasoningOrdinal = 0;

  bool get started => _step != null;
  bool get needsContinuation =>
      tools.values.any((tool) => !tool.hosted && (tool.called || tool.settled));

  (String, String) get _liveKey =>
      (request.sessionId, request.assistantMessageId);

  void start() {
    _step ??= runner._store.startAssistantStep(
      sessionId: request.sessionId,
      assistantMessageId: request.assistantMessageId,
      agent: request.agent,
      model: {
        'providerID': request.model.providerId,
        'id': request.model.id,
        'variant': ?request.effort,
      },
      dispatchedAt: dispatchedAt,
    );
  }

  void record(SessionEventKind kind, [_Json payload = const {}]) {
    start();
    runner._store.recordAssistantEvent(_step!, kind, payload);
  }

  _Json? _native(_Json? value) =>
      (value?[request.model.metadataKey] as Map?)?.cast<String, Object?>();

  void publish(SessionStreamEvent event) {
    if (event is SessionTextStart ||
        event is SessionReasoningStart ||
        event is SessionToolInputStart ||
        event is SessionToolInputError ||
        event is SessionToolCall) {
      if (!outputStarted) {
        record(SessionEventKind.stepFirstToken);
        outputStarted = true;
      }
    }
    switch (event) {
      case SessionTextStart(:final id, :final native):
        if (_text != null) {
          throw _StreamViolation('Text start before previous end: $id');
        }
        _flushPending();
        _text = _Fragment(
          _FragmentKind.text,
          id,
          _textOrdinal++,
          _native(native),
        );
        record(SessionEventKind.textStarted, {'ordinal': _text!.ordinal});
        runner._liveText[_liveKey] = '';
      case SessionTextDelta(:final id, :final text, :final native):
        _append(_open(_text, id), text, _native(native));
        runner._liveText[_liveKey] = _text!.value.toString();
      case SessionTextEnd(:final id, :final text, :final native):
        _finishContent(_open(_text, id), text, _native(native));
      case SessionReasoningStart(:final id, :final native):
        if (_reasoning != null) {
          throw _StreamViolation('Reasoning start before previous end: $id');
        }
        _flushPending();
        final block = _reasoning = _Fragment(
          _FragmentKind.reasoning,
          id,
          _reasoningOrdinal++,
          _native(native),
        );
        record(SessionEventKind.reasoningStarted, {
          'ordinal': block.ordinal,
          'native': ?block.native,
        });
      case SessionReasoningDelta(:final id, :final text, :final native):
        _append(_open(_reasoning, id), text, _native(native));
      case SessionReasoningEnd(:final id, :final text, :final native):
        _finishContent(_open(_reasoning, id), text, _native(native));
      case SessionToolInputStart(
        :final id,
        :final name,
        :final providerExecuted,
      ):
        _startTool(id, name, providerExecuted);
      case SessionToolInputDelta(:final id, :final name, :final text):
        final block = _tool(id, name);
        final fragment = block.input;
        if (fragment == null) {
          throw _StreamViolation('Tool input delta after end: $id');
        }
        block.received = true;
        _append(fragment, text);
      case SessionToolInputEnd(:final id, :final name, :final text):
        final block = _tool(id, name);
        if (block.input == null) {
          throw _StreamViolation('Duplicate tool input end: $id');
        }
        _finishInput(id, block, text);
      case SessionToolInputError(:final id, :final name, :final raw):
        final block = tools[id] == null
            ? _startTool(id, name, false)
            : _tool(id, name);
        if (block.called || block.settled) {
          throw _StreamViolation(
            'Malformed tool input after call settlement: $id',
          );
        }
        if (block.input != null) _finishInput(id, block, raw);
        block
          ..malformed = true
          ..raw = raw;
      case SessionToolCall(
        :final id,
        :final name,
        :final recordInput,
        :final providerExecuted,
        :final native,
      ):
        final block = tools[id] == null
            ? _startTool(id, name, providerExecuted)
            : _tool(id, name);
        if (block.input != null) _finishInput(id, block);
        if (block.called || block.malformed || block.settled) {
          throw _StreamViolation('Duplicate or malformed tool call: $id');
        }
        block
          ..called = true
          ..hosted = providerExecuted;
        record(SessionEventKind.toolCalled, {
          'id': id,
          'input': recordInput,
          'executed': providerExecuted,
          'native': ?_native(native),
        });
      case SessionToolResult(
        :final id,
        :final name,
        :final content,
        :final error,
        :final providerExecuted,
        :final native,
      ):
        final block = _tool(id, name);
        if (!block.called) {
          throw _StreamViolation('Tool result before call: $id');
        }
        if (block.settled) {
          if (error != null) return;
          throw _StreamViolation('Duplicate tool result: $id');
        }
        block.hosted = block.hosted || providerExecuted;
        if (error != null) {
          failTool(id, error, content: content, native: _native(native));
        } else {
          _completeTool(id, block, content, native: _native(native));
        }
      case SessionModelFinish(:final reason):
        start();
        _flushFragments();
        if (finish != null) {
          throw const _StreamViolation('Duplicate step finish');
        }
        finish = event;
        if (reason == 'content-filter') {
          providerFailed = true;
          failAssistant(const {
            'type': 'provider.content-filter',
            'message': 'Provider blocked the response',
          });
        }
    }
  }

  _Fragment _open(_Fragment? block, String id) {
    if (block == null || block.id != id) {
      throw _StreamViolation(
        'Stream fragment does not have an open block: $id',
      );
    }
    return block;
  }

  void _append(_Fragment block, String delta, [_Json? native]) {
    block.value.write(delta);
    if (native != null) block.native = {...?block.native, ...native};
    if (runner._onLiveDelta == null || delta.isEmpty) return;
    block.pending.write(delta);
    block.timer ??= Timer(
      const Duration(milliseconds: 100),
      () => _emitDelta(block),
    );
  }

  Iterable<_Fragment> _openFragments() sync* {
    if (_text case final text?) yield text;
    if (_reasoning case final reasoning?) yield reasoning;
    for (final tool in tools.values) {
      if (tool.input case final input?) yield input;
    }
  }

  void _emitDelta(_Fragment block) {
    block.timer?.cancel();
    block.timer = null;
    if (block.pending.isEmpty) return;
    final text = block.pending.toString();
    block.pending.clear();
    runner._onLiveDelta?.call((
      sessionId: request.sessionId,
      assistantMessageId: request.assistantMessageId,
      kind: block.kind.wire,
      callId: block.kind == _FragmentKind.input ? block.id : null,
      ordinal: block.ordinal,
      text: text,
    ));
  }

  void _flushPending() {
    for (final block in _openFragments()) {
      _emitDelta(block);
    }
  }

  void _finishContent(_Fragment block, [String? full, _Json? native]) {
    _emitDelta(block);
    final text = full ?? block.value.toString();
    final metadata = native == null
        ? block.native
        : {...?block.native, ...native};
    final isText = block.kind == _FragmentKind.text;
    record(
      isText ? SessionEventKind.textEnded : SessionEventKind.reasoningEnded,
      {'ordinal': block.ordinal, 'text': text, 'native': ?metadata},
    );
    if (isText) {
      _text = null;
      runner._liveText.remove(_liveKey);
    } else {
      _reasoning = null;
    }
  }

  _ToolBlock _tool(String id, String name) {
    final block = tools[id];
    if (block == null || block.name != name) {
      throw _StreamViolation('Tool event does not match its call: $id');
    }
    return block;
  }

  _ToolBlock _startTool(String id, String name, bool hosted) {
    if (tools[id] case final existing?) {
      if (existing.name == name &&
          !existing.received &&
          existing.input != null) {
        return existing;
      }
      throw _StreamViolation('Duplicate tool input start: $id');
    }
    _flushPending();
    final tool = _ToolBlock(name, hosted)
      ..input = _Fragment(_FragmentKind.input, id, 0, null);
    tools[id] = tool;
    record(SessionEventKind.toolInputStarted, {'id': id, 'name': name});
    return tool;
  }

  void _finishInput(String id, _ToolBlock tool, [String? full]) {
    final block = tool.input!;
    _emitDelta(block);
    final raw = full ?? block.value.toString();
    tool
      ..input = null
      ..raw = raw;
    record(SessionEventKind.toolInputEnded, {'id': id, 'text': raw});
  }

  void _flushFragments() {
    if (_text case final text?) _finishContent(text);
    if (_reasoning case final reasoning?) _finishContent(reasoning);
    for (final entry in tools.entries) {
      if (entry.value.input != null) _finishInput(entry.key, entry.value);
    }
  }

  void flush() {
    _flushFragments();
    for (final entry in tools.entries) {
      if (entry.value.malformed && !entry.value.settled) {
        _failInput(entry.key, entry.value, malformed: true);
      }
    }
  }

  void failIncomplete() {
    for (final entry in tools.entries) {
      if (!entry.value.called && !entry.value.settled) {
        _failInput(entry.key, entry.value, malformed: false);
      }
    }
  }

  void _failInput(String id, _ToolBlock block, {required bool malformed}) {
    final length = finish?.reason == 'length';
    final reason = length
        ? 'The tool call was not executed because the output token limit (stop reason: length) '
              'was reached before you could complete the arguments. Break large payloads into smaller '
              'tool calls and reissue the call with complete arguments.'
        : malformed
        ? 'The tool input could not be parsed as JSON, so the call was not executed. '
              'Reissue the call with valid JSON arguments.'
        : 'Tool call arguments were not completed and were not executed. '
              'Reissue the call with complete arguments.';
    final raw = block.raw ?? '';
    final lengthShown = min(2048, raw.length);
    final suffix = raw.isEmpty
        ? ''
        : '\n\nInput excerpt (first $lengthShown of ${raw.length} characters):\n'
              '${raw.substring(0, lengthShown)}${raw.length > lengthShown ? '\n[truncated]' : ''}';
    failTool(id, {
      'type': malformed && !length
          ? 'tool.input-json'
          : 'tool.input-incomplete',
      'message': '$reason$suffix',
    });
  }

  void progress(String id, _Json metadata) {
    final tool = tools[id]!;
    if (!tool.settled && tool.called) tool.progress = Map.of(metadata);
  }

  void completeLocal(String id, SessionLocalToolResult result) {
    if (result.error case final error?) {
      failTool(id, error, content: result.content, metadata: result.metadata);
    } else {
      _completeTool(id, tools[id]!, result.content, metadata: result.metadata);
    }
  }

  void _completeTool(
    String id,
    _ToolBlock tool,
    List<_Json> content, {
    _Json? metadata,
    _Json? native,
  }) {
    if (tool.settled || content.isEmpty) {
      throw _StreamViolation(
        'Tool success after settlement or without content: $id',
      );
    }
    tool.settled = true;
    record(SessionEventKind.toolSuccess, {
      'id': id,
      'content': content,
      'executed': tool.hosted,
      'metadata': ?metadata,
      'native': ?native,
    });
  }

  bool failTool(
    String id,
    _Json error, {
    List<_Json>? content,
    _Json? metadata,
    _Json? native,
  }) {
    final tool = tools[id];
    if (tool == null || tool.settled) return false;
    tool.settled = true;
    final childId = tool.name == 'subagent' && error['type'] == 'aborted'
        ? (tool.progress?['sessionID'])
        : null;
    record(SessionEventKind.toolFailed, {
      'id': id,
      'executed': tool.hosted,
      'error': childId is String
          ? {...error, 'message': "${error['message']} (sessionID: $childId)"}
          : error,
      if (content != null && content.isNotEmpty) 'content': content,
      if (tool.progress != null || metadata != null)
        'metadata': {...?tool.progress, ...?metadata},
      'native': ?native,
    });
    return true;
  }

  bool failUnsettled(
    _Json error, {
    bool hostedOnly = false,
    bool uncalledOnly = false,
  }) {
    var failed = false;
    for (final entry in tools.entries) {
      if (hostedOnly && !entry.value.hosted ||
          uncalledOnly && entry.value.called) {
        continue;
      }
      if (failTool(entry.key, error)) failed = true;
    }
    return failed;
  }

  void failAssistant(_Json error) {
    flush();
    failUnsettled(error, uncalledOnly: true);
    start();
    failure ??= error;
  }

  void failStep(_Json error) {
    record(SessionEventKind.stepFailed, {
      'error': error,
      ..._finishFields(includeFinish: false),
    });
  }

  void settle() {
    if (failure case final error?) {
      failStep(error);
    } else if (finish != null) {
      record(SessionEventKind.stepEnded, _finishFields(includeFinish: true));
    }
  }

  _Json _finishFields({required bool includeFinish}) {
    final completed = finish;
    if (completed == null) return const {};
    return {
      if (includeFinish || completed.reason == 'content-filter')
        'finish': completed.reason,
      'rawFinish': ?completed.rawFinish,
      'native': ?_native(completed.native),
      'cost': completed.cost,
      'tokens':
          completed.usage ??
          const {
            'input': 0,
            'output': 0,
            'reasoning': 0,
            'cache': {'read': 0, 'write': 0},
          },
    };
  }
}

final class _StreamViolation implements Exception {
  const _StreamViolation(this.message);
  final String message;
}
