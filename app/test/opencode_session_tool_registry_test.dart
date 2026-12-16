import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';

const _session = 'tool-registry-fixture';
const _model = SessionModelRef(providerId: 'local', id: 'fixture');
const _object = {'type': 'object'};
const _integer = {'type': 'integer'};
const _string = {'type': 'string'};
const _boolean = {'type': 'boolean'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // core/src/tool.ts:619–696, tool/model-policy.ts:7–38.
  test('locks model definitions, offers patch vs edit, and leaves direct search available', () {
    final source = <String, Object?>{
      'type': 'object',
      'properties': {
        'query': <String, Object?>{'type': 'string'},
      },
      'required': <String>['query'],
    };
    final commands = [
      for (final name in [
        'websearch',
        'write',
        'glob',
        'patch',
        'grep',
        'edit',
        'webfetch',
      ])
        SessionToolDefinition(
          name: name,
          description: 'Tool $name',
          parameters: name == 'grep' ? source : _object,
          execute: (_) => const SessionLocalToolResult(),
          permission: name == 'glob' ? 'scan' : null,
        ),
    ];
    final registry = SessionToolRegistry(commands);
    commands.clear();
    final sourceProperties = source['properties'] as Map;
    (sourceProperties['query'] as Map)['type'] = 'integer';
    (source['required'] as List).clear();

    final gpt = registry.snapshot(apiModelId: 'GPT-5-mini');
    expect(gpt.definitions.map((item) => item.name), [
      'glob',
      'grep',
      'patch',
      'webfetch',
    ]);
    final search = gpt.definitions.singleWhere((item) => item.name == 'grep');
    expect(search.parameters, {
      'type': 'object',
      'properties': {'query': _string},
      'required': ['query'],
    });
    final property = (search.parameters['properties'] as Map)['query'] as Map;
    expect(() => property['type'] = 'boolean', throwsUnsupportedError);
    expect(
      () => (search.parameters['required'] as List).clear(),
      throwsUnsupportedError,
    );
    expect(gpt.definitions.clear, throwsUnsupportedError);

    for (final id in ['GPT-4.1', 'gpt-oss-20b', 'other']) {
      final snapshot = registry.snapshot(
        model: SessionModelRef(providerId: 'local', id: id),
        webSearch: true,
        isActionDenied: (permission) => permission == 'scan',
      );
      expect(snapshot.definitions.map((item) => item.name), [
        'edit',
        'grep',
        'webfetch',
        'websearch',
        'write',
      ]);
    }
    expect(
      registry
          .snapshot(
            model: const SessionModelRef(providerId: 'local', id: 'gpt-5'),
            apiModelId: 'gpt-4',
          )
          .definitions
          .map((item) => item.name),
      containsAll(['edit', 'write']),
    );
    expect(
      registry.snapshot().definitions.map((item) => item.name),
      containsAll(['edit', 'patch', 'write']),
    );
  });

  // plugin/tool-input-repair-integration.test.ts:19–51 and tool-input-repair.test.ts:319–430.
  test('repairs before decoding or asking, preserves identity, and forwards ordinary results', () async {
    const arguments =
        r'{"count":"2","enabled":"true","extra":true,"options":"{\"optional\":null,\"mode\":\"on\"}","pair":["3","false","4.5"],"dictionary":{"first":"5"},"tags":"one","nullable":"6"}';
    const native = {
      'local': {'itemId': 'fc_fixture'},
    };
    final order = <String>[];
    final registry = SessionToolRegistry([
      SessionToolDefinition(
        name: 'repair_fixture',
        description: 'Pure fixture',
        permission: 'inspect',
        parameters: const {
          ..._object,
          'additionalProperties': false,
          'properties': {
            'count': _integer,
            'enabled': _boolean,
            'options': {
              ..._object,
              'properties': {'optional': _string, 'mode': _string},
            },
            'pair': {
              'type': 'array',
              'prefixItems': [_integer, _boolean],
              'items': {'type': 'number'},
            },
            'dictionary': {
              ..._object,
              'additionalProperties': {r'$ref': r'#/$defs/position~1value'},
            },
            'tags': {'type': 'array', 'items': _string},
            'nullable': {
              'type': ['integer', 'null'],
            },
          },
          'required': ['count', 'enabled'],
          r'$defs': {'position/value': _integer},
        },
        execute: (invocation) {
          order.add('execute');
          expect(invocation.call.id, 'call-repair');
          expect(invocation.call.native, native);
          expect(invocation.call.namespace, 'fixture');
          invocation.progress({'stage': 'inspected'});
          return const SessionLocalToolResult(
            metadata: {'report': true},
            content: [
              {'type': 'text', 'text': 'fixture result'},
            ],
          );
        },
      ),
    ]);
    final offered = registry.snapshot(
      authorize: (permission, invocation) {
        order.add('authorize');
        expect(permission, 'inspect');
        expect(invocation.call.recordInput, {
          'count': 2,
          'enabled': true,
          'options': {'mode': 'on'},
          'pair': [3, false, 4.5],
          'dictionary': {'first': 5},
          'tags': ['one'],
          'nullable': 6,
        });
        expect(
          () => invocation.call.recordInput['count'] = 99,
          throwsUnsupportedError,
        );
        return null;
      },
    );
    final result = await _run(offered, const [
      SessionToolCall(
        id: 'call-repair',
        name: 'repair_fixture',
        namespace: 'fixture',
        input: arguments,
        native: native,
      ),
    ]);
    expect(order, ['authorize', 'execute']);
    expect(result.local.single.content.single['text'], 'fixture result');
    final event = result.events.singleWhere(
      (event) => event.kind == SessionEventKind.toolCalled,
    );
    expect(event.data['input'], {'value': arguments});
    final payload = result.requests.last.messages
        .where((message) => message.role == 'tool')
        .expand((message) => message.content)
        .single;
    expect(
      (payload['content'] as List).single,
      containsPair('text', 'fixture result'),
    );
  });

  // tool/runtime.ts:131–168, tool.ts:698–749.
  test('bad arguments and unavailable entitlements yield recoverable results without dispatch', () async {
    var attempts = 0;
    var checks = 0;
    final registry = SessionToolRegistry([
      for (final name in ['inspect_fixture', 'hidden_fixture'])
        SessionToolDefinition(
          name: name,
          description: 'Fixture',
          permission: name,
          parameters: const {
            ..._object,
            'additionalProperties': false,
            'properties': {
              'position': {..._integer, 'minimum': 0},
              'enabled': _boolean,
              'items': {'type': 'array', 'items': _integer, 'minItems': 1},
            },
            'required': ['position', 'enabled'],
          },
          execute: (_) {
            attempts++;
            return const SessionLocalToolResult();
          },
        ),
    ]);
    final result = await _run(
      registry.snapshot(
        isActionDenied: (permission) => permission == 'hidden_fixture',
        authorize: (_, _) {
          checks++;
          return null;
        },
      ),
      const [
        SessionToolCall(
          id: 'bad',
          name: 'inspect_fixture',
          input: {'position': '-1', 'items': '[]', 'extra': true},
        ),
        SessionToolCall(
          id: 'unparseable',
          name: 'inspect_fixture',
          input: '{broken',
        ),
        SessionToolCall(
          id: 'hidden',
          name: 'hidden_fixture',
          input: {'position': 2, 'enabled': true},
        ),
        SessionToolCall(id: 'missing', name: 'unknown_fixture', input: {}),
      ],
    );
    expect(attempts, 0);
    expect(checks, 0);
    expect(result.requests, hasLength(2));
    expect(
      result.local.map((item) => item.error?['type']),
      everyElement('tool.execution'),
    );
    final invalid = result.local.first.error!['message'] as String;
    expect(invalid, contains('enabled: Missing key'));
    expect(
      invalid,
      contains('position: Expected a value greater than or equal to 0'),
    );
    expect(
      invalid,
      contains('items: Expected a value with a length of at least 1'),
    );
    // No guessing/drop with a required field absent even in a closed object.
    expect(invalid, contains('extra: Value is not allowed'));
    expect(
      result.local[1].error?['message'],
      contains('root: Expected object'),
    );
    expect(
      result.local[2].error?['message'],
      contains('No tool named "hidden_fixture"'),
    );
    expect(
      result.local[3].error?['message'],
      contains('No tool named "unknown_fixture"'),
    );
    expect(
      result.events.where((event) => event.kind == SessionEventKind.stepFailed),
      isEmpty,
    );
  });

  // plugin/tool-input-repair.test.ts:139–248,348–374.
  test(
    'does not guess at a union, pattern-owned key, or nullable value',
    () async {
      final actual = <Map<String, Object?>>[];
      final snapshot = SessionToolRegistry([
        SessionToolDefinition(
          name: 'inspect_fixture',
          description: 'Fixture',
          parameters: const {
            ..._object,
            'additionalProperties': false,
            'properties': {
              'nullable': {
                'anyOf': [
                  _integer,
                  {'type': 'null'},
                ],
              },
              'union': {
                'anyOf': [_string, _integer],
              },
            },
            'patternProperties': {r'^count$': _integer},
          },
          execute: (invocation) {
            actual.add(invocation.call.recordInput);
            return const SessionLocalToolResult();
          },
        ),
      ]).snapshot();
      final result = await _run(snapshot, const [
        SessionToolCall(
          id: 'passed',
          name: 'inspect_fixture',
          input: {'nullable': null, 'union': '3', 'count': 3},
        ),
        SessionToolCall(
          id: 'bad',
          name: 'inspect_fixture',
          input: {'count': '4'},
        ),
      ]);
      expect(actual.single, {'nullable': null, 'union': '3', 'count': 3});
      expect(result.local.first.content, [
        {'type': 'text', 'text': 'undefined'},
      ]);
      expect(
        result.local.last.error!['message'],
        contains('count: Expected integer'),
      );
    },
  );

  test('forwards a declined or corrected result and cannot run a scoped tool without authorization', () async {
    var attempts = 0;
    final registry = SessionToolRegistry([
      SessionToolDefinition(
        name: 'inspect_fixture',
        description: 'Fixture',
        permission: 'inspect',
        parameters: _object,
        execute: (_) {
          attempts++;
          return const SessionLocalToolResult();
        },
      ),
    ]);
    const unavailable = SessionLocalToolResult(
      error: {'type': 'permission.corrected', 'message': 'Only the heading.'},
    );
    const calls = [
      SessionToolCall(
        id: 'scope',
        name: 'inspect_fixture',
        input: <String, Object?>{},
      ),
    ];
    final denied = await _run(
      registry.snapshot(authorize: (_, _) => unavailable),
      calls,
    );
    expect(denied.local.single, same(unavailable));
    final missing = await _run(registry.snapshot(), calls);
    expect(missing.local.single.error?['message'], contains('not configured'));
    expect(attempts, 0);
  });
  // tool-execute.test.ts:163–204; explicit null is not omitted output.
  test('settles declared output, preserving content and metadata without projecting a second result', () async {
    // ReadToolFileSystem.Output is a text/directory/media union. Exercise
    // the directory branch as a pure result, without reading the filesystem.
    final entry = <String, Object?>{'type': 'string'};
    final outputSchema = {
      'anyOf': [
        {
          ..._object,
          'properties': {
            'type': {'const': 'text'},
            'content': _string,
            'offset': {..._integer, 'minimum': 1},
          },
          'required': ['type', 'content', 'offset'],
        },
        {
          ..._object,
          'properties': {
            'type': {'const': 'directory'},
            'entries': {'type': 'array', 'items': entry},
            'next': {..._integer, 'minimum': 1},
          },
          'required': ['type', 'entries'],
        },
      ],
    };
    final registry = SessionToolRegistry([
      SessionToolDefinition(
        name: 'structured_result',
        description: 'Fixture',
        parameters: _object,
        outputSchema: outputSchema,
        execute: (invocation) => SessionLocalToolResult(
          output: (
            value: const {
              'type': 'directory',
              'entries': ['notes.md'],
            },
          ),
          content: invocation.call.id == 'explicit'
              ? const [
                  {'type': 'text', 'text': 'Provided content'},
                ]
              : const [],
          metadata: const {'title': 'Result title'},
        ),
      ),
      SessionToolDefinition(
        name: 'null_result',
        description: 'Fixture',
        parameters: _object,
        outputSchema: const {'type': 'null'},
        execute: (_) => const SessionLocalToolResult(output: (value: null)),
      ),
      SessionToolDefinition(
        name: 'string_result',
        description: 'Fixture',
        parameters: _object,
        outputSchema: _string,
        execute: (_) =>
            const SessionLocalToolResult(output: (value: 'a "quoted" value')),
      ),
    ]);
    entry['type'] = 'integer';
    final result = await _run(registry.snapshot(), const [
      SessionToolCall(
        id: 'generated',
        name: 'structured_result',
        input: <String, Object?>{},
      ),
      SessionToolCall(
        id: 'explicit',
        name: 'structured_result',
        input: <String, Object?>{},
      ),
      SessionToolCall(
        id: 'nullable',
        name: 'null_result',
        input: <String, Object?>{},
      ),
      SessionToolCall(
        id: 'string',
        name: 'string_result',
        input: <String, Object?>{},
      ),
    ]);
    final successful = {
      for (final event in result.events.where(
        (event) => event.kind == SessionEventKind.toolSuccess,
      ))
        event.data['id']: event.data,
    };
    expect(successful, hasLength(4));
    expect(successful['generated']?['content'], [
      {'type': 'text', 'text': '{"type":"directory","entries":["notes.md"]}'},
    ]);
    expect(successful['explicit']?['content'], [
      {'type': 'text', 'text': 'Provided content'},
    ]);
    expect(successful['nullable']?['content'], [
      {'type': 'text', 'text': 'null'},
    ]);
    expect(successful['string']?['content'], [
      {'type': 'text', 'text': 'a "quoted" value'},
    ]);
    expect(successful['generated']?['metadata'], {'title': 'Result title'});
    expect(successful['explicit']?['metadata'], {'title': 'Result title'});
    expect(successful.values.any((data) => data.containsKey('output')), false);
    expect(
      result.local
          .singleWhere((outcome) => outcome.output?.value == null)
          .output,
      (value: null),
    );
  });

  // tool-execute.test.ts:206–228; runtime.ts:66–85 distinguishes a defect
  // (undeclared output) from ordinary typed failures (missing/invalid output).
  test('refuses omitted, invalid JSON, wrong-schema, and undeclared structured results with content', () async {
    const presentation = [
      {'type': 'text', 'text': 'Incomplete output'},
    ];
    final registry = SessionToolRegistry([
      for (final (name, schema, outcome) in [
        (
          'omitted',
          _string,
          const SessionLocalToolResult(content: presentation),
        ),
        (
          'wrong_schema',
          _integer,
          const SessionLocalToolResult(
            content: presentation,
            output: (value: '2'),
          ),
        ),
        (
          'non_json',
          _object,
          const SessionLocalToolResult(
            content: presentation,
            output: (value: _JsonLikeFixture()),
          ),
        ),
        (
          'undeclared',
          null,
          const SessionLocalToolResult(
            content: presentation,
            output: (value: 2),
          ),
        ),
      ])
        SessionToolDefinition(
          name: name,
          description: 'Fixture',
          parameters: _object,
          outputSchema: schema,
          execute: (_) => outcome,
        ),
    ]);
    final result = await _run(registry.snapshot(), [
      for (final name in ['omitted', 'wrong_schema', 'non_json', 'undeclared'])
        SessionToolCall(id: name, name: name, input: const <String, Object?>{}),
    ]);
    expect(
      result.local,
      hasLength(3),
    ); // The undeclared defect throws at the registry.
    final failures = {
      for (final event in result.events.where(
        (event) => event.kind == SessionEventKind.toolFailed,
      ))
        event.data['id']: event.data['error'] as Map,
    };
    expect(
      failures['omitted']?['message'],
      'Tool did not return its declared output',
    );
    expect(
      failures['wrong_schema']?['message'],
      contains('invalid value for its output schema: root: Expected integer'),
    );
    expect(failures['non_json']?['message'], contains('non-JSON value'));
    expect(failures['undeclared']?['type'], 'unknown');
    expect(
      result.events.where(
        (event) => event.kind == SessionEventKind.toolSuccess,
      ),
      isEmpty,
    );
    expect(
      result.events.where((event) => event.kind == SessionEventKind.stepFailed),
      isEmpty,
    );
    expect(result.requests, hasLength(2));
  });
}

