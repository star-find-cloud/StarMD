import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../models/model_config.dart';
import '../oauth/chatgpt_evidence.dart';
import '../oauth/chatgpt_http_client.dart';
import 'chat_session.dart';
import 'debug_usage.dart';
import 'model_tool_protocol.dart';

/// One short-lived client per request, exact HTTPS endpoint, no redirects.
/// Injecting a client permits isolated TLS fixtures without changing OS trust.
class ModelHttpTransport {
  ModelHttpTransport({
    HttpClient Function()? clientFactory,
    this.deadline = const Duration(minutes: 2),
    this.idleTimeout = const Duration(seconds: 30),
  }) : injectedClient = clientFactory,
       _clientFactory = clientFactory ?? HttpClient.new;

  /// Host-owned HTTPS client override shared with the streaming session.
  final HttpClient Function()? injectedClient;
  final HttpClient Function() _clientFactory;
  final Duration deadline, idleTimeout;
  static const maxRequestBytes = 2 * 1024 * 1024;
  static const maxResponseBytes = 4 * 1024 * 1024;
  static const _maxDiagnosticBytes = 16384;

  /// Plain text only. Tool calls are neither run nor returned, and a reply
  /// without any text is not a usable answer.
  Future<String> send({
    required ModelConfig model,
    required String key,
    required List<Map<String, String>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
  }) async {
    final turn = await sendTurn(
      model: model,
      key: key,
      messages: messages,
      cancellation: cancellation,
      onDelta: onDelta,
    );
    if (turn.text.trim().isEmpty) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return turn.text;
  }

  Future<ModelTurn> sendTurn({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    String? effort,
    ChatGptEvidence? evidence,
    int? outputTokens,
  }) => _request(
    model: model,
    key: key,
    messages: messages,
    cancellation: cancellation,
    onDelta: onDelta,
    tools: tools,
    effort: effort,
    evidence: evidence,
    outputTokens: outputTokens,
  );

  /// Checks one completed inference without sending conversation or tool data.
  Future<ModelIdentity> verify(ModelConfig model, String key) async {
    final identity = _IdentityFields();
    final sink = model.chatGptSubscription ? ChatGptEvidence.debugSink : null;
    final evidence = sink == null ? null : ChatGptEvidence(sink);
    evidence?.beginRound();
    await _request(
      model: model,
      key: key,
      messages: const [
        {'role': 'user', 'content': 'Reply with OK.'},
      ],
      cancellation: ChatCancellation(),
      onDelta: (_) {},
      identity: identity,
      evidence: evidence,
    );
    return (model: identity.model, fingerprint: identity.fingerprint);
  }

  static bool _requestsUsageFrame(ModelConfig model) =>
      model.protocol == ModelProtocol.chatCompletions &&
      model.provider == ModelProvider.openai &&
      Uri.parse(model.endpoint).host == 'api.openai.com';

  static Map<String, Object?> wirePayload(
    ModelConfig model,
    List<Map<String, Object?>> messages,
    List<ModelTool> tools,
    String? effort, {
    int outputReserve = 4096,
  }) {
    final subscription = model.chatGptSubscription;
    final definitions = [
      for (final tool in tools) tool.definition(model.protocol),
    ];
    return {
      'model': model.model,
      'stream': true,
      if (tools.isNotEmpty)
        'tools': subscription
            ? [
                {
                  'type': 'namespace',
                  'name': ModelTool.subscriptionNamespace,
                  'description':
                      'Authorized local operations for this request: '
                      '${tools.map((tool) => tool.name).join(', ')}.',
                  'tools': definitions,
                },
              ]
            : definitions,
      if (model.protocol == ModelProtocol.responses) ...{
        if (effort != null) 'reasoning': {'effort': effort},
        'input': [
          for (final message in messages)
            if (subscription && message['role'] == 'system')
              {...message, 'role': 'developer'}
            else
              message,
        ],
        'store': false,
        if (!subscription) 'max_output_tokens': outputReserve,
        if (tools.isNotEmpty) 'include': ['reasoning.encrypted_content'],
      } else ...{
        if (_requestsUsageFrame(model))
          'stream_options': {'include_usage': true},
        if (effort != null && !(model.officialDeepSeekChat && effort == 'none'))
          'reasoning_effort': effort,
        'messages': messages,
        'max_tokens': outputReserve,
        // Restored conversations do not retain provider reasoning from
        // earlier turns. DeepSeek requires it when thinking and tools mix.
        if (model.officialDeepSeekChat &&
            (tools.isNotEmpty ||
                effort != null ||
                messages.any((message) => message['role'] == 'tool')))
          'thinking': {
            'type': effort == null || effort == 'none' ? 'disabled' : 'enabled',
          },
      },
    };
  }

