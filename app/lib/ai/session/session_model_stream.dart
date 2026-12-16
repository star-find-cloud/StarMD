// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/ai/src/protocols/{openai-chat,open-responses}.ts and
// utils/{tool-stream,lifecycle,responses-hosted-tools}.ts.
part of 'session_model_transport.dart';

Map<String, Object?> _map(Object? value) =>
    value is Map<String, Object?> ? value : const {};
String? _string(Object? value) => value is String ? value : null;
String? _nonEmptyString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

Map<String, Object?> _object(Object? value, String context) {
  if (value is Map<String, Object?>) return value;
  throw _malformed('Invalid $context object');
}

String _required(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw _malformed('Model frame is missing $field');
}

SessionModelStreamException _malformed(String message) =>
    SessionModelStreamException(
      kind: SessionModelErrorKind.malformed,
      code: 'invalid_frame',
      message: message,
    );

// OpenCode packages/ai/src/provider-error.ts:61–105,259–285.
// Byte-cap evidence takes precedence over a generic context code. No raw
// provider error text enters the transcript or the user-facing error.
final _payloadLimit = RegExp(
  r'request entity too large|payload too large|request too large|'
  r'\bdecoded body exceeds \d+ bytes\b|'
  r'\brequest bodies must be at most \d+(?:\.\d+)?\s*(?:b|bytes|kb|kib|mb|mib|gb|gib)\b|'
  r'\bmessage size \(\d+ bytes\) exceeds [\d.]+\s*mb limit\b|'
  r'\brequest body(?: is)? too large\b|\brequest size exceeds the limit of\b|'
  r'\bexceeds the body size limit\b|\brequest exceeds the maximum (?:size|number of bytes)\b|'
  r'\buse a smaller request size\b',
  caseSensitive: false,
);
final _tokenLimit = RegExp(
  r'prompt (?:is )?too long|input is too long for (?:the )?(?:requested|selected) model|'
  r'too large for the model.?s configured input limit|'
  r'input tokens exceeds? the model.?s? context limit|'
  r'exceeded this model context window limit|exceeds the context window|'
  r'exceeds (?:the )?(?:model.?s )?maximum context length|'
  r'input token count.*exceeds the maximum|number of input tokens exceeds maximum length|'
  r'tokens in request more than max tokens allowed|maximum prompt length is \d+|'
  r'reduce the length of the messages|requested input length \d+ exceeds maximum input length|'
  r'maximum context length is \d+ tokens|exceeds (?:the )?maximum allowed input length of [\d,]+ tokens?|'
  r'is longer than the model.?s context length|exceeds the available context size|'
  r'greater than the context length|context window (?:exceeds limit|exceeded)|'
  r'exceeded model token limit|context[_ ]length[_ ]exceeded|context length is only \d+ tokens|'
  r'input length.*exceeds.*context length|prompt (?:exceeds max length|超长)|'
  r'too large for model with \d+ maximum context length|'
  r'prompt has [\d,]+ tokens?, but the configured context size is [\d,]+ tokens?|'
  r'model_context_window_exceeded|range of input length should be|too many tokens|token limit exceeded',
  caseSensitive: false,
);
final _notContextLimit = RegExp(
  r'(?:^|\n)(?:throttling error|service unavailable):|rate limit|too many requests|'
  r'max[_ ]tokens must be less than|too many tokens(?: per day)?, please wait',
  caseSensitive: false,
);

