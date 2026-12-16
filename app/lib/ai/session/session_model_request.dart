// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/ai/src/protocols/{openai-chat,open-responses}.ts (request lowering)
// and core/src/session/model-request.ts (prepared request boundary).
import 'dart:convert';

import '../model_tool_protocol.dart' show ModelTool;
import '../../models/model_config.dart';
import 'session_model_protocol.dart';
import 'session_native_compaction_codec.dart';
import 'session_prompt_defaults.dart';

/// Encode an already prepared request; no content discovery or tool policy
/// belongs in this transport. Only the two StarMD HTTP protocols are supported.
Map<String, Object?> sessionModelPayload(
  ModelConfig config,
  SessionRunnerRequest request,
) {
  final responses = config.protocol == ModelProtocol.responses;
  final subscription = config.chatGptSubscription;
  final contextWindow = config.contextTokens ?? 0;
  final output =
      request.outputTokens ??
      openCodePrimaryOutputLimit(
        catalogOutput: 0,
        contextWindow: contextWindow,
        inputTokens: contextWindow > 0
            ? estimateOpenCodeTextRequest(request.messages, request.tools)
            : null,
      );
  final key = request.model.metadataKey;
  final definitions = <Map<String, Object?>>[];
  final localDefinitions = <Map<String, Object?>>[];
  for (final tool in request.tools) {
    if (tool.providerExecuted) {
      if (!responses || !_hostedTypes.contains(tool.name)) {
        throw _cannotEncode('Hosted tool is unsupported by this protocol');
      }
      definitions.add({...tool.parameters, 'type': tool.name});
      continue;
    }
    final definition = {
      'name': tool.name,
      'description': tool.description,
      'parameters': tool.parameters,
    };
    final wire = responses
        ? {'type': 'function', ...definition, 'strict': false}
        : {'type': 'function', 'function': definition};
    (subscription ? localDefinitions : definitions).add(wire);
  }
  if (localDefinitions.isNotEmpty) {
    definitions.add({
      'type': 'namespace',
      'name': ModelTool.subscriptionNamespace,
      'description': 'StarMD local tools',
      'tools': localDefinitions,
    });
  }
  final effort = request.effort;
  if (effort != null && !ModelConfig.validEffort(effort)) {
    throw _cannotEncode('Invalid reasoning effort');
  }
  final body = <String, Object?>{
    'model': config.model,
    'stream': true,
    if (definitions.isNotEmpty) 'tools': definitions,
    if (definitions.isNotEmpty && request.toolsDisabled) 'tool_choice': 'none',
  };
  if (responses) {
    return {
      ...body,
      'store': false,
      'input': _responsesInput(
        request.messages,
        key,
        subscription: subscription,
        provider: request.model.providerId,
        nativeCompaction: supportsOpenCodeNativeCompaction(config),
      ),
      if (!subscription && output > 0) 'max_output_tokens': output,
      if (effort != null) 'reasoning': {'effort': effort},
      if (request.tools.isNotEmpty) 'include': ['reasoning.encrypted_content'],
    };
  }
  final thinking =
      config.officialDeepSeekChat && effort != null && effort != 'none';
  return {
    ...body,
    'messages': _chatMessages(
      request.messages,
      key,
      requireReasoning: thinking,
    ),
    if (config.provider == ModelProvider.openai &&
        Uri.parse(config.endpoint).host == 'api.openai.com')
      'stream_options': {'include_usage': true},
    if (effort != null && !(config.officialDeepSeekChat && effort == 'none'))
      'reasoning_effort': effort,
    if (output > 0) 'max_tokens': output,
    if (config.officialDeepSeekChat &&
        (request.tools.isNotEmpty ||
            effort != null ||
            request.messages.any((m) => m.role == 'tool')))
      'thinking': {'type': thinking ? 'enabled' : 'disabled'},
  };
}

const _hostedTypes = {'web_search', 'file_search', 'code_interpreter', 'mcp'};

SessionModelStreamException _cannotEncode(String message) =>
    SessionModelStreamException(
      kind: SessionModelErrorKind.provider,
      code: 'unsupported_input',
      message: message,
    );

Map<String, Object?> _native(Map<String, Object?> part, String key) {
  final metadata = part['native'];
  final provider = metadata is Map ? metadata[key] : null;
  return provider is Map<String, Object?> ? provider : const {};
}

String _field(Map part, String name) => switch (part[name]) {
  final String value when value.isNotEmpty => value,
  _ => throw _cannotEncode('Missing model content field: $name'),
};

