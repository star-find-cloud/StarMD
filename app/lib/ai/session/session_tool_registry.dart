// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/tool.ts, tool/runtime.ts, tool/model-policy.ts, plugin/tool-input-repair.ts.
import 'dart:async';
import 'dart:convert';

import 'session_runner.dart';

typedef _Json = Map<String, Object?>;
typedef _Issue = ({String path, String message});

/// Async permission work may be followed by one synchronous confirmation at
/// dispatch. A rejection is an ordinary model-facing tool result.
typedef SessionToolAuthorization = ({
  SessionLocalToolResult? rejection,
  SessionLocalToolResult? Function()? beforeDispatch,
});

typedef SessionToolAuthorize = FutureOr<SessionToolAuthorization> Function(
  String permission,
  SessionToolInvocation invocation,
);

/// A direct tool registration. The model schema is also the input decoder's
/// source; execution receives repaired, validated input. The optional output
/// schema governs structured adapter results locally, before model content.
final class SessionToolDefinition {
  SessionToolDefinition({
    required String name,
    required String description,
    required Map<String, Object?> parameters,
    required SessionToolExecutor execute,
    Map<String, Object?>? outputSchema,
    this.permission,
    this.handlesPermission = false,
  }) : _registration = (
         model: SessionModelTool(
           name: name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_'),
           description: description,
           parameters: _freeze(parameters) as _Json,
         ),
         execute: execute,
         outputSchema: outputSchema == null
             ? null
             : _freeze(outputSchema) as _Json,
       );

  /// An explicit action understood by the application's permission service;
  /// null opts out of approval, not policy denial by the effective tool name.
  final String? permission;

  /// A file adapter may resolve a batch and authorize its actual paths before
  /// I/O. [permission] still controls model visibility for that action.
  final bool handlesPermission;
  String get _action => permission ?? _registration.model.name;
  final ({
    SessionModelTool model,
    SessionToolExecutor execute,
    _Json? outputSchema,
  })
  _registration;
}

/// Immutable direct registrations, with no Shell, Code Mode or plugin host.
final class SessionToolRegistry {
  SessionToolRegistry(Iterable<SessionToolDefinition> tools)
    : _tools = Map.unmodifiable({
        for (final tool in tools)
          if (tool._registration.model.name.isNotEmpty)
            tool._registration.model.name: tool,
      });

  final Map<String, SessionToolDefinition> _tools;

  /// Takes a consistent view for the model request and its later tool calls.
  SessionToolSnapshot snapshot({
    SessionModelRef? model,
    String? apiModelId,
    bool webSearch = false,
    bool Function(String permission)? isActionDenied,
    SessionToolAuthorize? authorize,
  }) {
    final ids = [
      if (model != null) model.id,
      ?apiModelId,
    ].map((id) => id.toLowerCase());
    final patch =
        ids.any((id) => id.contains('gpt-')) &&
        ids.every((id) => !id.contains('oss') && !id.contains('gpt-4'));
    final hidden = <String>{
      if (!webSearch) 'websearch',
      // The optional shell-based mode is not available. Its suppression of
      // glob, grep and webfetch is deliberately not applied to direct tools.
      if (ids.isNotEmpty)
        if (patch) ...['edit', 'write'] else 'patch',
    };
    final names = _tools.keys.toList()..sort();
    return SessionToolSnapshot._(
      {
        for (final name in names)
          if (!hidden.contains(name) &&
              !(isActionDenied?.call(_tools[name]!._action) ?? false))
            name: _tools[name]!,
      },
      authorize,
      isActionDenied,
    );
  }
}

final class SessionToolSnapshot {
  SessionToolSnapshot._(
    Map<String, SessionToolDefinition> tools,
    this._authorize,
    this._isActionDenied,
  ) : _tools = Map.unmodifiable(tools),
      definitions = List.unmodifiable(
        tools.values.map((tool) => tool._registration.model),
      );

  final Map<String, SessionToolDefinition> _tools;
  final SessionToolAuthorize? _authorize;
  final bool Function(String permission)? _isActionDenied;

  final List<SessionModelTool> definitions;

