// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/ai/src/protocols/{openai-chat,open-responses}.ts and SSE framing.
// StarMD's existing HTTPS credential scope, cancellation and TLS apply.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import '../../credentials/credential_vault.dart';
import '../../models/model_config.dart';
import '../../oauth/chatgpt_http_client.dart';
import 'session_model_protocol.dart';
import 'session_model_request.dart';
import 'session_native_compaction_codec.dart';
import 'session_store.dart' show SessionRunInterrupted;

part 'session_model_stream.dart';
part 'session_native_compaction_transport.dart';

typedef SessionAuthorizeModel =
    FutureOr<({ModelConfig config, String key})> Function(
      SessionModelRef model,
    );

/// A new HTTP request per step. The caller supplies the active StarMD account
/// (e.g. ModelRegistry.requestKey) rather than putting its key in the request
/// or the session log. Parsing never invokes tools or schedules retries.
final class OpenCodeModelTransport {
  OpenCodeModelTransport({
    required this.authorize,
    HttpClient Function()? clientFactory,
    this.deadline,
    // packages/ai/src/schema/options.ts:59–66.
    this.headersTimeout = const Duration(minutes: 5),
    this.idleTimeout = const Duration(minutes: 15),
  }) : _injectedClient = clientFactory,
       _clientFactory = clientFactory ?? HttpClient.new;

  final SessionAuthorizeModel authorize;
  final HttpClient Function()? _injectedClient;
  final HttpClient Function() _clientFactory;
  final Duration? deadline, headersTimeout, idleTimeout;

  Future<T> _wait<T>(Future<T> operation) =>
      headersTimeout == null ? operation : operation.timeout(headersTimeout!);