SessionModelStreamException _providerFailure(
  String? wire, {
  String? category,
  String? evidence,
  int? status,
}) {
  final rawCode = wire?.toLowerCase();
  final rawCategory = category?.toLowerCase();
  final signals = {rawCode, rawCategory};
  final text = evidence ?? '';
  final explicitBytes =
      status != 429 &&
      !signals.contains('throttlingexception') &&
      (signals.contains('request_too_large') ||
          signals.contains('payload_too_large') ||
          signals.contains('user_request_timeout') ||
          _payloadLimit.hasMatch(text));
  final explicitTokens =
      (status == null || status >= 400 && status < 500) &&
      !explicitBytes &&
      (signals.contains('context_length_exceeded') ||
          signals.contains('model_context_window_exceeded') ||
          signals.contains('input_too_long') ||
          signals.contains('token_limit_exceeded') ||
          status != 429 &&
              !signals.contains('throttlingexception') &&
              !_notContextLimit.hasMatch(text) &&
              _tokenLimit.hasMatch(text));
  final code = switch (rawCode) {
    _ when explicitBytes || status == 413 && !explicitTokens =>
      'request_too_large',
    _ when explicitTokens => 'context_length_exceeded',
    'invalid_reasoning_signature' ||
    'invalid_thinking_signature' ||
    'invalid_encrypted_content' => 'invalid_reasoning_signature',
    'insufficient_quota' => 'insufficient_quota',
    _ when signals.contains('insufficient_quota') => 'insufficient_quota',
    'subscription_sharing_usage_limit_exceeded' => 'chatgpt_usage_limit',
    'subscription_sharing_usage_unavailable' ||
    'subscription_sharing_user_unavailable' => 'chatgpt_usage_unavailable',
    'subscription_sharing_invalid_user' ||
    'chatpass_v2_scope_not_authorized' ||
    'chatpass_v2_invalid_authorization_context' ||
    'invalid_api_key' => 'authentication_failed',
    _ when status == 401 || status == 403 => 'authentication_failed',
    _
        when status == 429 ||
            signals.any(
              (code) =>
                  code != null &&
                  (code.contains('rate_limit') ||
                      code == 'too_many_requests' ||
                      code == 'throttlingexception'),
            ) =>
      'rate_limit_exceeded',
    _ when status == 408 || status == 504 => 'timeout',
    _ when status == 409 || status != null && status >= 500 => 'server_error',
    'server_error' ||
    'internal_server_error' ||
    'overloaded' ||
    'overloaded_error' ||
    'internal_error' ||
    'serviceunavailableexception' when status == null || status < 400 =>
      'server_error',
    _ => 'provider_error',
  };
  final kind = switch (code) {
    'context_length_exceeded' => SessionModelErrorKind.contextOverflow,
    'request_too_large' => SessionModelErrorKind.payloadTooLarge,
    'invalid_reasoning_signature' => SessionModelErrorKind.invalidReasoning,
    _ => SessionModelErrorKind.provider,
  };
  return SessionModelStreamException(
    kind: kind,
    code: code,
    retryable:
        code == 'rate_limit_exceeded' ||
        code == 'server_error' ||
        code == 'timeout',
    message: switch (kind) {
      SessionModelErrorKind.contextOverflow =>
        'The provider context limit was exceeded',
      SessionModelErrorKind.payloadTooLarge =>
        'The encoded request exceeds the provider request size limit',
      SessionModelErrorKind.invalidReasoning =>
        'The provider rejected prior reasoning state',
      _ => 'The provider failed the model request ($code)',
    },
  );
}