  Future<SessionLocalToolResult> execute(
    SessionToolInvocation invocation,
  ) async {
    final call = invocation.call;
    final name = call.name;
    final cancellation = invocation.cancellation;
    cancellation.check();
    final tool = _tools[name];
    if (tool == null) return _unavailable(name);

    final schema = tool._registration.model.parameters;
    final raw = call.input is Map ? call.recordInput : call.input;
    final repaired = schema['type'] == 'object'
        ? _repair(raw, schema, schema, 0)
        : raw;
    final issues = <_Issue>[];
    final input = _validate(
      repaired,
      schema,
      schema,
      '',
      issues,
      {},
      decodeIntegers: true,
    );

    if (input is! _Json && issues.isEmpty) {
      issues.add((path: '', message: 'Expected object'));
    }
    if (issues.isNotEmpty) return _failure(_inputError(name, repaired, issues));
    final permission = tool.permission;
    final checkedInput = permission == null ? input : _freeze(input);
    final decoded = (
      sessionId: invocation.sessionId,
      assistantMessageId: invocation.assistantMessageId,
      call: identical(checkedInput, call.input)
          ? call
          : SessionToolCall(
              id: call.id,
              name: name,
              input: checkedInput,
              providerExecuted: call.providerExecuted,
              namespace: call.namespace,
              native: call.native,
            ),
      cancellation: cancellation,
      progress: invocation.progress,
    );
    SessionLocalToolResult? Function()? beforeDispatch;
    if (permission != null && !tool.handlesPermission) {
      final authorize = _authorize;
      if (authorize == null) {
        return _failure(
          'Permission "$permission" is not configured for tool "$name".',
        );
      }
      final decision = await authorize(permission, decoded);
      cancellation.check();
      if (decision.rejection case final rejected?) return rejected;
      beforeDispatch = decision.beforeDispatch;
    }

    // The catalog is immutable, but permissions are live. Do not insert an
    // async boundary between these final checks and the handler's invocation.
    cancellation.check();
    if (beforeDispatch case final confirm?) {
      if (confirm() case final rejected?) return rejected;
    }
    if (_isActionDenied?.call(tool._action) ?? false) {
      return _unavailable(name);
    }
    return _settle(
      await tool._registration.execute(decoded),
      tool._registration.outputSchema,
    );
  }
}

// runtime.ts settle/encodeOutput/normalizeContent. A direct provider sees the
// presentation content, not a second schema/output field in the transcript.
SessionLocalToolResult _settle(SessionLocalToolResult result, _Json? schema) {
  if (result.error != null) return result;
  final declared = result.output;
  var text = 'undefined';
  if (schema == null) {
    if (declared != null) {
      throw const SessionToolAdapterDefect();
    }
  } else {
    if (declared == null) {
      return _failure('Tool did not return its declared output');
    }
    final output = declared.value;
    try {
      text = output is String
          ? output
          : jsonEncode(
              output,
              toEncodable: (object) => throw JsonUnsupportedObjectError(object),
            );
    } on JsonUnsupportedObjectError {
      return _failure('Tool returned a non-JSON value for its output schema');
    }
    final issues = <_Issue>[];
    _validate(output, schema, schema, '', issues, {});
    if (issues case [final first, ...]) {
      final at = first.path.isEmpty ? 'root' : first.path;
      return _failure(
        'Tool returned an invalid value for its output schema: $at: ${first.message}',
      );
    }
  }
  if (result.content.isNotEmpty) return result;
  return SessionLocalToolResult(
    content: [
      {'type': 'text', 'text': text},
    ],
    output: declared,
    metadata: result.metadata,
  );
}

SessionLocalToolResult _unavailable(String name) => _failure(
  'No tool named "$name" is currently available. '
  'Please use a tool from the available tool list.',
);

SessionLocalToolResult _failure(String message) => SessionLocalToolResult(
  error: {'type': 'tool.execution', 'message': message},
);

String _inputError(String name, Object? input, List<_Issue> issues) {
  final details = [
    for (final issue in issues.take(5))
      '- ${issue.path.isEmpty ? 'root' : issue.path}: ${issue.message}',
    if (issues.length > 5)
      '- ...and ${issues.length - 5} more ${issues.length == 6 ? 'issue' : 'issues'}',
  ].join('\n');
  return 'Invalid arguments for tool "$name":\n$details\n\n'
      'Arguments provided:\n${const JsonEncoder.withIndent('  ').convert(input)}\n\n'
      'Update the arguments and call the tool again.';
}