  Future<ModelTurn> _request({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    String? effort,
    _IdentityFields? identity,
    ChatGptEvidence? evidence,
    int? outputTokens,
  }) async {
    cancellation.check();
    model.scope.authorize(CredentialPurpose.model, model.endpoint, model.id);
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
    final base = Uri.parse(model.endpoint);
    if (effort != null && !ModelConfig.validEffort(effort)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final subscription = model.chatGptSubscription;
    final uri = subscription
        ? Uri.https('api.openai.com', '/v1/responses')
        : base.replace(
            path:
                '${base.path.replaceFirst(RegExp(r'/+$'), '')}/${model.protocol == ModelProtocol.responses ? 'responses' : 'chat/completions'}',
          );
    final payload = utf8.encode(
      jsonEncode(
        wirePayload(
          model,
          messages,
          tools,
          effort,
          // Callers send the reserve they subtracted from their input budget.
          outputReserve: identity == null ? outputTokens ?? 4096 : 256,
        ),
      ),
    );
    if (payload.length > maxRequestBytes) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 15);
    var finished = false, timedOut = false;
    cancellation.whenCancelled.then((_) {
      if (!finished) client.close(force: true);
    });
    final timer = Timer(deadline, () {
      timedOut = true;
      client.close(force: true);
    });
    try {
      if (subscription && _clientFactory == HttpClient.new) {
        await configureChatGptHttpClient(client, uri);
        cancellation.check();
      }
      final request = await client.postUrl(uri).timeout(idleTimeout);
      cancellation.check();
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      if (subscription) request.contentLength = payload.length;
      final settle = DebugUsage.active != null && DebugUsage.covers(model)
          ? DebugUsage.active!.begin()
          : null;
      final report = cancellation.beginUsage(payload.length);
      request.add(payload);
      final response = await request.close().timeout(idleTimeout);
      cancellation.check();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw const AppError(AppErrorCode.modelRedirectRejected);
      }
      if (subscription && response.statusCode >= 400 ||
          !subscription && [400, 422].contains(response.statusCode)) {
        final detail = await _subscriptionBody(response.timeout(idleTimeout));
        if (detail.error case final code?
            when subscription || code == AppErrorCode.modelContextTooLarge) {
          throw AppError(code);
        }
      }
      if ([401, 403].contains(response.statusCode)) {
        throw const AppError(AppErrorCode.modelAuthenticationFailed);
      }
      if (response.statusCode == 429) {
        throw const AppError(AppErrorCode.modelRateLimited);
      }
      if ([408, 504].contains(response.statusCode)) {
        throw const AppError(AppErrorCode.modelTimeout);
      }
      if (response.statusCode == 413) {
        throw const AppError(AppErrorCode.modelContextTooLarge);
      }
      if (effort != null && [400, 422].contains(response.statusCode)) {
        throw const AppError(AppErrorCode.modelRequestWithEffortRejected);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw const AppError(AppErrorCode.modelRequestFailed);
      }
      final mime = subscription
          ? _subscriptionMime(response.headers)
          : response.headers.contentType?.mimeType;
      Stream<List<int>> incoming = response.timeout(idleTimeout);
      if (subscription && mime == null) {
        incoming = _untypedSubscriptionBody(incoming, response.statusCode);
      } else if (mime != 'text/event-stream') {
        if (subscription) {
          final detail = await _subscriptionBody(incoming);
          if (detail.error case final code?) throw AppError(code);
          final media = switch (mime) {
            null => 'missing',
            'text/html' => 'html',
            'text/plain' => 'plain',
            'application/json' => 'json',
            final String value when value.endsWith('+json') => 'json',
            _ => 'other',
          };
          throw ModelStreamFormatError(
            status: response.statusCode,
            media: media,
            shape: detail.shape,
          );
        }
        throw const AppError(AppErrorCode.modelStreamingRequired);
      }
      // Only connection errors while reading SSE indicate a broken stream.
      incoming = incoming.handleError(
        (_) => throw const AppError(AppErrorCode.modelStreamInterrupted),
        test: (error) => error is HttpException || error is SocketException,
      );
      var bytes = 0;
      final body = incoming.map((chunk) {
        cancellation.check();
        bytes += chunk.length;
        if (bytes > maxResponseBytes) {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        return chunk;
      });
      final output = await _events(
        body.transform(utf8.decoder).transform(const LineSplitter()),
        model.protocol,
        onDelta,
        identity,
        subscription ? tools.map((t) => t.name).toSet() : null,
        settle,
        report,
      );
      cancellation.check();
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      // Only an entirely empty answer is invalid here. Calls nobody offered
      // are returned for the caller to discard and never run; the caller
      // decides whether their text is still a usable answer.
      if (output.text.trim().isEmpty && output.calls.isEmpty) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      if (subscription && evidence != null) {
        evidence.accepted(messages);
        for (final call in output.calls) {
          if (call.name == 'read_markdown') evidence.received(call.id);
        }
        evidence.completed();
      }
      return output;
    } on AppError {
      cancellation.check();
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      rethrow;
    } on HandshakeException {
      cancellation.check();
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      throw const AppError(AppErrorCode.serverVerificationFailed);
    } on TimeoutException {
      cancellation.check();
      throw const AppError(AppErrorCode.modelTimeout);
    } on SocketException {
      cancellation.check();
      throw AppError(
        timedOut ? AppErrorCode.modelTimeout : AppErrorCode.modelRequestFailed,
      );
    } catch (_, stack) {
      cancellation.check();
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      Error.throwWithStackTrace(
        const AppError(AppErrorCode.modelResponseInvalid),
        stack,
      );
    } finally {
      finished = true;
      timer.cancel();
      client.close(force: true);
    }
  }

