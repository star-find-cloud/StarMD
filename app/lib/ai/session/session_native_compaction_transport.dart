// OpenCode v2.5.0: protocols/utils/responses-{compaction,checkpoint}.ts.
part of 'session_model_transport.dart';

extension OpenCodeNativeCompactionTransport on OpenCodeModelTransport {
  Future<SessionNativeCompactionResult> compact(
    SessionRunnerRequest request,
    SessionNativeCompactionMode mode,
  ) async {
    final cancellation = request.cancellation;
    cancellation.check();
    final (:config, :key) = await authorize(request.model);
    cancellation.check();
    if (!supportsOpenCodeNativeCompaction(config)) {
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.provider,
        code: 'unsupported_operation',
        message: 'Native compaction is not available on this model route',
      );
    }
    config.scope.authorize(CredentialPurpose.model, config.endpoint, config.id);
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.provider,
        code: 'credential_invalid',
        message: 'Invalid model authorization',
      );
    }
    final trigger = mode == SessionNativeCompactionMode.trigger;
    final ordinary = sessionModelPayload(config, request);
    final input = [
      for (final item
          in (ordinary['input'] as List).cast<Map<String, Object?>>())
        if (item['role'] == 'system') {...item, 'role': 'developer'} else item,
      if (trigger) const {'type': 'compaction_trigger'},
    ];
    final body = trigger
        ? {...ordinary, 'input': input}
        : {
            'model': ordinary['model'],
            'input': input,
            for (final field in ['reasoning', 'tools', 'include'])
              if (ordinary.containsKey(field)) field: ordinary[field],
          };
    final uri = Uri.parse(
      config.endpoint + (trigger ? '/responses' : '/responses/compact'),
    );
    final payload = utf8.encode(jsonEncode(body));
    final client = _clientFactory();
    var done = false, timedOut = false, reading = false;
    final duration = deadline;
    final timer = duration == null
        ? null
        : Timer(duration, () {
            timedOut = true;
            client.close(force: true);
          });
    unawaited(
      cancellation.whenInterrupted.then((_) {
        if (!done) client.close(force: true);
      }),
    );
    try {
      final reply = await _wait(() async {
        final outbound = await client.postUrl(uri);
        cancellation.check();
        outbound
          ..followRedirects = false
          ..contentLength = payload.length;
        outbound.headers.contentType = ContentType.json;
        outbound.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
        outbound.headers.set(
          HttpHeaders.acceptHeader,
          trigger ? 'text/event-stream' : 'application/json',
        );
        outbound.add(payload);
        return outbound.close();
      }());
      cancellation.check();
      final idle = idleTimeout;
      final incoming = idle == null ? reply : reply.timeout(idle);
      if (reply.statusCode < 200 || reply.statusCode >= 300) {
        final detail = reply.statusCode >= 400
            ? await OpenCodeModelTransport._errorDetail(incoming)
            : null;
        throw OpenCodeModelTransport._httpFailure(reply, detail);
      }
      reading = true;
      final mime = reply.headers.contentType?.mimeType;
      final model = request.model;
      final SessionNativeCompactionResult result;
      if (trigger) {
        if (mime != 'text/event-stream') {
          throw _malformed('Compaction response is not an event stream');
        }
        result = await _readCompactionTrigger(
          OpenCodeModelTransport._frames(incoming),
          model,
          cancellation.check,
        );
      } else {
        if (mime != 'application/json') {
          throw _malformed('Compaction response is not JSON');
        }
        final response = _map(
          jsonDecode(await utf8.decoder.bind(incoming).join()),
        );
        final messages = response['object'] == 'response.compaction'
            ? decodeResponsesCompactionOutput(response['output'], model)
            : null;
        if (messages == null) {
          throw _malformed('Invalid native compaction replacement');
        }
        result = _nativeCompactionResult(messages, response, model);
      }
      cancellation.check();
      if (timedOut) throw OpenCodeModelTransport._timedOut();
      return result;
    } on SessionModelStreamException {
      cancellation.check();
      if (timedOut) throw OpenCodeModelTransport._timedOut();
      rethrow;
    } on FormatException {
      cancellation.check();
      if (timedOut) throw OpenCodeModelTransport._timedOut();
      throw _malformed('Invalid native compaction response encoding');
    } on TimeoutException {
      cancellation.check();
      throw OpenCodeModelTransport._timedOut();
    } on HandshakeException {
      cancellation.check();
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.transport,
        code: 'tls',
        message: 'The model server could not be verified',
      );
    } on SocketException catch (error) {
      cancellation.check();
      if (timedOut) throw OpenCodeModelTransport._timedOut();
      throw OpenCodeModelTransport._brokenConnection(
        reading,
        OpenCodeModelTransport._socketCode(error),
      );
    } on HttpException {
      cancellation.check();
      if (timedOut) throw OpenCodeModelTransport._timedOut();
      throw OpenCodeModelTransport._brokenConnection(reading);
    } finally {
      done = true;
      timer?.cancel();
      client.close(force: true);
    }
  }
}