int? _tokens(Object? value) => value is int && value >= 0 ? value : null;
num? _billing(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value : null;

final class _TextBlock {
  _TextBlock(this.id, this.reasoning);
  final String id;
  final bool reasoning;
  bool closed = false, hasDelta = false;
  Map<String, Object?> native = const {};
}

final class _ToolFragment {
  String? id, name, namespace;
  final raw = StringBuffer();
  bool started = false;
  Map<String, Object?> native = const {};
}

abstract class _ModelParser {
  _ModelParser(this.key);
  final String key;
  final _blocks = <String, _TextBlock>{};
  bool finished = false;
  bool hasCall = false;

  Iterable<SessionStreamEvent> read(String frame);
  Iterable<SessionStreamEvent> onHalt() => const [];
  Map<String, Object?>? native(Map<String, Object?> metadata) =>
      metadata.isEmpty ? null : {key: metadata};

  void openBlock(
    List<SessionStreamEvent> out,
    String id,
    bool reasoning, {
    Map<String, Object?> metadata = const {},
  }) {
    final existing = _blocks[id];
    if (existing != null) {
      if (existing.reasoning != reasoning) {
        throw _malformed('Conflicting model block identity');
      }
      existing.native = {...existing.native, ...metadata};
      return;
    }
    // A new text item or reasoning summary replaces the active block of
    // that kind. End it before publishing the next start.
    for (final block in _blocks.values.where(
      (block) => block.reasoning == reasoning,
    )) {
      endBlock(out, block.id);
    }
    _blocks[id] = _TextBlock(id, reasoning)..native = metadata;
    out.add(
      reasoning
          ? SessionReasoningStart(id: id, native: native(metadata))
          : SessionTextStart(id: id, native: native(metadata)),
    );
  }

  void delta(
    List<SessionStreamEvent> out,
    String id,
    String text,
    bool reasoning, {
    Map<String, Object?> metadata = const {},
  }) {
    if (text.isEmpty) return;
    if (_blocks[id]?.closed == true) {
      throw _malformed('Model sent content after closing its block');
    }
    openBlock(out, id, reasoning, metadata: metadata);
    _blocks[id]!.hasDelta = true;
    out.add(
      reasoning
          ? SessionReasoningDelta(id: id, text: text, native: native(metadata))
          : SessionTextDelta(id: id, text: text, native: native(metadata)),
    );
  }

  void endBlock(List<SessionStreamEvent> out, String id, {String? text}) {
    final block = _blocks[id];
    if (block == null || block.closed) return;
    block.closed = true;
    out.add(
      block.reasoning
          ? SessionReasoningEnd(
              id: id,
              text: text,
              native: native(block.native),
            )
          : SessionTextEnd(id: id, text: text, native: native(block.native)),
    );
  }

  void closeBlocks(List<SessionStreamEvent> out) {
    for (final id in _blocks.keys) {
      endBlock(out, id);
    }
  }

  void toolInput(
    List<SessionStreamEvent> out,
    _ToolFragment tool,
    String next,
  ) {
    final id = tool.id, name = tool.name;
    if (id == null || name == null) {
      tool.raw.write(next);
      return;
    }
    if (!tool.started) {
      tool.started = true;
      out.add(
        SessionToolInputStart(
          id: id,
          name: name,
          namespace: tool.namespace,
          native: native(tool.native),
        ),
      );
      final prefix = tool.raw.toString();
      if (prefix.isNotEmpty) {
        out.add(
          SessionToolInputDelta(
            id: id,
            name: name,
            text: prefix,
            namespace: tool.namespace,
          ),
        );
      }
    }
    tool.raw.write(next);
    if (next.isNotEmpty) {
      out.add(
        SessionToolInputDelta(
          id: id,
          name: name,
          text: next,
          namespace: tool.namespace,
        ),
      );
    }
  }

  void finishTool(
    List<SessionStreamEvent> out,
    _ToolFragment tool, {
    String? finalRaw,
  }) {
    final id = _required(tool.id, 'call ID');
    final name = _required(tool.name, 'tool name');
    toolInput(out, tool, '');
    final raw = finalRaw ?? tool.raw.toString();
    final metadata = native(tool.native);
    out.add(
      SessionToolInputEnd(
        id: id,
        name: name,
        text: raw,
        namespace: tool.namespace,
        native: metadata,
      ),
    );
    hasCall = true; // Invalid final input is reported as a failed tool attempt.
    try {
      // Upstream parseToolInput treats a confirmed call without input
      // deltas as a no-argument call. Non-empty malformed JSON is never repaired.
      final decoded = jsonDecode(raw.isEmpty ? '{}' : raw);
      out.add(
        SessionToolCall(
          id: id,
          name: name,
          input: decoded,
          namespace: tool.namespace,
          native: metadata,
        ),
      );
    } on FormatException {
      // Invalid completed local arguments are a tool-input error, not a call.
      out.add(
        SessionToolInputError(
          id: id,
          name: name,
          raw: raw,
          namespace: tool.namespace,
        ),
      );
    }
  }

  SessionModelFinish finish(
    String reason,
    String? rawFinish,
    Map<String, Object?> rawUsage, {
    Map<String, Object?> metadata = const {},
    bool responses = false,
    num? frameCost,
  }) {
    finished = true;
    final inputDetails = _map(
      rawUsage[responses ? 'input_tokens_details' : 'prompt_tokens_details'],
    );
    final outputDetails = _map(
      rawUsage[responses
          ? 'output_tokens_details'
          : 'completion_tokens_details'],
    );
    final input = _tokens(
      rawUsage[responses ? 'input_tokens' : 'prompt_tokens'],
    );
    final completion = _tokens(
      rawUsage[responses ? 'output_tokens' : 'completion_tokens'],
    );
    final reasoning = _tokens(
      outputDetails['reasoning_tokens'] ??
          (responses ? null : rawUsage['reasoning_tokens']),
    );
    final total = _tokens(rawUsage['total_tokens']);
    final output =
        !responses &&
            input != null &&
            completion != null &&
            reasoning != null &&
            total == input + completion + reasoning
        ? completion + reasoning
        : completion;
    final cacheRead = _tokens(
      inputDetails['cached_tokens'] ??
          (responses
              ? null
              : rawUsage['prompt_cache_hit_tokens'] ??
                    rawUsage['cached_tokens'] ??
                    rawUsage['cache_read_input_tokens']),
    );
    final cacheWrite = _tokens(
      inputDetails['cache_write_tokens'] ??
          (responses ? null : rawUsage['cache_created_input_tokens']),
    );
    return SessionModelFinish(
      reason: reason,
      rawFinish: rawFinish,
      cost: _billing(rawUsage['cost']) ?? frameCost ?? 0,
      usage: rawUsage.isEmpty
          ? null
          : {
              // SessionUsage.tokens stores exclusive billed groups, rather
              // than adding overlapping attribution to provider totals.
              'input': (input ?? 0) > (cacheRead ?? 0) + (cacheWrite ?? 0)
                  ? input! - (cacheRead ?? 0) - (cacheWrite ?? 0)
                  : 0,
              'output': (output ?? 0) > (reasoning ?? 0)
                  ? output! - (reasoning ?? 0)
                  : 0,
              'reasoning': reasoning ?? 0,
              'cache': {'read': cacheRead ?? 0, 'write': cacheWrite ?? 0},
            },
      native: native({...metadata, if (rawUsage.isNotEmpty) 'usage': rawUsage}),
    );
  }
}

/// Chat Completions has no per-call finished item. Finalize only on [DONE]
/// or a clean stream halt with a recorded finish reason, as upstream does.
final class _ChatParser extends _ModelParser {
  _ChatParser(super.key);
  final _tools = <int, _ToolFragment>{};
  int _lastIndex = 0;
  String? _reason, _raw;
  Map<String, Object?> _usage = const {};
  num? _cost;
  String? _reasoningField;

  @override
  Iterable<SessionStreamEvent> onHalt() {
    final reason = _reason;
    if (reason == null) {
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.interrupted,
        retryable: true,
        code: 'missing_finish_reason',
        message: 'Chat stream omitted finish_reason',
      );
    }
    final events = <SessionStreamEvent>[];
    closeBlocks(events);
    if (reason != 'length' && reason != 'content-filter') {
      final indices = _tools.keys.toList()..sort();
      for (final index in indices) {
        finishTool(events, _tools[index]!);
      }
    }
    events.add(
      finish(
        reason == 'stop' && hasCall ? 'tool-calls' : reason,
        _raw,
        _usage,
        frameCost: _cost,
      ),
    );
    return events;
  }

  @override
  Iterable<SessionStreamEvent> read(String frame) {
    if (frame == '[DONE]') return onHalt();
    final events = <SessionStreamEvent>[];
    final data = _object(jsonDecode(frame), 'Chat frame');
    if (data['error'] != null) {
      final error = _map(data['error']);
      throw _providerFailure(
        _string(error['code']) ?? _string(error['type']),
        category: _string(error['type']),
        evidence: frame,
      );
    }
    final choices = data['choices'];
    if (choices != null && choices is! List) {
      throw _malformed('Invalid Chat choices');
    }
    final choice = choices is List && choices.isNotEmpty
        ? _object(choices.first, 'Chat choice')
        : const <String, Object?>{};
    final usage = _map(data['usage'] ?? choice['usage']);
    if (usage.isNotEmpty) _usage = usage;
    _cost = _billing(data['cost']) ?? _cost;
    final chunk = _map(choice['delta']);
    if (choice['delta'] != null && choice['delta'] is! Map) {
      throw _malformed('Invalid Chat delta');
    }
    final rawText = chunk['content'] ?? chunk['refusal'];
    if (rawText != null && rawText is! String) {
      throw _malformed('Invalid Chat text delta');
    }
    final toolDeltas = chunk['tool_calls'];
    if (toolDeltas != null && toolDeltas is! List) {
      throw _malformed('Invalid Chat tool deltas');
    }
    final reasoning =
        _string(chunk['reasoning_content']) ?? _string(chunk['reasoning']);
    final details = chunk['reasoning_details'];
    final opaque = _string(chunk['reasoning_opaque']);
    if (_reason != null &&
        ((rawText is String && rawText.isNotEmpty) ||
            (toolDeltas is List && toolDeltas.isNotEmpty) ||
            (reasoning?.isNotEmpty ?? false) ||
            details != null ||
            opaque != null)) {
      throw _malformed('Chat sent content after the finish reason');
    }
    if (reasoning != null || details != null || opaque != null) {
      if (reasoning != null) {
        _reasoningField ??= chunk['reasoning_content'] is String
            ? 'reasoning_content'
            : 'reasoning';
      }
      final previous = _blocks['reasoning-0']?.native['reasoningDetails'];
      final metadata = <String, Object?>{
        'reasoningField': ?_reasoningField,
        'reasoningOpaque': ?opaque,
        if (details is List)
          'reasoningDetails': [if (previous is List) ...previous, ...details],
      };
      openBlock(events, 'reasoning-0', true, metadata: metadata);
      if (reasoning != null) delta(events, 'reasoning-0', reasoning, true);
    }
    if (rawText is String && rawText.isNotEmpty) {
      delta(events, 'text-0', rawText, false);
    }
    if (toolDeltas is List) {
      for (final value in toolDeltas) {
        final item = _object(value, 'Chat tool delta');
        final type = item['type'];
        if (type != null && type != 'function') {
          throw _malformed('Unsupported Chat tool delta');
        }
        final index = item['index'] ?? _lastIndex;
        if (index is! int || index < 0) {
          throw _malformed('Invalid Chat tool index');
        }
        _lastIndex = index;
        final tool = _tools.putIfAbsent(index, _ToolFragment.new);
        if (item['id'] case final String id when id.isNotEmpty) {
          if (tool.id != null && tool.id != id) {
            throw _malformed('Chat tool call ID changed');
          }
          tool.id = id;
        }
        if (item['function'] != null && item['function'] is! Map) {
          throw _malformed('Invalid Chat tool function');
        }
        final fn = _map(item['function']);
        if (fn['name'] case final String name when name.isNotEmpty) {
          if (tool.name != null && tool.name != name) {
            throw _malformed('Chat tool name changed');
          }
          tool.name = name;
        }
        if (item['extra_content'] case final Map<String, Object?> metadata) {
          tool.native = {...tool.native, 'extraContent': metadata};
        }
        final args = fn['arguments'];
        if (args != null && args is! String) {
          throw _malformed('Invalid Chat tool arguments');
        }
        toolInput(events, tool, _string(args) ?? '');
      }
    }
    if (choice['finish_reason'] case final String reason
        when reason.isNotEmpty) {
      _raw ??= _string(choice['native_finish_reason']) ?? reason;
      _reason ??= switch (reason) {
        'stop' => 'stop',
        'tool_calls' || 'function_call' => 'tool-calls',
        'length' => 'length',
        'content_filter' => 'content-filter',
        'error' => throw _providerFailure('server_error'),
        'network_error' => throw const SessionModelStreamException(
          kind: SessionModelErrorKind.interrupted,
          code: 'read_failed',
          message: 'The provider reported an interrupted stream',
          retryable: true,
        ),
        _ => 'unknown',
      };
    }
    return events;
  }
}