  static AppErrorCode? _subscriptionError(Object? error) {
    if (error is! Map) return null;
    return switch (error['code']) {
      'context_length_exceeded' ||
      'input_too_long' => AppErrorCode.modelContextTooLarge,
      'subscription_sharing_usage_limit_exceeded' =>
        AppErrorCode.chatGptUsageLimit,
      'subscription_sharing_usage_unavailable' ||
      'subscription_sharing_user_unavailable' =>
        AppErrorCode.chatGptUsageUnavailable,
      'subscription_sharing_invalid_user' ||
      'chatpass_v2_scope_not_authorized' ||
      'chatpass_v2_invalid_authorization_context' =>
        AppErrorCode.modelAuthenticationFailed,
      _ => null,
    };
  }

  static String? _subscriptionMime(HttpHeaders headers) {
    final values = headers[HttpHeaders.contentTypeHeader];
    if (values == null) return null;
    if (values.length != 1) return 'other';
    return values.single.split(';').first.trim().toLowerCase();
  }

  /// Some subscription responses omit Content-Type. Preserve the first bytes
  /// for the normal event parser, including a marker split across packets.
  static Stream<List<int>> _untypedSubscriptionBody(
    Stream<List<int>> body,
    int status,
  ) async* {
    final prefix = <int>[];
    var start = 0;
    var streaming = false;
    await for (final chunk in body) {
      if (streaming) {
        yield chunk;
        continue;
      }
      final room = _maxDiagnosticBytes - prefix.length;
      prefix.addAll(chunk.take(room));
      while (start < prefix.length &&
          (prefix[start] == 10 || prefix[start] == 13)) {
        start++;
      }
      final marker = utf8.decode(
        prefix.skip(start).take(12).toList(),
        allowMalformed: true,
      );
      if (_startsWithEventField(marker)) {
        streaming = true;
        yield prefix;
        if (chunk.length > room) yield chunk.sublist(room);
      } else if (prefix.length == _maxDiagnosticBytes) {
        break;
      }
    }
    if (streaming) return;
    final detail = _classifySubscriptionBody(prefix);
    if (detail.error case final code?) throw AppError(code);
    throw ModelStreamFormatError(
      status: status,
      media: 'missing',
      shape: detail.shape,
    );
  }

  static bool _startsWithEventField(String text) =>
      text.startsWith('data:') ||
      text.startsWith('event:') ||
      text.startsWith(':');

  /// Only the body category and an allowlisted business error leave this
  /// boundary. No header values, response fields or raw text enter diagnostics.
  static Future<({String shape, AppErrorCode? error})> _subscriptionBody(
    Stream<List<int>> body,
  ) async {
    final bytes = <int>[];
    await for (final chunk in body) {
      final room = _maxDiagnosticBytes - bytes.length;
      bytes.addAll(chunk.take(room));
      if (bytes.length == _maxDiagnosticBytes) break;
    }
    return _classifySubscriptionBody(bytes);
  }

