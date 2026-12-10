import '../core/errors/app_error.dart';
import '../models/model_config.dart';

class ModelTool {
  static const subscriptionNamespace = 'starmd';
  const ModelTool(
    this.name,
    this.description,
    this.properties, {
    this.optional = const {},
  });
  final Set<String> optional;
  final String name, description;
  final Map<String, Object> properties;

  Map<String, Object> definition(ModelProtocol protocol) {
    final function = {
      'name': name,
      'description': description,
      'parameters': {
        'type': 'object',
        'properties': properties,
        'required': properties.keys
            .where((key) => !optional.contains(key))
            .toList(),
        'additionalProperties': false,
      },
    };
    return switch (protocol) {
      ModelProtocol.responses => {
        'type': 'function',
        ...function,
        'strict': false,
      },
      ModelProtocol.chatCompletions => {
        'type': 'function',
        'function': function,
      },
    };
  }
}

class ModelToolCall {
  const ModelToolCall(
    this.id,
    this.name,
    this.arguments, {
    this.extraContent,
    this.namespace,
  });
  final String id, name, arguments;
  final String? namespace;
  final Map<String, dynamic>? extraContent;

  Map<String, Object> get chatItem => {
    'id': id,
    'type': 'function',
    'function': {'name': name, 'arguments': arguments},
    'extra_content': ?extraContent,
  };

  Map<String, Object> result(
    ModelProtocol protocol,
    String output,
  ) => switch (protocol) {
    ModelProtocol.responses => {
      'type': 'function_call_output',
      'call_id': id,
      if (namespace case final owner?) ...{'namespace': owner, 'name': name},
      'output': output,
    },
    ModelProtocol.chatCompletions => {
      'role': 'tool',
      'tool_call_id': id,
      'content': output,
    },
  };
}

/// A terminal SSE round. Continuation items live only within the active request.
class ModelTurn {
  const ModelTurn(
    this.text, {
    this.calls = const [],
    this.continuation = const [],
    this.inputTokens,
    this.totalTokens,
  });
  final int? inputTokens;

  /// Provider-reported input and output combined, when usage is available.
  final int? totalTokens;
  final String text;
  final List<ModelToolCall> calls;
  final List<Map<String, Object?>> continuation;
}

class ChatToolFragments {
  static const maxCalls = 8;
  final _pending = <int, _ToolFragment>{};

  void add(List<dynamic> fragments) {
    for (final raw in fragments) {
      final item = raw as Map<String, dynamic>;
      final index = item['index'] as int;
      if (index < 0 ||
          index >= maxCalls ||
          (item['type'] != null && item['type'] != 'function')) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      final fragment = _pending.putIfAbsent(index, _ToolFragment.new);
      final id = item['id'] as String?;
      if (id != null) {
        if (fragment.id != null && fragment.id != id) {
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        fragment.id = id;
      }
      final fn = item['function'] as Map<String, dynamic>?;
      fragment.name.write(fn?['name'] as String? ?? '');
      fragment.arguments.write(fn?['arguments'] as String? ?? '');
      fragment.extraContent ??= item['extra_content'] as Map<String, dynamic>?;
    }
  }

  List<ModelToolCall> finish() => [
    for (final index in _pending.keys.toList()..sort())
      ModelToolCall(
        _pending[index]?.id ?? '',
        _pending[index]!.name.toString(),
        _pending[index]!.arguments.toString(),
        extraContent: _pending[index]!.extraContent,
      ),
  ];
}

class _ToolFragment {
  String? id;
  final name = StringBuffer(), arguments = StringBuffer();
  Map<String, dynamic>? extraContent;
}