final class _ResponsesParser extends _ModelParser {
  _ResponsesParser(super.key);
  final _items = <int, String>{};
  final _phases = <String, String>{};
  final _tools = <String, _ToolFragment>{};
  // Finished functions leave _tools; only abandoned functions are sealed here.
  final _closedItems = <String>{};
  final _random = Random.secure();

  static const _hosted = {
    'web_search_call': 'web_search',
    'file_search_call': 'file_search',
    'code_interpreter_call': 'code_interpreter',
    'mcp_call': 'mcp',
  };

  String? _id(Map<String, Object?> event) =>
      _items[_tokens(event['output_index'])] ?? _string(event['item_id']);

  // A known output slot takes precedence over a changed provider item ID.
  // call_id is the invocation identity checked by the runner; it must not
  // collapse two distinct stream items into one at this protocol boundary.
  String _resolveItem(Map<String, Object?> item, int? index) =>
      _items[index] ?? _string(item['id']) ?? _newItemId(item['type']);

  String _newItemId(Object? type) {
    final prefix = switch (type) {
      'message' => 'msg',
      'reasoning' => 'rs',
      'function_call' => 'fc',
      'custom_tool_call' => 'ctc',
      'compaction' => 'cmp',
      _ => 'item',
    };
    final hex = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return [prefix, hex].join('_');
  }