  static ({String shape, AppErrorCode? error}) _classifySubscriptionBody(
    List<int> bytes,
  ) {
    final sample = utf8.decode(bytes, allowMalformed: true).trim();
    if (sample.isEmpty) return (shape: 'empty', error: null);
    if (RegExp(
      r'^<(?:!doctype\s+html\b|html\b|head\b|body\b)',
      caseSensitive: false,
    ).hasMatch(sample)) {
      return (shape: 'html', error: null);
    }
    if (_startsWithEventField(sample)) {
      return (shape: 'sseLike', error: null);
    }
    try {
      final object = jsonDecode(sample);
      if (object is Map) {
        final nested = object['response'];
        final error =
            object['error'] ?? (nested is Map ? nested['error'] : null);
        if (error != null ||
            object['detail'] != null ||
            object['type'] == 'error') {
          return (
            shape: 'jsonError',
            error: _subscriptionError(error ?? object),
          );
        }
        if (object['object'] == 'response' || object['output'] is List) {
          return (shape: 'jsonResponse', error: null);
        }
      }
      return (shape: 'jsonOther', error: null);
    } on FormatException {
      return (shape: 'other', error: null);
    }
  }

  static int? _tokenCount(Object? usage, String field) {
    if (usage is! Map) return null;
    final count = usage[field];
    return count is int && count >= 0 ? count : null;
  }