String _text(Map part) => switch (part['text']) {
  final String text => text,
  _ => throw _cannotEncode('Model text is not a string'),
};

String _resultText(Map<String, Object?> part) {
  if (part['error'] case final Map error) {
    return jsonEncode(error);
  }
  if (part['content'] case final List content) {
    return content
        .map((item) {
          if (item is Map && item['type'] == 'text') return _text(item);
          throw _cannotEncode(
            'This model route does not support tool result media',
          );
        })
        .join('\n');
  }
  if (part['result'] case final Map result) {
    return switch (result['type']) {
      'text' => _field(result, 'value'),
      'json' || 'error' => jsonEncode(result['value']),
      'content' => _resultText({'content': result['value']}),
      _ => throw _cannotEncode('Unsupported model tool result'),
    };
  }
  throw _cannotEncode('Missing model tool result');
}

List<Map<String, Object?>> _chatMessages(
  List<SessionModelMessage> messages,
  String key, {
  required bool requireReasoning,
}) {
  final wire = <Map<String, Object?>>[];
  for (final message in messages) {
    final role = message.role;
    if (role == 'tool') {
      for (final part in message.content) {
        if (part['type'] != 'tool-result' || part['providerExecuted'] == true) {
          throw _cannotEncode(
            'Chat Completions cannot replay this tool result',
          );
        }
        wire.add({
          'role': 'tool',
          'tool_call_id': _field(part, 'id'),
          'content': _resultText(part),
        });
      }
      continue;
    }
    if (role == 'assistant') {
      final text = StringBuffer(), reasoning = StringBuffer();
      final calls = <Map<String, Object?>>[], details = <Object?>[];
      String? reasoningField, opaque;
      for (final part in message.content) {
        final native = _native(part, key);
        switch (part['type']) {
          case 'text':
            text.write(_text(part));
          case 'reasoning':
            reasoning.write(_text(part));
            if (native['reasoningField'] case final String field) {
              if (field == 'reasoning_content' || field == 'reasoning') {
                reasoningField ??= field;
              }
            }
            if (native['reasoningDetails'] case final List values) {
              details.addAll(values);
            }
            if (native['reasoningOpaque'] case final String value) {
              opaque = value;
            }
          case 'tool-call' when part['providerExecuted'] != true:
            calls.add({
              'id': _field(part, 'id'),
              'type': 'function',
              'function': {
                'name': _field(part, 'name'),
                'arguments': jsonEncode(part['input'] ?? const {}),
              },
              'extra_content': ?native['extraContent'],
            });
          default:
            throw _cannotEncode(
              'Chat Completions cannot replay this assistant part',
            );
        }
      }
      wire.add({
        'role': role,
        'content': text.isEmpty && calls.isNotEmpty ? null : text.toString(),
        if (calls.isNotEmpty) 'tool_calls': calls,
        if (reasoning.isNotEmpty || requireReasoning)
          (reasoningField ?? 'reasoning_content'): reasoning.toString(),
        if (details.isNotEmpty) 'reasoning_details': details,
        'reasoning_opaque': ?opaque,
      });
      continue;
    }
    if (!_instructionRoles.contains(role)) {
      throw _cannotEncode('Unsupported request role');
    }
    wire.add({'role': role, 'content': message.content.map(_inputText).join()});
  }
  return wire;
}

const _instructionRoles = {'user', 'system', 'developer'};

String _inputText(Map<String, Object?> part) {
  if (part['type'] != 'text') {
    throw _cannotEncode('This route accepts text inputs only');
  }
  return _text(part);
}

/// Only the identified, API-key OpenAI Responses route supports this wire.
bool supportsOpenCodeNativeCompaction(ModelConfig config) =>
    config.provider == ModelProvider.openai &&
    config.protocol == ModelProtocol.responses &&
    !config.chatGptSubscription &&
    config.endpoint == 'https://api.openai.com/v1';

Map<String, Object?> _nativeMedia(Object? value) =>
    checkedCompactionMedia(value) ??
    (throw _cannotEncode('Invalid native compaction media'));