  static bool _explicitlyIncomplete(Object? status) =>
      status == 'incomplete' ||
      status == 'failed' ||
      status == 'cancelled' ||
      status == 'canceled';

  void _abandonTool(String id) {
    _tools.remove(id);
    _closedItems.add(id);
  }

  Map<String, Object?> _itemNative(String id) => {
    'itemId': id,
    'phase': ?_phases[id],
  };

  @override
  Iterable<SessionStreamEvent> read(String frame) {
    if (frame == '[DONE]') return const []; // Not a Responses terminal.
    final event = _object(jsonDecode(frame), 'Responses frame');
    final type = _required(event['type'], 'event type');
    final out = <SessionStreamEvent>[];
    switch (type) {
      case 'response.output_text.delta':
      case 'response.refusal.delta':
        final id = _id(event) ?? 'text-0';
        final value = event['delta'];
        if (value is! String) throw _malformed('Invalid Responses text delta');
        delta(out, id, value, false, metadata: _itemNative(id));
      case 'response.output_text.done':
      case 'response.refusal.done':
        final id = _id(event) ?? 'text-0';
        final value = _string(event['text'] ?? event['refusal']);
        // Text done is for one content part. The item is finalized by item.done.
        if (value != null && !_blocks.containsKey(id)) {
          delta(out, id, value, false, metadata: _itemNative(id));
        }
      case 'response.reasoning_summary_text.delta':
      case 'response.reasoning_text.delta':
      case 'response.reasoning.delta':
        final id = _required(_id(event), 'reasoning item ID');
        final index =
            _tokens(event['summary_index'] ?? event['content_index']) ?? 0;
        final value = event['delta'];
        if (value is! String) {
          throw _malformed('Invalid Responses reasoning delta');
        }
        delta(out, '$id:$index', value, true, metadata: {'itemId': id});
      case 'response.reasoning_summary_part.added':
        final id = _required(_id(event), 'reasoning item ID');
        final index = _tokens(event['summary_index']) ?? 0;
        openBlock(out, '$id:$index', true, metadata: {'itemId': id});
      case 'response.reasoning_summary_text.done':
      case 'response.reasoning_text.done':
      case 'response.reasoning.done':
      case 'response.reasoning_summary_part.done':
        final id = _required(_id(event), 'reasoning item ID');
        final index =
            _tokens(event['summary_index'] ?? event['content_index']) ?? 0;
        final finalText = _string(event['text'] ?? _map(event['part'])['text']);
        final block = _blocks['$id:$index'];
        if (finalText != null &&
            block?.closed != true &&
            block?.hasDelta != true) {
          delta(out, '$id:$index', finalText, true, metadata: {'itemId': id});
        }
      // The item may still supply encrypted reasoning after text.done.
      case 'response.output_item.added':
        final item = _object(event['item'], 'Responses output item');
        final index = _tokens(event['output_index']);
        final id = _resolveItem(item, index);
        if (index != null) _items[index] = id;
        if (_string(item['phase']) case final phase?) _phases[id] = phase;
        switch (item['type']) {
          case 'message':
            for (final block in _blocks.values.where(
              (b) => !b.reasoning && b.id != id,
            )) {
              endBlock(out, block.id);
            }
          case 'reasoning':
            openBlock(out, '$id:0', true, metadata: {'itemId': id});
          case 'function_call':
            final callId = _nonEmptyString(item['call_id']);
            if (_explicitlyIncomplete(item['status'])) {
              _abandonTool(id);
            } else if (callId != null &&
                !_closedItems.contains(id) &&
                !_tools.containsKey(id)) {
              final tool = _tools[id] = _function(id, callId, item);
              toolInput(out, tool, _string(item['arguments']) ?? '');
            }
        }
      case 'response.function_call_arguments.delta':
      case 'response.function_call_arguments.done':
        final id = _required(_id(event), 'function item ID');
        final tool = _tools[id];
        if (tool == null || _closedItems.contains(id)) break;
        if (type.endsWith('.delta')) {
          final value = event['delta'];
          if (value is! String) {
            throw _malformed('Invalid Responses tool delta');
          }
          toolInput(out, tool, value);
        } else if (event['arguments'] case final String completeArguments) {
          final soFar = tool.raw.toString();
          if (completeArguments.startsWith(soFar)) {
            toolInput(out, tool, completeArguments.substring(soFar.length));
          } else {
            // The provider's final arguments can correct earlier deltas. They
            // are still just arguments, not a completed call.
            tool.raw
              ..clear()
              ..write(completeArguments);
          }
        }
      case 'response.output_item.done':
        final item = _object(event['item'], 'Responses output item');
        // Use an existing slot, but only item.added can register one.
        final id = _resolveItem(item, _tokens(event['output_index']));
        _finishItem(out, id, item);
      case 'response.completed':
      case 'response.incomplete':
        final response = event['response'] == null
            ? const <String, Object?>{}
            : _object(event['response'], 'Responses terminal');
        if (response['status'] == 'failed') {
          final error = _map(response['error']);
          throw _providerFailure(
            _string(error['code']) ?? _string(error['type']),
            category: _string(error['type']),
            evidence: frame,
          );
        }
        final status = response['status'];
        if (status != null &&
            status !=
                (type == 'response.completed' ? 'completed' : 'incomplete')) {
          throw _malformed('Conflicting Responses terminal status');
        }
        final output = response['output'];
        if (output != null && output is! List) {
          throw _malformed('Invalid Responses terminal output');
        }
        if (type == 'response.completed') {
          if (output is List) {
            for (var index = 0; index < output.length; index++) {
              final item = _object(output[index], 'Responses terminal item');
              // A terminal array can settle a tracked function, not author
              // message text. Only item.done can replace streamed text.
              if (item['type'] != 'function_call') continue;
              final id = _resolveItem(item, index);
              if (_tools.containsKey(id)) _finishItem(out, id, item);
            }
          }
          // Some streams never send item.done or terminal output. A proper
          // response.completed confirms still-open calls, except items the
          // provider previously marked incomplete. Malformed inputs still
          // produce input errors rather than executable calls.
          for (final tool in _tools.values) {
            if (tool.id != null && tool.name != null) finishTool(out, tool);
          }
          _tools.clear();
        }
        closeBlocks(out);
        final raw = _string(_map(response['incomplete_details'])['reason']);
        final reason = switch (raw) {
          'max_output_tokens' => 'length',
          'content_filter' => 'content-filter',
          _ when hasCall => 'tool-calls',
          null when type == 'response.completed' => 'stop',
          _ => 'unknown',
        };
        out.add(
          finish(
            reason,
            raw,
            _map(response['usage']),
            responses: true,
            metadata: {
              'responseId': ?_string(response['id']),
              'serviceTier': ?_string(response['service_tier']),
            },
            frameCost: _billing(event['cost'] ?? response['cost']),
          ),
        );
      case 'error':
      case 'response.failed':
        final nested = _map(event['error'] ?? _map(event['response'])['error']);
        throw _providerFailure(
          _string(event['code']) ??
              _string(nested['code']) ??
              _string(nested['type']),
          category: _string(nested['type']),
          evidence: frame,
        );
      case 'response.cancelled':
        throw const SessionModelStreamException(
          kind: SessionModelErrorKind.interrupted,
          code: 'provider_cancelled',
          retryable: true,
          message: 'The provider cancelled the response',
        );
    }
    return out;
  }

