import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../models/model_config.dart';
import 'chat_session.dart';

/// One short-lived client per request, exact HTTPS endpoint, no redirects.
/// Injecting a client permits isolated TLS fixtures without changing OS trust.
class ModelHttpTransport {
  ModelHttpTransport({
    HttpClient Function()? clientFactory,
    this.deadline = const Duration(minutes: 2),
    this.idleTimeout = const Duration(seconds: 30),
  }) : _clientFactory = clientFactory ?? HttpClient.new;
  final HttpClient Function() _clientFactory;
  final Duration deadline, idleTimeout;
  static const maxRequestBytes = 2 * 1024 * 1024;
  static const maxResponseBytes = 4 * 1024 * 1024;

  Future<String> send({
    required ModelConfig model,
    required String key,
    required List<Map<String, String>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
  }) async {
    cancellation.check();
    model.scope.authorize(CredentialPurpose.model, model.endpoint, model.id);
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
    final base = Uri.parse(model.endpoint);
    final uri = base.replace(
      path:
          '${base.path.replaceFirst(RegExp(r'/+$'), '')}/${model.protocol == ModelProtocol.responses ? 'responses' : 'chat/completions'}',
    );
    final payload = utf8.encode(
      jsonEncode({
        'model': model.model,
        'stream': true,
        if (model.protocol == ModelProtocol.responses) ...{
          'input': messages,
          'store': false,
          'max_output_tokens': 4096,
        } else ...{
          'messages': messages,
          'max_tokens': 4096,
        },
      }),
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
      final request = await client.postUrl(uri).timeout(idleTimeout);
      cancellation.check();
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      request.headers.set(
        HttpHeaders.acceptHeader,
        'text/event-stream, application/json',
      );
      request.add(payload);
      final response = await request.close().timeout(idleTimeout);
      cancellation.check();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw const AppError(AppErrorCode.modelRedirectRejected);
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
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw const AppError(AppErrorCode.modelRequestFailed);
      }
      var bytes = 0;
      final body = response.timeout(idleTimeout).map((chunk) {
        cancellation.check();
        bytes += chunk.length;
        if (bytes > maxResponseBytes) {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        return chunk;
      });
      final streaming =
          response.headers.contentType?.mimeType == 'text/event-stream';
      String output;
      if (streaming) {
        output = await _events(
          body.transform(utf8.decoder).transform(const LineSplitter()),
          model.protocol,
          onDelta,
        );
      } else {
        final text = await body.transform(utf8.decoder).join();
        final value = jsonDecode(text) as Map<String, dynamic>;
        output = _complete(value, model.protocol);
      }
      cancellation.check();
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      if (output.trim().isEmpty) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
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
    } catch (_) {
      if (cancellation.cancelled) {
        throw const AppError(AppErrorCode.operationCancelled);
      }
      if (timedOut) throw const AppError(AppErrorCode.modelTimeout);
      throw const AppError(AppErrorCode.modelResponseInvalid);
    } finally {
      finished = true;
      timer.cancel();
      client.close(force: true);
    }
  }

  static String _complete(Map<String, dynamic> value, ModelProtocol protocol) {
    if (value['error'] != null) {
      throw const AppError(AppErrorCode.modelRequestFailed);
    }
    if (protocol == ModelProtocol.responses) {
      if (value['status'] != 'completed') {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      final text = StringBuffer();
      for (final item in value['output'] as List) {
        if (item['type'] != 'message') continue;
        for (final part in item['content'] as List) {
          if (part['type'] == 'output_text') text.write(part['text'] as String);
        }
      }
      return text.toString();
    }
    final choice = (value['choices'] as List).first as Map;
    if (choice['finish_reason'] != 'stop') {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return (choice['message'] as Map)['content'] as String;
  }

  static Future<String> _events(
    Stream<String> lines,
    ModelProtocol protocol,
    void Function(String) onDelta,
  ) async {
    final output = StringBuffer();
    final data = <String>[];
    var stopped = false, done = false;
    String? complete;
    void event() {
      if (data.isEmpty) return;
      final raw = data.join('\n');
      data.clear();
      if (raw.trim() == '[DONE]') {
        done = true;
        return;
      }
      final value = jsonDecode(raw) as Map<String, dynamic>;
      if (value['error'] != null ||
          value['type'] == 'error' ||
          value['type'] == 'response.failed') {
        throw const AppError(AppErrorCode.modelRequestFailed);
      }
      String? delta;
      if (protocol == ModelProtocol.responses) {
        if (value['type'] == 'response.output_text.delta') {
          delta = value['delta'] as String;
        }
        if (value['type'] == 'response.completed') {
          complete = _complete(
            value['response'] as Map<String, dynamic>,
            protocol,
          );
        }
        if (value['type'] == 'response.incomplete') {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
      } else {
        final choices = value['choices'] as List;
        if (choices.isEmpty) {
          return; // Usage-only events are legal for compatible providers.
        }
        final choice = choices.first as Map;
        delta = (choice['delta'] as Map?)?['content'] as String?;
        final finish = choice['finish_reason'];
        if (finish != null) {
          if (finish != 'stop') {
            throw const AppError(AppErrorCode.modelResponseInvalid);
          }
          stopped = true;
        }
      }
      if (delta != null) {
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
    event();
    if (protocol == ModelProtocol.responses) {
      if (complete == null) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      return complete!;
    }
    if (!done || !stopped) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return output.toString();
  }
}
