import 'dart:math';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../oauth/chatgpt_types.dart';

enum ModelProvider {
  openai('openai', 'ChatGPT'),
  gemini('gemini', 'Gemini'),
  deepseek('deepseek', 'DeepSeek'),
  grok('grok', 'Grok'),
  qwen('qwen', 'Qwen'),
  glm('glm', 'GLM'),
  kimi('kimi', 'Kimi'),
  hunyuan('hunyuan', 'Hunyuan'),
  custom('custom', '');

  const ModelProvider(this.wire, this.label);
  final String wire, label;
}

enum ModelProtocol {
  responses('responses', 'Responses'),
  chatCompletions('chat_completions', 'Chat Completions');

  const ModelProtocol(this.wire, this.label);
  final String wire, label;
}

/// In-memory verification applies only to this configuration and authorization.
enum ModelConnection { needsAuthorization, needsVerification, ready, failed }

/// Identity fields reported by the inference endpoint, scoped to one response.
typedef ModelIdentity = ({String? model, String? fingerprint});

/// Public configuration only. A credential reference never contains the key.
class ModelConfig {
  ModelConfig({
    required this.id,
    required this.provider,
    required String name,
    required String model,
    required String endpoint,
    required this.protocol,
    this.credentialReference,
    this.chatGptSubscription = false,
    bool chatGptRemembered = false,
    this.registration,
    this.contextTokens,
  }) : name = name.trim(),
       model = model.trim(),
       endpoint = normalizeEndpoint(endpoint),
       _chatGptRemembered = chatGptRemembered {
    if (chatGptSubscription != (registration != null) ||
        (chatGptRemembered && !chatGptSubscription) ||
        (chatGptSubscription &&
            (provider != ModelProvider.openai ||
                this.endpoint != 'https://api.openai.com/v1' ||
                protocol != ModelProtocol.responses ||
                credentialReference != null)) ||
        !RegExp(r'^model-[a-f0-9]{32}$').hasMatch(id) ||
        this.name.isEmpty ||
        this.name.length > 120 ||
        this.model.isEmpty ||
        this.model.length > 256 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(this.name + this.model) ||
        (credentialReference != null &&
            credentialReference != scope.reference) ||
        (contextTokens != null &&
            (contextTokens! < minContextTokens ||
                contextTokens! > maxContextTokens))) {
      throw const AppError(AppErrorCode.invalidInput);
    }
  }
  final String id, name, model, endpoint;
  final bool chatGptSubscription;
  // Hot reload retains model configs constructed before this field existed.
  final bool? _chatGptRemembered;
  bool get chatGptRemembered => _chatGptRemembered ?? false;
  final ChatGptRegistration? registration;
  final ModelProvider provider;
  final ModelProtocol protocol;

  /// Context window the owner declared for this model, overriding the
  /// catalog and the fallback. Null defers to those sources.
  static const minContextTokens = 4096, maxContextTokens = 10000000;
  final int? contextTokens;
  bool get officialDeepSeekChat =>
      provider == ModelProvider.deepseek &&
      protocol == ModelProtocol.chatCompletions &&
      Uri.parse(endpoint).host == 'api.deepseek.com';
  final String? credentialReference;
  CredentialScope get scope =>
      CredentialScope(CredentialPurpose.model, endpoint, id);
  String get fingerprint => '$id|$endpoint|${protocol.wire}|$model';
  static bool validEffort(String value) =>
      value.isNotEmpty &&
      value.length <= 64 &&
      !RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(value);
  static String newId() {
    final random = Random.secure();
    return 'model-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  }

  static String normalizeEndpoint(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        input.length > 1024 ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(input.trim())) {
      throw const AppError(AppErrorCode.invalidModelEndpoint);
    }
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return uri
        .replace(host: uri.host.toLowerCase(), path: path.isEmpty ? '/' : path)
        .toString();
  }

  ModelConfig withCredential(bool remembered) => ModelConfig(
    id: id,
    provider: provider,
    name: name,
    model: model,
    endpoint: endpoint,
    protocol: protocol,
    credentialReference: !chatGptSubscription && remembered
        ? scope.reference
        : null,
    chatGptSubscription: chatGptSubscription,
    chatGptRemembered: chatGptSubscription && remembered,
    registration: registration,
    contextTokens: contextTokens,
  );
  ModelConfig withModel(String apiId, String label) => ModelConfig(
    id: id,
    provider: provider,
    name: label.length <= 120 ? label : name,
    model: apiId,
    endpoint: endpoint,
    protocol: protocol,
    credentialReference: credentialReference,
    chatGptSubscription: chatGptSubscription,
    chatGptRemembered: chatGptRemembered,
    registration: registration,
    contextTokens: contextTokens,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'provider': provider.wire,
    'name': name,
    'model': model,
    'endpoint': endpoint,
    'protocol': protocol.wire,
    'credential': credentialReference,
    'contextTokens': ?contextTokens,
    if (chatGptSubscription) 'chatGptRegistration': registration!.toJson(),
    if (chatGptSubscription && chatGptRemembered) 'chatGptRemembered': true,
  };
  factory ModelConfig.fromJson(Map<String, dynamic> data) => ModelConfig(
    id: data['id'] as String,
    provider: ModelProvider.values.singleWhere(
      (p) => p.wire == data['provider'],
    ),
    name: data['name'] as String,
    model: data['model'] as String,
    endpoint: data['endpoint'] as String,
    protocol: ModelProtocol.values.singleWhere(
      (p) => p.wire == data['protocol'],
    ),
    credentialReference: data['credential'] as String?,
    chatGptSubscription: data['chatGptRegistration'] != null,
    chatGptRemembered: data['chatGptRemembered'] as bool? ?? false,
    registration: data['chatGptRegistration'] == null
        ? null
        : ChatGptRegistration.fromJson(
            data['chatGptRegistration'] as Map<String, dynamic>,
          ),
    // Records saved before this field existed leave it absent.
    contextTokens: data['contextTokens'] as int?,
  );
}

/// Reviewed against official documentation on 2026-12-02; not a network test.
ModelConfig modelPreset(ModelProvider provider) {
  final (model, endpoint) = switch (provider) {
    ModelProvider.openai => ('gpt-6-luna', 'https://api.openai.com/v1'),
    ModelProvider.gemini => (
      'gemini-4-hydrogen',
      'https://generativelanguage.googleapis.com/v1beta/openai',
    ),
    ModelProvider.deepseek => ('deepseek-flash', 'https://api.deepseek.com/'),
    ModelProvider.grok => ('grok-4.7', 'https://api.x.ai/v1'),
    ModelProvider.qwen => (
      'qwen4-max',
      'https://dashscope.aliyuncs.com/compatible-mode/v1',
    ),
    ModelProvider.glm => ('glm-5.3', 'https://open.bigmodel.cn/api/paas/v4'),
    ModelProvider.kimi => ('kimi-k3.1-pro', 'https://api.moonshot.cn/v1'),
    ModelProvider.hunyuan => (
      'hy4-flash',
      'https://tokenhub.tencentmaas.com/v1',
    ),
    ModelProvider.custom => throw const AppError(AppErrorCode.invalidInput),
  };
  return ModelConfig(
    id: ModelConfig.newId(),
    provider: provider,
    name: provider.label,
    model: model,
    endpoint: endpoint,
    protocol: provider == ModelProvider.openai || provider == ModelProvider.grok
        ? ModelProtocol.responses
        : ModelProtocol.chatCompletions,
  );
}
