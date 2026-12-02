import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors/app_error.dart';
import '../oauth/chatgpt_http_client.dart';
import 'model_config.dart';

class CatalogModel {
  const CatalogModel(
    this.id,
    this.name, {
    this.levels = const [],
    this.defaultLevel,
    this.thinking,
  });
  final String id, name;
  final List<String> levels;
  final String? defaultLevel;
  final bool? thinking;
}

class ModelCatalogClient {
  const ModelCatalogClient({this.clientFactory = HttpClient.new});
  final HttpClient Function() clientFactory;

  static Uri endpoint(ModelConfig config) {
    if (config.chatGptSubscription) {
      return Uri.https('api.openai.com', '/v1/models');
    }
    if (_google(config)) {
      return Uri.https('generativelanguage.googleapis.com', '/v1beta/models');
    }
    final base = Uri.parse(config.endpoint);
    final route =
        config.provider == ModelProvider.grok && base.host == 'api.x.ai'
        ? 'language-models'
        : 'models';
    return base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$route',
    );
  }

  static bool _google(ModelConfig c) =>
      c.provider == ModelProvider.gemini &&
      c.endpoint == 'https://generativelanguage.googleapis.com/v1beta/openai';

  Future<List<CatalogModel>> fetch(ModelConfig config, String key) async {
    final client = clientFactory()
      ..connectionTimeout = const Duration(seconds: 10);
    if (config.chatGptSubscription && clientFactory == HttpClient.new) {
      configureChatGptHttpClient(client);
    }
    try {
      return await _pages(
        client,
        config,
        key,
      ).timeout(const Duration(seconds: 25));
    } on AppError {
      rethrow;
    } on TimeoutException {
      throw const AppError(AppErrorCode.modelTimeout);
    } on HandshakeException {
      throw const AppError(AppErrorCode.serverVerificationFailed);
    } on IOException {
      throw const AppError(AppErrorCode.modelRequestFailed);
    } catch (_) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    } finally {
      client.close(force: true);
    }
  }

  Future<List<CatalogModel>> _pages(
    HttpClient client,
    ModelConfig config,
    String key,
  ) async {
    final google = _google(config);
    final base = endpoint(config);
    final models = <String, CatalogModel>{};
    final tokens = <String>{};
    var bytesRead = 0;
    String? token;
    do {
      final uri = google
          ? base.replace(
              queryParameters: {'pageSize': '100', 'pageToken': ?token},
            )
          : base;
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(
        google ? 'x-goog-api-key' : 'Authorization',
        google ? key : 'Bearer $key',
      );
      final response = await request.close();
      final status = response.statusCode;
      if (status >= 300 && status < 400) {
        throw const AppError(AppErrorCode.modelRedirectRejected);
      }
      if (status == 401 || status == 403) {
        if (config.chatGptSubscription) {
          throw const AppError(AppErrorCode.chatGptCatalogDenied);
        }
        throw const AppError(AppErrorCode.modelAuthenticationFailed);
      }
      if (status == 429) throw const AppError(AppErrorCode.modelRateLimited);
      if (status != 200) throw const AppError(AppErrorCode.modelRequestFailed);
      final bytes = <int>[];
      await for (final chunk in response) {
        bytesRead += chunk.length;
        if (bytesRead > 4 * 1024 * 1024) {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        bytes.addAll(chunk);
      }
      final page = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      for (final model in parse(config, page)) {
        models[model.id] = model;
      }
      token = google ? page['nextPageToken'] as String? : null;
      if (token != null && (!tokens.add(token) || tokens.length > 100)) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
    } while (token != null && token.isNotEmpty);
    return List.unmodifiable(models.values);
  }

  static Iterable<CatalogModel> parse(
    ModelConfig config,
    Map<String, dynamic> page,
  ) sync* {
    final google = _google(config);
    final subscription = config.chatGptSubscription;
    final items = subscription
        ? page['models']
        : page['data'] ?? page['models'];
    if (items is! List) throw const AppError(AppErrorCode.modelResponseInvalid);
    for (final item in items.whereType<Map>()) {
      if (subscription && item['visibility'] != 'list') continue;
      if (google &&
          !(item['supportedGenerationMethods'] as List? ?? []).contains(
            'generateContent',
          )) {
        continue;
      }
      final raw = subscription
          ? item['slug']
          : google
          ? item['name']
          : item['id'];
      if (raw is! String) continue;
      final id = google ? raw.replaceFirst(RegExp(r'^models/'), '') : raw;
      if (id.isEmpty ||
          id.length > 256 ||
          RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(id)) {
        continue;
      }
      final label = subscription
          ? item['display_name']
          : google
          ? item['displayName']
          : item['name'];
      final effort = item['effort'];
      final caps = item['capabilities'];
      final levels = effort is Map
          ? effort['supported_levels']
          : caps is Map
          ? caps['reasoning_effort']
          : null;
      final defaultLevel = effort is Map
          ? effort['default_level']
          : caps is Map
          ? caps['default_reasoning_effort']
          : null;
      yield CatalogModel(
        id,
        label is String &&
                label.trim().isNotEmpty &&
                label.length <= 120 &&
                !RegExp(r'[\x00-\x1f\x7f]').hasMatch(label)
            ? label
            : id,
        levels: List.unmodifiable(
          levels is List
              ? levels
                    .whereType<String>()
                    .where((s) => s.isNotEmpty && s.length <= 64)
                    .toSet()
              : <String>[],
        ),
        defaultLevel: defaultLevel is String ? defaultLevel : null,
        thinking: item['thinking'] is bool ? item['thinking'] as bool : null,
      );
    }
  }
}