  Stream<SessionStreamEvent> stream(SessionRunnerRequest request) async* {
    final cancellation = request.cancellation;
    cancellation.check();
    final authorization = await authorize(request.model);
    cancellation.check();
    final config = authorization.config;
    final key = authorization.key;
    config.scope.authorize(CredentialPurpose.model, config.endpoint, config.id);
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.provider,
        code: 'credential_invalid',
        message: 'Invalid model authorization',
      );
    }
    final payload = utf8.encode(
      jsonEncode(sessionModelPayload(config, request)),
    );
    final responses = config.protocol == ModelProtocol.responses;
    final base = Uri.parse(config.endpoint);
    final uri = config.chatGptSubscription
        ? Uri.https('api.openai.com', '/v1/responses')
        : base.replace(
            path:
                '${base.path.replaceFirst(RegExp(r'/+$'), '')}/${responses ? 'responses' : 'chat/completions'}',
          );
    final client = _clientFactory();
    final parser = responses
        ? _ResponsesParser(request.model.metadataKey)
        : _ChatParser(request.model.metadataKey);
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
      if (config.chatGptSubscription && _injectedClient == null) {
        await configureChatGptHttpClient(client, uri);
        cancellation.check();
      }
      final reply = await _wait(() async {
        final outbound = await client.postUrl(uri);
        cancellation.check();
        outbound
          ..followRedirects = false
          ..contentLength = payload.length;
        outbound.headers.contentType = ContentType.json;
        outbound.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
        outbound.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
        outbound.add(payload);
        return outbound.close();
      }());

      cancellation.check();
      final duration = idleTimeout;
      final incoming = duration == null ? reply : reply.timeout(duration);
      if (reply.statusCode < 200 || reply.statusCode >= 300) {
        final detail =
            reply.statusCode == 400 ||
                reply.statusCode == 408 ||
                reply.statusCode == 413 ||
                reply.statusCode == 422 ||
                config.chatGptSubscription && reply.statusCode >= 400
            ? await _errorDetail(incoming)
            : null;
        throw _httpFailure(reply, detail);
      }
      final mime = reply.headers.contentType?.mimeType;
      if (mime != 'text/event-stream' &&
          !(config.chatGptSubscription && mime == null)) {
        throw _malformed('The model response is not an event stream');
      }
      reading = true;
      await for (final frame in _frames(incoming)) {
        cancellation.check();
        if (frame.trim().isEmpty || frame == 'null' || frame == ': keepalive') {
          continue;
        }
        if (timedOut) throw TimeoutException('Model deadline reached');
        for (final event in parser.read(frame)) {
          cancellation.check();
          yield event;
        }
        if (parser.finished) return;
      }
      cancellation.check();
      if (timedOut) throw TimeoutException('Model deadline reached');
      for (final event in parser.onHalt()) {
        cancellation.check();
        yield event;
      }
      if (parser.finished) return;
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.interrupted,
        retryable: true,
        code: 'missing_terminal',
        message: 'The model stream ended before its terminal event',
      );
    } on SessionRunInterrupted {
      rethrow;
    } on SessionModelStreamException {
      cancellation.check();
      rethrow;
    } on FormatException {
      cancellation.check();
      throw _malformed('Invalid model stream encoding');
    } on TimeoutException {
      cancellation.check();
      throw _timedOut();
    } on SocketException catch (error) {
      cancellation.check();
      if (timedOut) throw _timedOut();
      throw _brokenConnection(reading, _socketCode(error));
    } on HandshakeException {
      cancellation.check();
      throw const SessionModelStreamException(
        kind: SessionModelErrorKind.transport,
        code: 'tls',
        message: 'The model server could not be verified',
      );
    } on HttpException {
      cancellation.check();
      if (timedOut) throw _timedOut();
      throw _brokenConnection(reading);
    } finally {
      done = true;
      timer?.cancel();
      client.close(force: true);
    }
  }

  static Future<({String? code, String? category, String evidence})?>
  _errorDetail(Stream<List<int>> reply) async {
    final body = <int>[];
    await for (final chunk in reply) {
      if (body.length + chunk.length > 16384) return null;
      body.addAll(chunk);
    }
    final evidence = utf8.decode(body, allowMalformed: true);
    Map<String, Object?> error = const {};
    try {
      final decoded = _map(jsonDecode(evidence));
      error = _map(decoded['error']);
      if (error.isEmpty) error = decoded;
    } on FormatException {
      // Gateways may send a plain-text error.
    }
    return (
      code: _string(error['code']),
      category: _string(error['type']),
      evidence: evidence,
    );
  }

  static SessionModelStreamException _httpFailure(
    HttpClientResponse reply,
    ({String? code, String? category, String evidence})? detail,
  ) {
    final status = reply.statusCode;
    final recognized = detail != null || status == 413
        ? _providerFailure(
            detail?.code ?? detail?.category,
            category: detail?.category,
            evidence: detail?.evidence,
            status: status,
          )
        : null;
    if (recognized != null &&
        recognized.code != 'provider_error' &&
        !recognized.retryable) {
      return recognized;
    }
    final retryable =
        recognized?.retryable == true ||
        status == 408 ||
        status == 409 ||
        status == 429 ||
        status >= 500;
    final code = recognized?.retryable == true
        ? recognized!.code
        : switch (status) {
            >= 300 && < 400 => 'redirect_rejected',
            401 || 403 => 'authentication_failed',
            408 || 504 => 'timeout',
            429 => 'rate_limit_exceeded',
            409 || >= 500 => 'server_error',
            _ => 'provider_error',
          };
    int? retryAfterMs;
    if (retryable &&
        (code == 'rate_limit_exceeded' ||
            code == 'server_error' ||
            code == 'timeout')) {
      final delay = reply.headers.value('retry-after');
      if (delay != null) {
        final seconds = int.tryParse(delay);
        if (seconds != null && seconds >= 0) {
          retryAfterMs = seconds * 1000;
        } else {
          try {
            final delta = HttpDate.parse(delay).difference(DateTime.now());
            if (!delta.isNegative) retryAfterMs = delta.inMilliseconds;
          } on HttpException {
            // Invalid Retry-After carries no scheduling information.
          } on FormatException {
            // Likewise for runtimes that use FormatException.
          }
        }
      }
    }
    return SessionModelStreamException(
      kind: SessionModelErrorKind.provider,
      code: code,
      message: 'Model endpoint returned HTTP $status',
      retryable: retryable,
      retryAfterMs: retryAfterMs,
    );
  }

  static SessionModelStreamException _timedOut() =>
      const SessionModelStreamException(
        kind: SessionModelErrorKind.transport,
        code: 'Timeout',
        message: 'The model request timed out',
        retryable: true,
      );

  // Dart exposes the platform numeric code, while ModelRetry uses stable
  // causes. Socket refusals and unknown failures stay in the ordinary budget.
  static String? _socketCode(SocketException error) {
    final code = error.osError?.errorCode;
    return switch (Platform.operatingSystem) {
      'windows' => switch (code) {
        11001 => 'ENOTFOUND',
        11002 => 'EAI_AGAIN',
        10050 => 'ENETDOWN',
        10051 => 'ENETUNREACH',
        10065 => 'EHOSTUNREACH',
        10061 => 'ECONNREFUSED',
        _ => null,
      },
      'macos' || 'ios' => switch (code) {
        8 when error.address == null => 'ENOTFOUND',
        2 when error.address == null => 'EAI_AGAIN',
        50 => 'ENETDOWN',
        51 => 'ENETUNREACH',
        65 => 'EHOSTUNREACH',
        61 => 'ECONNREFUSED',
        _ => null,
      },
      'linux' || 'android' => switch (code) {
        -2 when Platform.isLinux => 'ENOTFOUND',
        -3 when Platform.isLinux => 'EAI_AGAIN',
        8 when Platform.isAndroid && error.address == null => 'ENOTFOUND',
        2 when Platform.isAndroid && error.address == null => 'EAI_AGAIN',
        100 => 'ENETDOWN',
        101 => 'ENETUNREACH',
        113 => 'EHOSTUNREACH',
        111 => 'ECONNREFUSED',
        _ => null,
      },
      _ => null,
    };
  }

  static SessionModelStreamException _brokenConnection(
    bool reading, [
    String? socketCode,
  ]) => SessionModelStreamException(
    kind: reading && socketCode == null
        ? SessionModelErrorKind.interrupted
        : SessionModelErrorKind.transport,
    code: socketCode ?? (reading ? 'read_failed' : 'connection_failed'),
    message: 'The model connection closed unexpectedly',
    retryable: true,
  );

  /// SSE dispatches only blank-line-terminated events, including multi-line
  /// data. A partial terminal at physical EOF is not a completed response.
  static Stream<String> _frames(Stream<List<int>> input) async* {
    final data = <String>[];
    await for (final line
        in input.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (data.isNotEmpty) yield data.join('\n');
        data.clear();
        continue;
      }
      if (line == 'data') {
        data.add('');
      } else if (line.startsWith('data:')) {
        final value = line.substring(5);
        data.add(value.startsWith(' ') ? value.substring(1) : value);
      }
    }
  }
}