SessionNativeCompactionResult _nativeCompactionResult(
  List<SessionModelMessage> messages,
  Map<String, Object?> response,
  SessionModelRef model,
) {
  final finish = _ResponsesParser(model.metadataKey)
      .finish('stop', null, _map(response['usage']), responses: true);
  return (messages: messages, usage: finish.usage, cost: finish.cost);
}

Future<SessionNativeCompactionResult> _readCompactionTrigger(
  Stream<String> frames,
  SessionModelRef model,
  void Function() check,
) async {
  final slots = <int, String>{};
  final checkpoints = <String, Map<String, Object?>>{};
  String? responseId;

  void record(Map<String, Object?> item, int? slot, {required bool done}) {
    final wireId = item['id'];
    final type = item['type'];
    if (wireId != null && wireId is! String || type is! String) {
      throw _malformed('Invalid compaction output item');
    }
    final id =
        (slot == null ? null : slots[slot]) ??
        wireId as String? ??
        _newCompactionItemId();
    if (slot != null) {
      if (type == 'compaction' &&
          slots.entries.any(
            (entry) => entry.key != slot && entry.value == id,
          )) {
        throw _malformed(
          'Compaction checkpoint appeared in multiple output slots',
        );
      }
      slots[slot] = id;
    }
    if (type != 'compaction' || !done) return;
    final encrypted = item['encrypted_content'];
    if (encrypted is! String || encrypted.trim().isEmpty) {
      throw _malformed('Compaction output is missing its encrypted content');
    }
    final previous = checkpoints[id];
    if (previous != null && previous['encrypted_content'] != encrypted) {
      throw _malformed('Compaction output changed after completion');
    }
    checkpoints[id] = {
      'type': 'compaction',
      'id': id,
      'encrypted_content': encrypted,
    };
  }

  await for (final frame in frames) {
    check();
    if (frame.trim().isEmpty || frame == 'null' || frame == ': keepalive') {
      continue;
    }
    if (frame == '[DONE]') break;
    final event = _map(jsonDecode(frame));
    final response = _map(event['response']);
    final id = response['id'];
    if (id != null && id is! String ||
        id is String && responseId != null && id != responseId) {
      throw _malformed('Compaction response ID changed during execution');
    }
    switch (event['type']) {
      case 'response.created':
        responseId = id as String?;
      case 'error':
      case 'response.failed':
        final raw = event['error'] ?? response['error'];
        final error = _map(raw);
        final message =
            _string(event['message']) ??
            _string(raw) ??
            _string(error['message']);
        final code = _string(event['code']) ?? _string(error['code']);
        final status =
            _tokens(event['status']) ?? _tokens(event['status_code']);
        if (event['type'] == 'error' &&
            event['error'] == null &&
            event['response'] == null &&
            message == null &&
            code == null &&
            status == null) {
          throw _providerFailure('server_error');
        }
        throw _providerFailure(
          code ?? _string(error['type']),
          category: _string(error['type']),
          evidence: message == null ? frame : '$message\n$frame',
          status: status,
        );
      case 'response.incomplete':
        throw _malformed('Compaction response was incomplete');
      case 'response.output_item.added':
      case 'response.output_item.done':
        final slot = event['output_index'];
        if (slot != null && slot is! int) {
          throw _malformed('Invalid compaction output index');
        }
        if (event['item'] == null) continue;
        record(
          _map(event['item']),
          slot as int?,
          done: event['type'] == 'response.output_item.done',
        );
      case 'response.completed':
        if (id is! String ||
            id.trim().isEmpty ||
            response['status'] != null && response['status'] != 'completed') {
          throw _malformed('Compaction response did not complete successfully');
        }
        final output = response['output'];
        if (output != null && output is! List) {
          throw _malformed('Invalid native compaction output');
        }
        for (final (index, item) in ((output as List?) ?? []).indexed) {
          record(_map(item), index, done: true);
        }
        if (checkpoints.length != 1) {
          throw _malformed(
            'Compaction response must contain exactly one checkpoint',
          );
        }
        final replacement = decodeResponsesCompactionOutput(
          checkpoints.values.toList(),
          model,
        );
        if (replacement == null) throw _malformed('Invalid native checkpoint');
        return _nativeCompactionResult(replacement, response, model);
    }
  }
  throw const SessionModelStreamException(
    kind: SessionModelErrorKind.interrupted,
    code: 'missing_terminal',
    message: 'Compaction response ended before its checkpoint was complete',
  );
}

String _newCompactionItemId() {
  final random = Random.secure();
  return 'cmp_${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
}