Object? _freeze(Object? value) => switch (value) {
  final Map<String, Object?> object => Map<String, Object?>.unmodifiable({
    for (final entry in object.entries) entry.key: _freeze(entry.value),
  }),
  final List<Object?> array => List<Object?>.unmodifiable(array.map(_freeze)),
  _ => value,
};

const _maxRepairDepth = 6;
const _maxSafeInteger = 9007199254740991;
const _minSafeInteger = -_maxSafeInteger;
const _compositions = ['allOf', 'anyOf', 'oneOf'];
final _definitionRef = RegExp(r'^#/(\$defs|definitions)/([^/]+)$');

Object? _resolveRef(_Json root, String reference) {
  final match = _definitionRef.firstMatch(reference);
  if (match == null || root[match[1]] is! _Json) return null;
  final name = match[2]!.replaceAll('~1', '/').replaceAll('~0', '~');
  return (root[match[1]] as _Json)[name];
}

Object? _parseContainer(Object? value) {
  if (value is! String) return value;
  try {
    return jsonDecode(value);
  } on FormatException {
    return value;
  }
}

// The repair hook uses JavaScript typeof to avoid choosing an ambiguous union
// or replacing a value a nullable union already accepts.
String _sourceType(Object? value) => switch (value) {
  String() => 'string',
  bool() => 'boolean',
  num() => 'number',
  _ => 'object',
};

bool _matchesType(Object? value, Object? type) => switch (type) {
  'null' => value == null,
  'string' => value is String,
  'boolean' => value is bool,
  'number' => value is num && value.isFinite,
  'integer' =>
    value is num &&
        value.isFinite &&
        value >= _minSafeInteger &&
        value <= _maxSafeInteger &&
        value.remainder(1) == 0,
  'object' => value is Map && value.keys.every((key) => key is String),
  'array' => value is List<Object?>,
  _ => false,
};

num? _parseNumber(String raw, {required bool integer}) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final radix = switch (text.length > 2
      ? text.substring(0, 2).toLowerCase()
      : '') {
    '0x' => 16,
    '0o' => 8,
    '0b' => 2,
    _ => null,
  };
  if (radix != null && (text[2] == '-' || text[2] == '+')) return null;
  final parsed = radix == null
      ? double.tryParse(text)
      : BigInt.tryParse(text.substring(2), radix: radix)?.toDouble();
  if (parsed == null || !parsed.isFinite) return null;
  if (parsed.remainder(1) != 0 ||
      parsed < _minSafeInteger ||
      parsed > _maxSafeInteger) {
    return integer ? null : parsed;
  }
  return parsed.toInt();
}

Object? _repair(Object? value, _Json schema, _Json root, int depth) {
  if (depth > _maxRepairDepth) return value;
  if (schema[r'$ref'] case final String ref) {
    final target = _resolveRef(root, ref);
    return target is _Json ? _repair(value, target, root, depth + 1) : value;
  }
  final type = schema['type'];
  if (type is List) {
    final candidates = type.where((type) => type != 'null');
    if (candidates.length != 1 ||
        (value == null && type.contains('null')) ||
        type.contains(_sourceType(value))) {
      return value;
    }
    return _repair(
      value,
      {...schema, 'type': candidates.single},
      root,
      depth + 1,
    );
  }
  if (type == null) {
    if (schema['anyOf'] is List && schema['oneOf'] is List) return value;
    final branches = schema['anyOf'] ?? schema['oneOf'];
    if (branches is! List || branches.any((item) => item is! _Json)) {
      return value;
    }
    final alternatives = branches.cast<_Json>();
    final candidates = alternatives.where((item) => item['type'] != 'null');
    if (value == null ||
        candidates.length != 1 ||
        alternatives.any((item) => item['type'] == _sourceType(value))) {
      return value;
    }
    return _repair(value, candidates.single, root, depth + 1);
  }
  return switch (type) {
    'integer' || 'number' when value is String =>
      _parseNumber(value, integer: type == 'integer') ?? value,
    'boolean' when value == 'true' => true,
    'boolean' when value == 'false' => false,
    'object' => _repairObject(value, schema, root, depth),
    'array' => _repairArray(value, schema, root, depth),
    _ => value,
  };
}