  _ToolFragment _function(
    String id,
    String callId,
    Map<String, Object?> item,
  ) => _ToolFragment()
    ..id = callId
    ..name = _nonEmptyString(item['name'])
    ..namespace = _string(item['namespace'])
    ..native = {'itemId': id, 'namespace': ?_string(item['namespace'])};

  void _finishFunction(
    List<SessionStreamEvent> out,
    String id,
    Map<String, Object?> item,
  ) {
    final callId = _nonEmptyString(item['call_id']);
    final status = item['status'];
    if (status != null && status != 'completed') {
      _abandonTool(id);
      return;
    }
    final name = _nonEmptyString(item['name']);
    // A terminal item lacking call identity cannot create a call. If its
    // stream item already has a complete identity, finishAll may settle it.
    if (callId == null || name == null) return;
    if (_closedItems.contains(id)) return;
    // An independent item.done opens a fresh lifecycle when nothing is pending.
    // The runner handles duplicate invocation IDs.
    final tool = _tools.remove(id) ?? _function(id, callId, item);
    if (tool.id != callId || (tool.name != null && tool.name != name)) {
      throw _malformed('Responses tool call identity changed');
    }
    tool.name ??= name;
    final arguments = item['arguments'];
    if (arguments != null && arguments is! String) {
      throw _malformed('Invalid Responses tool arguments');
    }
    finishTool(out, tool, finalRaw: _string(arguments));
  }

