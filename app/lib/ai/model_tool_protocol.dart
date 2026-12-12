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
  static const maxIdLength = 256;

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

  /// Replaces empty, oversized or already used call ids with deterministic
  /// local ids. Pairing keys of [continuation] follow, so each result still
  /// reaches its own call on both protocols. Every usable id enters [used].
  ModelTurn withUniqueCallIds(Set<String> used) {
    const prefix = 'starmd_call_';
    final reserved = {for (final call in calls) call.id};
    final positions = <String, List<int>>{};
    final ids = <String>[];
    var next = 1;
    for (final (index, call) in calls.indexed) {
      (positions[call.id] ??= []).add(index);
      var id = call.id;
      if (id.isEmpty ||
          id.length > ModelToolCall.maxIdLength ||
          !used.add(id)) {
        while (reserved.contains('$prefix$next') ||
            used.contains('$prefix$next')) {
          next++;
        }
        used.add(id = '$prefix$next');
      }
      ids.add(id);
    }
    if (ids.indexed.every((pair) => pair.$2 == calls[pair.$1].id)) {
      return this;
    }
    // The nth continuation item carrying an old id belongs to the nth call
    // that had it, whether or not that particular call was renamed.
    final seen = <String, int>{};
    String? keyed(Object? value) {
      if (value is! String) return null;
      final slots = positions[value];
      if (slots == null) return null;
      final ordinal = seen[value] = (seen[value] ?? 0) + 1;
      return ordinal <= slots.length ? ids[slots[ordinal - 1]] : null;
    }

    // Responses stores the pairing key in call_id, Chat Completions in the
    // id of each tool_calls entry.
    Map<String, Object?>? renamedEntry(Map<String, Object?> entry) {
      final id = keyed(entry['id']);
      return id == null ? null : <String, Object?>{...entry, 'id': id};
    }

    Map<String, Object?> paired(Map<String, Object?> item) {
      // A function_call item without call_id pairs as the empty id.
      if (item.containsKey('call_id') || item['type'] == 'function_call') {
        final id = keyed(item['call_id'] ?? '') ?? item['call_id'];
        return identical(id, item['call_id'])
            ? item
            : <String, Object?>{...item, 'call_id': id};
      }
      final entries = item['tool_calls'];
      if (entries is! List) return item;
      return <String, Object?>{
        ...item,
        'tool_calls': [
          for (final entry in entries)
            if (entry is Map<String, Object?>)
              renamedEntry(entry) ?? entry
            else
              entry,
        ],
      };
    }

    return ModelTurn(
      text,
      inputTokens: inputTokens,
      totalTokens: totalTokens,
      calls: List.unmodifiable([
        for (final (index, call) in calls.indexed)
          if (ids[index] == call.id)
            call
          else
            ModelToolCall(
              ids[index],
              call.name,
              call.arguments,
              extraContent: call.extraContent,
              namespace: call.namespace,
            ),
      ]),
      continuation: List.unmodifiable([
        for (final item in continuation) paired(item),
      ]),
    );
  }
}

class ChatToolFragments {
  /// Parsing ceiling against malformed streams, not an execution budget.
  /// [AgentRun] bounds each executed batch and answers surplus calls.
  static const maxCalls = 64;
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