/// Drives the real runner/SQLite/projector; the provider and business tool
/// callback are fixtures, so no external requests or workspaces are touched.
Future<
  ({
    List<SessionRunnerRequest> requests,
    List<SessionLocalToolResult> local,
    List<SessionEvent> events,
  })
>
_run(SessionToolSnapshot snapshot, List<SessionToolCall> calls) async {
  final directory = await Directory.systemTemp.createTemp('registry-test-');
  final store = await OpenCodeSessionStore.open(
    File('${directory.path}/session.sqlite'),
  );
  final requests = <SessionRunnerRequest>[];
  final local = <SessionLocalToolResult>[];
  final failures = <Object>[];
  final runner = OpenCodeSessionRunner(
    store,
    select: (_) => SessionRunnerSelection(
      agent: 'fixture',
      model: _model,
      tools: snapshot.definitions,
      system: const [],
    ),
    stream: (request) {
      requests.add(request);
      if (requests.length == 1) {
        return Stream.fromIterable([
          ...calls,
          const SessionModelFinish(reason: 'tool-calls'),
        ]);
      }
      return Stream.value(const SessionModelFinish(reason: 'stop'));
    },
    executeTool: (invocation) async {
      final result = await snapshot.execute(invocation);
      local.add(result);
      return result;
    },
  );
  final coordinator = SessionRunCoordinator(
    store,
    drain: runner.drain,
    reportLifecycleFailure: (error, _) => failures.add(error),
  );
  try {
    store.create(sessionId: _session, workspaceId: 'fixture');
    await store.prompt(
      sessionId: _session,
      resume: false,
      prepare: (_) => {'text': 'Inspect the fixture.'},
    );
    await coordinator.run(_session);
    expect(failures, isEmpty);
    return (requests: requests, local: local, events: store.events(_session));
  } finally {
    await coordinator.close();
    store.close();
    await directory.delete(recursive: true);
  }
}

// Dart's default encoder can serialize this object; the registry may accept
// only a JSON value, not call arbitrary adapter code to make it one.
final class _JsonLikeFixture {
  const _JsonLikeFixture();
  Map<String, Object?> toJson() => {};
}