  void _finishItem(
    List<SessionStreamEvent> out,
    String id,
    Map<String, Object?> item,
  ) {
    final type = item['type'];
    if (type == 'function_call') {
      _finishFunction(out, id, item);
      return;
    }
    if (!_closedItems.add(id)) return;
    if (_string(item['phase']) case final phase?) _phases[id] = phase;
    switch (type) {
      case 'message':
        final parts = <String>[];
        final content = item['content'];
        if (content is List) {
          for (final value in content) {
            final part = _map(value);
            final text = switch (part['type']) {
              'output_text' => _string(part['text']),
              'refusal' => _string(part['refusal']),
              _ => null,
            };
            if (text != null) parts.add(text);
          }
        }
        // A valid empty part replaces a draft, but never starts a new block.
        final finalText = parts.isEmpty ? null : parts.join();
        if (_blocks.containsKey(id) || finalText?.isNotEmpty == true) {
          openBlock(out, id, false, metadata: _itemNative(id));
        }
        endBlock(out, id, text: finalText);
      case 'reasoning':
        final summaries = item['summary'];
        final metadata = {
          'itemId': id,
          if (item.containsKey('encrypted_content'))
            'reasoningEncryptedContent': item['encrypted_content'],
        };
        if (summaries is List) {
          for (var index = 0; index < summaries.length; index++) {
            final text = _string(_map(summaries[index])['text']);
            if (text == null) continue;
            openBlock(out, '$id:$index', true, metadata: metadata);
            endBlock(out, '$id:$index', text: text);
          }
        }
        if (item['encrypted_content'] != null &&
            !_blocks.containsKey('$id:0')) {
          openBlock(out, '$id:0', true, metadata: metadata);
        }
        for (final block in _blocks.values.where(
          (block) => block.reasoning && block.native['itemId'] == id,
        )) {
          block.native = {...block.native, ...metadata};
          endBlock(out, block.id);
        }
      case 'custom_tool_call':
      case 'image_generation_call':
      case 'compaction':
        throw _malformed('Unsupported Responses output item: $type');
      default:
        final toolName = _hosted[type];
        if (toolName == null) return;
        final input = switch (toolName) {
          'web_search' => _map(item['action']),
          'file_search' => {'queries': item['queries'] ?? const []},
          'code_interpreter' => {
            'code': ?item['code'],
            'container_id': ?item['container_id'],
          },
          'mcp' => {
            'server_label': ?item['server_label'],
            'name': ?item['name'],
            'arguments': ?item['arguments'],
          },
          _ => const <String, Object?>{},
        };
        final failure = item['error'] != null || item['status'] == 'failed';
        final metadata = native({
          'itemId': id,
          'hostedItem': {...item, 'id': id},
        });
        out
          ..add(
            SessionToolCall(
              id: id,
              name: toolName,
              input: input,
              providerExecuted: true,
              native: metadata,
            ),
          )
          ..add(
            SessionToolResult(
              id: id,
              name: toolName,
              providerExecuted: true,
              native: metadata,
              error: failure
                  ? {
                      'type': 'tool.provider-failed',
                      'message': 'Provider-run tool failed',
                    }
                  : null,
              content: failure
                  ? const []
                  : [
                      {'type': 'text', 'text': jsonEncode(item)},
                    ],
            ),
          );
    }
  }
}