List<Map<String, Object?>> _responsesInput(
  List<SessionModelMessage> messages,
  String key, {
  required bool subscription,
  required String provider,
  required bool nativeCompaction,
}) {
  final items = <Map<String, Object?>>[];
  final restoredHosted = <String>{};
  final local = <String, Map<String, Object?>>{};
  for (final message in messages) {
    final role = message.role;
    if (_instructionRoles.contains(role)) {
      items.add({
        'type': 'message',
        'role': subscription && role == 'system' ? 'developer' : role,
        'content': [
          for (final part in message.content)
            if (part['type'] == 'media' && role == 'user' && nativeCompaction)
              _nativeMedia(part['wire'])
            else
              {'type': 'input_text', 'text': _inputText(part)},
        ],
      });
      continue;
    }
    if (role != 'assistant' && role != 'tool') {
      throw _cannotEncode('Unsupported request role');
    }
    final text = <Map<String, String>>[];
    final reasoningItems = <String, Map<String, Object?>>{};
    String? itemId, phase;
    void flushText() {
      if (text.isEmpty) return;
      items.add({
        'type': 'message',
        'id': ?itemId,
        'role': 'assistant',
        'status': 'completed',
        'phase': ?phase,
        'content': List.of(text),
      });
      text.clear();
      itemId = null;
      phase = null;
    }

    for (final part in message.content) {
      final native = _native(part, key);
      final id = native['itemId'] as String?;
      if (role == 'assistant' && part['type'] == 'text') {
        if (text.isNotEmpty && (id != itemId || native['phase'] != phase)) {
          flushText();
        }
        itemId = id;
        phase = native['phase'] as String?;
        text.add({'type': 'output_text', 'text': _text(part)});
        continue;
      }
      flushText();
      switch (part['type']) {
        case 'compaction' when role == 'assistant':
          final encrypted = part['encrypted'];
          if (!nativeCompaction ||
              part['provider'] != provider ||
              encrypted is! String ||
              encrypted.trim().isEmpty ||
              (part['id'] != null && part['id'] is! String)) {
            throw _cannotEncode(
              'Compaction state requires its originating provider and API',
            );
          }
          items.add({
            'type': 'compaction',
            if (part['id'] case final String checkpointId) 'id': checkpointId,
            'encrypted_content': encrypted,
          });
        case 'reasoning' when role == 'assistant':
          if (native.isEmpty) continue;
          final encrypted = native['reasoningEncryptedContent'];
          final reasoning = _text(part);
          if (reasoning.isNotEmpty ||
              encrypted is String && encrypted.isNotEmpty) {
            final summary = <Map<String, String>>[
              if (reasoning.isNotEmpty)
                {'type': 'summary_text', 'text': reasoning},
            ];
            final existing = reasoningItems[id];
            if (existing != null) {
              (existing['summary'] as List<Map<String, String>>).addAll(
                summary,
              );
              if (encrypted is String) {
                existing['encrypted_content'] = encrypted;
              }
              continue;
            }
            final item = <String, Object?>{
              'type': 'reasoning',
              'id': ?id,
              'summary': summary,
              'encrypted_content': ?encrypted,
            };
            if (id != null) reasoningItems[id] = item;
            items.add(item);
          }
        case 'tool-call' when role == 'assistant':
          if (part['providerExecuted'] == true) continue;
          final callId = _field(part, 'id');
          final name = _field(part, 'name');
          final namespace =
              part['namespace'] ??
              native['namespace'] ??
              (subscription ? ModelTool.subscriptionNamespace : null);
          local[callId] = {'name': name, 'namespace': ?namespace};
          items.add({
            'type': 'function_call',
            'id': ?id,
            'call_id': callId,
            'name': name,
            'namespace': ?namespace,
            'arguments': jsonEncode(part['input'] ?? const {}),
            'status': 'completed',
          });
        case 'tool-result' when part['providerExecuted'] == true:
          if (native['hostedItem'] case final Map<String, Object?> hosted
              when id != null &&
                  hosted['id'] == id &&
                  _hostedTypes.any(
                    (type) => hosted['type'] == '${type}_call',
                  )) {
            if (restoredHosted.add(id)) items.add(hosted);
          } else {
            items.add({
              'type': 'message',
              'role': 'user',
              'content': [
                {'type': 'input_text', 'text': _resultText(part)},
              ],
            });
          }
        case 'tool-result' when role == 'tool':
          final callId = _field(part, 'id');
          final owner = local[callId];
          final namespace =
              part['namespace'] ?? native['namespace'] ?? owner?['namespace'];
          items.add({
            'type': 'function_call_output',
            'call_id': callId,
            if (namespace != null) ...{
              'name': part['name'] ?? owner?['name'],
              'namespace': namespace,
            },
            'output': _resultText(part),
          });
        default:
          throw _cannotEncode('Responses cannot replay this model part');
      }
    }
    flushText();
  }
  return items;
}