Object? _repairObject(Object? value, _Json schema, _Json root, int depth) {
  final parsed = _parseContainer(value);
  if (parsed is! _Json) return value;
  final properties = schema['properties'] as _Json? ?? const {};
  final required = schema['required'] as List? ?? const [];
  final patterned = schema['patternProperties'] is _Json;
  final composed = _compositions.any((key) => schema[key] is List);
  final closed =
      schema['additionalProperties'] == false &&
      !patterned &&
      !composed &&
      required.every(parsed.containsKey);
  final additional = patterned ? null : schema['additionalProperties'];
  _Json? result;
  for (final entry in parsed.entries) {
    final key = entry.key;
    final current = entry.value;
    final field = properties[key];
    final known = properties.containsKey(key);
    final dropsPlaceholder =
        field is _Json &&
        !required.contains(key) &&
        field['type'] is String &&
        field['type'] != 'null' &&
        !composed &&
        ![
          ..._compositions,
          'enum',
          'const',
          r'$ref',
          'nullable',
        ].any(field.containsKey);
    if ((!known && closed) ||
        (dropsPlaceholder &&
            (current == null ||
                (field['type'] != 'object' &&
                    current is _Json &&
                    current.isEmpty)))) {
      (result ??= Map.of(parsed)).remove(key);
      continue;
    }
    final member = known ? field : additional;
    if (member is! _Json) continue;
    final next = _repair(current, member, root, depth + 1);
    if (!identical(next, current)) (result ??= Map.of(parsed))[key] = next;
  }
  return result ?? parsed;
}

({List<Object?>? tuple, Object? rest}) _arrayMembers(_Json schema) {
  final prefix = schema['prefixItems'];
  final items = schema['items'];
  if (prefix is List<Object?>) return (tuple: prefix, rest: items);
  if (items is List<Object?>) {
    return (tuple: items, rest: schema['additionalItems']);
  }
  return (tuple: null, rest: items);
}

Object? _repairArray(Object? value, _Json schema, _Json root, int depth) {
  final parsed = _parseContainer(value);
  final (:tuple, :rest) = _arrayMembers(schema);
  if (parsed is List<Object?>) {
    List<Object?>? result;
    for (var i = 0; i < parsed.length; i++) {
      final member = tuple != null && i < tuple.length
          ? tuple[i] ?? rest
          : rest;
      if (member is! _Json) continue;
      final repaired = _repair(parsed[i], member, root, depth + 1);
      if (!identical(repaired, parsed[i])) {
        (result ??= List.of(parsed))[i] = repaired;
      }
    }
    return result ?? parsed;
  }
  if (tuple != null || rest is! _Json) return value;
  final repaired = _repair(value, rest, root, depth + 1);
  return _matchesType(repaired, rest['type']) ? [repaired] : value;
}

String _memberPath(String path, String key) =>
    path.isEmpty ? key : '$path.$key';

bool _jsonEqual(Object? a, Object? b) {
  if (a is List && b is List) {
    return a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => _jsonEqual(a[i], b[i]));
  }
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _jsonEqual(a[key], b[key]));
  }
  return a == b;
}