  static ModelTurn _completedResponse(
    Map<String, dynamic> value,
    Set<String>? subscriptionTools,
  ) {
    if (value['status'] != 'completed') {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    final text = StringBuffer();
    final items = (value['output'] as List).cast<Map<String, dynamic>>();
    final calls = <ModelToolCall>[];
    for (final item in items) {
      if (item['type'] == 'function_call') {
        if (item['status'] != null && item['status'] != 'completed' ||
            subscriptionTools != null &&
                (item['namespace'] != ModelTool.subscriptionNamespace ||
                    !subscriptionTools.contains(item['name']))) {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        calls.add(
          ModelToolCall(
            (item['call_id'] as String?) ?? '',
            item['name'] as String,
            item['arguments'] as String,
            namespace: subscriptionTools == null
                ? null
                : ModelTool.subscriptionNamespace,
          ),
        );
      }
      if (item['type'] != 'message') continue;
      for (final part in item['content'] as List) {
        if (part['type'] == 'output_text') text.write(part['text'] as String);
      }
    }
    return _checkedTurn(
      ModelTurn(
        text.toString(),
        inputTokens: _tokenCount(value['usage'], 'input_tokens'),
        totalTokens: _tokenCount(value['usage'], 'total_tokens'),
        calls: calls,
        continuation: [
          for (final item in items)
            if ([
              'function_call',
              'message',
              'reasoning',
            ].contains(item['type']))
              item,
        ],
      ),
    );
  }

  /// Incomplete Responses snapshots can include text not sent as deltas.
  /// Never collect reasoning or function calls from a partial snapshot.
  static String _incompleteText(Object? items) {
    if (items is! List) return '';
    final text = StringBuffer();
    for (final item in items) {
      if (item case {'type': 'message', 'content': final List parts}) {
        for (final part in parts) {
          if (part case {'type': 'output_text', 'text': final String value}) {
            text.write(value);
          }
        }
      }
    }
    return text.toString();
  }

  /// Malformed names, oversized arguments and absurd call counts stay fatal.
  /// Unusable call ids are remapped locally so the paid output is kept and
  /// every result still pairs with its call.
  static ModelTurn _checkedTurn(ModelTurn turn) {
    final calls = turn.calls;
    if (calls.length > ChatToolFragments.maxCalls ||
        calls.any(
          (c) =>
              c.name.isEmpty ||
              c.name.length > 128 ||
              c.arguments.length > maxRequestBytes,
        )) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return turn.withUniqueCallIds(<String>{});
  }

  static Future<ModelTurn> _events(
    Stream<String> lines,
    ModelProtocol protocol,
    void Function(String) onDelta,
    _IdentityFields? identity,
    Set<String>? subscriptionTools,
    void Function(int?, int?)? settle,
    void Function(Map?) report,
  ) async {
    final output = StringBuffer();
    final reasoning = StringBuffer();
    final fragments = ChatToolFragments();
    final data = <String>[];
    var started = false, done = false;
    String? finishReason;
    int? inputTokens, totalTokens;
    ModelTurn? complete;
    void event({bool eof = false}) {
      if (data.isEmpty) return;
      final raw = data.join('\n');
      data.clear();
      if (raw.trim() == '[DONE]') {
        done = true;
        return;
      }
      final Map<String, dynamic> value;
      try {
        value = jsonDecode(raw) as Map<String, dynamic>;
      } on FormatException catch (error) {
        // A framed syntax error is distinct from a stream cut inside JSON.
        if (eof && raw.trim().isNotEmpty && error.offset == raw.length) {
          throw const AppError(AppErrorCode.modelStreamInterrupted);
        }
        rethrow;
      }
      // Error and incomplete events may carry usage for a billable request.
      final source = protocol == ModelProtocol.responses
          ? value['response']
          : value;
      final usage = source is Map ? source['usage'] : null;
      if (usage is Map) {
        report(usage);
        if (protocol == ModelProtocol.chatCompletions) {
          inputTokens = _tokenCount(usage, 'prompt_tokens') ?? inputTokens;
          totalTokens = _tokenCount(usage, 'total_tokens') ?? totalTokens;
          settle?.call(inputTokens, totalTokens);
        }
      }
      if (value['error'] != null ||
          value['type'] == 'error' ||
          value['type'] == 'response.failed') {
        if (subscriptionTools != null) {
          final response = value['response'];
          final error = response is Map
              ? response['error']
              : value['error'] ?? value;
          final code = _subscriptionError(error);
          if (code != null) throw AppError(code);
        }
        throw const AppError(AppErrorCode.modelRequestFailed);
      }
      String? delta;
      if (protocol == ModelProtocol.responses) {
        if (value['type'] case final String type
            when type.startsWith('response.')) {
          started = true;
        }
        if (value['response'] case final Map<String, dynamic> response) {
          identity?.read(response);
        }
        if (value['type'] == 'response.output_text.delta') {
          delta = value['delta'] as String;
        }
        if (value['type'] == 'response.completed') {
          complete = _completedResponse(
            value['response'] as Map<String, dynamic>,
            subscriptionTools,
          );
        }
        if (value['type'] == 'response.incomplete') {
          if (value['response']?['incomplete_details']?['reason'] ==
              'max_output_tokens') {
            final text = _incompleteText(value['response']['output']);
            if (text.length > output.length &&
                text.startsWith(output.toString())) {
              onDelta(text.substring(output.length));
            }
            throw const AppError(AppErrorCode.modelOutputLimit);
          }
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
      } else {
        identity?.read(value);
        if (value['choices'] == null && value.containsKey('usage')) return;
        final choices = value['choices'] as List;
        if (choices.isEmpty) {
          return; // Usage-only events are legal for compatible providers.
        }
        started = true;
        final choice = choices.first as Map;
        final fields = choice['delta'] as Map?;
        delta = fields?['content'] as String?;
        final finish = choice['finish_reason'] as String?;
        if (finish == 'length') {
          // This last chunk may contain both visible text and truncated calls.
          if (delta != null && delta.isNotEmpty) onDelta(delta);
          throw const AppError(AppErrorCode.modelOutputLimit);
        }
        reasoning.write(fields?['reasoning_content'] as String? ?? '');
        final toolCalls = fields?['tool_calls'] as List?;
        if (toolCalls != null) fragments.add(toolCalls);
        if (finish != null) {
          if (finish != 'stop' && finish != 'tool_calls') {
            throw const AppError(AppErrorCode.modelResponseInvalid);
          }
          finishReason = finish;
        }
      }
      if (delta != null && delta.isNotEmpty) {
        output.write(delta);
        onDelta(delta);
      }
    }

    await for (final line in lines) {
      if (line.isEmpty) {
        event();
        if (done || complete != null) break;
      } else if (line.startsWith('data:')) {
        data.add(line.substring(5).trimLeft());
      }
    }
    event(eof: true);
    if (started && !done && complete == null) {
      throw const AppError(AppErrorCode.modelStreamInterrupted);
    }
    if (protocol == ModelProtocol.responses) {
      if (complete == null) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      return complete!;
    }
    final calls = fragments.finish();
    if (!done ||
        finishReason == null ||
        (finishReason == 'tool_calls') != calls.isNotEmpty) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    final text = output.toString();
    return _checkedTurn(
      ModelTurn(
        text,
        inputTokens: inputTokens,
        totalTokens: totalTokens,
        calls: calls,
        continuation: [
          if (calls.isNotEmpty)
            {
              'role': 'assistant',
              'content': text,
              if (reasoning.isNotEmpty)
                'reasoning_content': reasoning.toString(),
              'tool_calls': [for (final call in calls) call.chatItem],
            },
        ],
      ),
    );
  }
}

class _IdentityFields {
  String? model, fingerprint;

  void read(Map<String, dynamic> fields) {
    model = _merge(model, fields['model']);
    fingerprint = _merge(fingerprint, fields['system_fingerprint']);
  }

  String? _merge(String? previous, Object? value) {
    if (value == null || value == '') return previous;
    if (value is! String ||
        value.length > 256 ||
        RegExp(r'[\s\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
            .hasMatch(value) ||
        (previous != null && previous != value)) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return value;
  }
}