// Effect Schema.Int sees a single JS Number type. Decode a valid decimal or
// exponent spelling of an integer to Dart int, only for an integer schema.
Object? _validate(
  Object? value,
  Object? declaration,
  _Json root,
  String path,
  List<_Issue> issues,
  Set<(String, String)> resolving, {
  bool decodeIntegers = false,
}) {
  void issue(String message) => issues.add((path: path, message: message));
  Object? validate(
    Object? value,
    Object? part, {
    String? at,
    List<_Issue>? into,
  }) => _validate(
    value,
    part,
    root,
    at ?? path,
    into ?? issues,
    resolving,
    decodeIntegers: decodeIntegers,
  );
  if (declaration == false) {
    issue('Value is not allowed');
    return value;
  }
  if (declaration is! _Json) return value;
  final schema = declaration;
  if (schema[r'$ref'] case final String ref) {
    final target = _resolveRef(root, ref);
    if (target == null || !resolving.add((ref, path))) {
      issue('Cannot resolve schema reference "$ref"');
    } else {
      value = validate(value, target);
      resolving.remove((ref, path));
    }
  }
  final type = schema['type'];
  if (type != null &&
      !(type is List
          ? type.any((item) => _matchesType(value, item))
          : _matchesType(value, type))) {
    if (!(value == null && schema['nullable'] == true)) {
      issue('Expected ${type is List ? type.join(' or ') : type}');
      return value;
    }
  }
  if (decodeIntegers &&
      value is double &&
      (type == 'integer' ||
          (type is List &&
              type.contains('integer') &&
              !type.contains('number')))) {
    // The type check above rejected fractions, nonfinite and unsafe numbers.
    value = value.toInt();
  }
  if (schema['enum'] case final List permitted) {
    if (!permitted.any((item) => _jsonEqual(value, item))) {
      issue('Expected a listed value');
    }
  }
  if (schema.containsKey('const') && !_jsonEqual(value, schema['const'])) {
    issue('Expected the declared constant');
  }
  for (final keyword in _compositions) {
    final branches = schema[keyword];
    if (branches is! List) continue;
    if (keyword == 'allOf') {
      for (final branch in branches) {
        value = validate(value, branch);
      }
    } else {
      var matches = 0;
      Object? accepted;
      for (final branch in branches) {
        final errors = <_Issue>[];
        final candidate = validate(value, branch, into: errors);
        if (errors.isEmpty) {
          if (matches == 0) accepted = candidate;
          matches++;
          if (keyword == 'anyOf') break;
        }
      }
      if (keyword == 'oneOf' ? matches != 1 : matches == 0) {
        issue(
          keyword == 'oneOf'
              ? 'Expected exactly one schema alternative'
              : 'Expected a schema alternative',
        );
      } else {
        value = accepted;
      }
    }
  }
  if (schema['not'] case final _Json denied) {
    final errors = <_Issue>[];
    validate(value, denied, into: errors);
    if (errors.isEmpty) issue('Value matches a prohibited schema');
  }

  if (value is Map && _matchesType(value, 'object')) {
    final object = value.cast<String, Object?>();
    final fields = schema['properties'] as _Json? ?? const {};
    final patterns = schema['patternProperties'] as _Json? ?? const {};
    for (final key
        in (schema['required'] as List? ?? const []).whereType<String>()) {
      if (!object.containsKey(key)) {
        issues.add((path: _memberPath(path, key), message: 'Missing key'));
      }
    }
    _Json? decoded;
    for (final entry in object.entries) {
      final child = _memberPath(path, entry.key);
      var specified = fields.containsKey(entry.key);
      var item = entry.value;
      if (specified) item = validate(item, fields[entry.key], at: child);
      for (final pattern in patterns.entries) {
        if (!RegExp(pattern.key).hasMatch(entry.key)) continue;
        specified = true;
        item = validate(item, pattern.value, at: child);
      }
      if (!specified) {
        item = validate(item, schema['additionalProperties'], at: child);
      }
      if (!identical(item, entry.value)) {
        (decoded ??= Map.of(object))[entry.key] = item;
      }
    }
    return decoded ?? value;
  }
  if (value is List<Object?>) {
    final (:tuple, :rest) = _arrayMembers(schema);
    List<Object?>? decoded;
    for (var i = 0; i < value.length; i++) {
      final member = tuple != null && i < tuple.length
          ? tuple[i] ?? rest
          : rest;
      final item = validate(value[i], member, at: '$path[$i]');
      if (!identical(item, value[i])) (decoded ??= List.of(value))[i] = item;
    }
    _size(value.length, schema, 'Items', issue);
    return decoded ?? value;
  }
  if (value is String) {
    _size(value.runes.length, schema, 'Length', issue);
    if (schema['pattern'] case final String pattern) {
      if (!RegExp(pattern).hasMatch(value)) {
        issue('Expected text matching $pattern');
      }
    }
  } else if (value is num) {
    if (schema['minimum'] case final num min when value < min) {
      issue('Expected a value greater than or equal to $min');
    }
    if (schema['maximum'] case final num max when value > max) {
      issue('Expected a value less than or equal to $max');
    }
    if (schema['exclusiveMinimum'] case final num min when value <= min) {
      issue('Expected a value greater than $min');
    }
    if (schema['exclusiveMaximum'] case final num max when value >= max) {
      issue('Expected a value less than $max');
    }
  }
  return value;
}

void _size(int length, _Json schema, String key, void Function(String) issue) {
  if (schema['min$key'] case final int min when length < min) {
    issue('Expected a value with a length of at least $min');
  }
  if (schema['max$key'] case final int max when length > max) {
    issue('Expected a value with a length of at most $max');
  }
}
