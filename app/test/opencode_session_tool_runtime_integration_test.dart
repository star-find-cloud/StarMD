import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';
import 'package:starmd/ai/session/session_tool_runtime.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';
import 'support/opencode_session_responses_fixture.dart';

class _LoopbackHttp extends HttpOverrides {}

const _session = 'tool-runtime';
const _selection = SessionToolSelection(
  'note.md',
  start: 7,
  end: 11,
  revision: 1,
);
const _valid = '{"path":"note.md","start":7,"end":11}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // plugin/tool-input-repair-integration.test.ts:19–51 and tool/runtime.ts.
  test(
    'root JSON input is repaired before permission, execution and replay',
    () async {
      final fixture = await _fixture();
      fixture.respond([
        (
          'read',
          jsonEncode('{"path":"note.md","start":"7","end":"11","extra":true}'),
        ),
      ]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      final target = prompt.request.targets.single;
      expect((target.path, target.start, target.end), ('note.md', 7, 11));
      expect(fixture.reads, isEmpty);
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.once),
        isTrue,
      );
      await run;

      expect(fixture.tools, containsAll(['read', 'glob', 'grep', 'patch']));
      for (final unavailable in ['shell', 'bash', 'write', 'edit']) {
        expect(fixture.tools, isNot(contains(unavailable)));
      }
      expect(
        fixture.server.bodies.first['input'].toString(),
        isNot(contains('shell')),
      );
      expect(fixture.reads.single, {'path': 'note.md', 'start': 7, 'end': 11});
      expect(fixture.outputs, ['note']);
      final reopened = await fixture.reopen();
      expect(reopened.savedToolPermissions('fixture'), isEmpty);
      expect(
        reopened
            .events(_session)
            .where((event) => event.kind == SessionEventKind.toolSuccess),
        hasLength(1),
      );
      final calls = reopened
          .events(_session)
          .where((event) => event.kind == SessionEventKind.toolCalled);
      expect((calls.single.data['input'] as Map)['value'], isA<String>());
    },
  );

  test(
    'selection denies whole or wider ranges and rejects stale grants',
    () async {
      final fixture = await _fixture();
      fixture.respond([
        ('read', '{"path":"note.md","start":6,"end":11}'),
        ('read', '{"path":"other.md","start":7,"end":11}'),
        ('read', '{"path":"note.md"}'),
        ('read', _valid),
      ]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      // The first three are policy blocks, not expanded permission prompts.
      expect(fixture.permissions.pending(_session), [prompt]);
      expect(prompt.request.callId, 'call_3');
      fixture.selected = null;
      fixture.permissions.scopeChanged(_session);
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.once),
        isFalse,
      );
      await run;
      expect(fixture.reads, isEmpty);
      final reopened = await fixture.reopen();
      final failures = reopened
          .events(_session)
          .where((event) => event.kind == SessionEventKind.toolFailed);
      expect(failures, hasLength(4));
      expect(
        failures.map((event) => (event.data['error'] as Map)['type']),
        everyElement('permission.rejected'),
      );
      expect(fixture.outputs, hasLength(4));
    },
  );

  test(
    'feedback is returned to the model; unavailable tools do not execute',
    () async {
      final fixture = await _fixture();
      fixture.respond([('read', _valid), ('write', '{}'), ('bash', '{}')]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      const feedback = 'Use the title lines instead.';
      expect(
        fixture.permissions.reply(
          prompt.id,
          SessionPermissionReply.reject,
          feedback: feedback,
        ),
        isTrue,
      );
      await run;
      expect(fixture.reads, isEmpty);
      final errors = fixture.outputs.map(
        (value) => jsonDecode(value as String) as Map,
      );
      expect(errors.map((error) => error['type']), [
        'permission.rejected',
        'tool.execution',
        'tool.execution',
      ]);
      expect(
        errors.map((error) => error['message']),
        containsAll([
          feedback,
          contains('No tool named "write"'),
          contains('No tool named "bash"'),
        ]),
      );
      expect(
        fixture.store.executionSummary(_session).outcome,
        SessionExecutionOutcome.succeeded,
      );
    },
  );

  // session-permission-decline.test.ts:190–209: one interrupted terminal,
  // no second model request; a running sibling is actually closed first.
  test(
    'decline stops peers and retains ownership until their socket closes',
    () async {
      final started = Completer<void>(), closeStarted = Completer<void>();
      final releaseClose = Completer<void>(), closed = Completer<void>();
      final peerDone = Completer<SessionLocalToolResult>();
      final fixture = await _fixture(
        peer: (invocation) async {
          final listener = await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          invocation.cancellation.registerHardCancel(() async {
            closeStarted.complete();
            await releaseClose.future;
            await listener.close();
            closed.complete();
          });
          started.complete();
          return peerDone.future;
        },
      );
      addTearDown(() async {
        if (started.isCompleted && !closed.isCompleted) {
          fixture.coordinator.interrupt(_session);
          if (!releaseClose.isCompleted) releaseClose.complete();
          await closed.future.timeout(const Duration(seconds: 5));
        }
        if (!peerDone.isCompleted) {
          peerDone.complete(const SessionLocalToolResult());
        }
      });
      fixture.respond([('read', _valid), ('grep', '{}')]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      await started.future.timeout(const Duration(seconds: 5));
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.reject),
        isTrue,
      );
      await closeStarted.future.timeout(const Duration(seconds: 5));
      try {
        expect(closed.isCompleted, isFalse);
        expect(fixture.store.executionSummary(_session).claimedMs, isNotNull);
        expect(fixture.reads, isEmpty);
      } finally {
        releaseClose.complete();
      }
      await run;
      expect(closed.isCompleted, isTrue);
      expect(peerDone.isCompleted, isFalse);
      expect(fixture.server.bodies, hasLength(1));
      expect(fixture.permissions.pending(_session), isEmpty);
      final reopened = await fixture.reopen();
      final interrupted = reopened
          .events(_session)
          .where(
            (event) => event.kind == SessionEventKind.executionInterrupted,
          );
      expect(interrupted.single.data['reason'], 'user');
      final result = reopened.executionSummary(_session);
      expect(result.outcome, SessionExecutionOutcome.interrupted);
      expect(result.claimedMs, isNull);
      final failures = reopened
          .events(_session)
          .where((event) => event.kind == SessionEventKind.toolFailed);
      expect(
        failures.map((event) => (event.data['error'] as Map)['message']),
        contains('The user declined this tool call'),
      );
    },
  );

  test(
    'stopping a pending ask discards its late response without execution',
    () async {
      final fixture = await _fixture();
      fixture.respond([('read', _valid)]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      expect(fixture.coordinator.interrupt(_session), isTrue);
      await run;
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.once),
        isFalse,
      );
      expect(fixture.permissions.pending(_session), isEmpty);
      expect(fixture.reads, isEmpty);
      expect(fixture.server.bodies, hasLength(1));
      expect(fixture.store.executionSummary(_session).claimedMs, isNull);
    },
  );
  test(
    'an explicit workspace always grant survives reopen and can be revoked',
    () async {
      final fixture = await _fixture(selectionOnly: false);
      fixture.respond([('read', _valid)]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      expect(prompt.canSave, isTrue);
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.always),
        isTrue,
      );
      await run;
      expect(fixture.outputs, ['note']);
      final reopened = await fixture.reopen();
      final permissions = _permissions(reopened);
      addTearDown(permissions.close);
      expect(
        permissions.evaluate(prompt.request),
        SessionPermissionEffect.allow,
      );
      expect(permissions.revoke('read', 'note.md'), isTrue);
      expect(permissions.evaluate(prompt.request), SessionPermissionEffect.ask);
      expect(
        fixture.permissions.evaluate(prompt.request),
        SessionPermissionEffect.ask,
      );
      final subsequent = _permissions(await fixture.reopen());
      addTearDown(subsequent.close);
      expect(subsequent.evaluate(prompt.request), SessionPermissionEffect.ask);
    },
  );
}

SessionToolPermission _permissions(OpenCodeSessionStore store) =>
    SessionToolPermission(
      loadSaved: () => store.savedToolPermissions('fixture'),
      saveRules: (action, resources, allow) => store.setSavedToolPermissions(
        'fixture',
        action,
        resources,
        allow: allow,
      ),
    );

Future<_Fixture> _fixture({
  SessionToolExecutor? peer,
  bool selectionOnly = true,
}) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = _LoopbackHttp();
  addTearDown(() => HttpOverrides.global = previous);
  final server = await ModelServer.create();
  addTearDown(server.close);
  final folder = await Directory.systemTemp.createTemp('starmd-tool-runtime-');
  addTearDown(() => folder.delete(recursive: true));
  final file = File('${folder.path}/chat.db');
  final store = await OpenCodeSessionStore.open(file);
  addTearDown(store.close);
  store.create(sessionId: _session, workspaceId: 'fixture');
  final config = ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.custom,
    name: 'loopback',
    model: 'synthetic',
    endpoint: server.endpoint,
    protocol: ModelProtocol.responses,
  );
  final transport = OpenCodeModelTransport(
    clientFactory: server.client,
    authorize: (_) => (config: config, key: 'test-key'),
  );
  final permissions = _permissions(store);
  addTearDown(permissions.close);
  final reads = <Map<String, Object?>>[];
  late final _Fixture fixture;
  final registry = SessionToolRegistry([
    SessionToolDefinition(
      name: 'read',
      description: 'Read a synthetic note range',
      permission: 'read',
      parameters: const {
        'type': 'object',
        'additionalProperties': false,
        'required': ['path'],
        'properties': {
          'path': {'type': 'string'},
          'start': {'type': 'integer'},
          'end': {'type': 'integer'},
        },
      },
      execute: (invocation) {
        final input = invocation.call.recordInput;
        reads.add(input);
        final text = 'hidden note private'.substring(
          input['start'] as int,
          input['end'] as int,
        );
        return SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': text},
          ],
        );
      },
    ),
    for (final tool in ['glob', 'grep', 'patch', 'write', 'edit'])
      SessionToolDefinition(
        name: tool,
        description: 'Synthetic $tool definition',
        parameters: const {'type': 'object'},
        execute: tool == 'grep' && peer != null
            ? peer
            : (_) => fail('Unexpected execution: $tool'),
      ),
  ]);
  final runtime = SessionToolRuntime(
    registry: registry,
    permissions: permissions,
    accessFor: (action, invocation) {
      expect(action, 'read');
      final input = invocation.call.recordInput;
      final path = input['path'] as String;
      return (
        scope: selectionOnly
            ? SessionToolScope.selection(
                canAccess: (_) => true,
                current: () => fixture.selected,
              )
            : SessionToolScope.workspace(
                canAccess: (path) => path == 'note.md',
              ),
        resources: [path],
        save: [if (!selectionOnly) path],
        targets: [
          SessionToolFileTarget(
            path,
            start: input['start'] as int?,
            end: input['end'] as int?,
            revision: 1,
          ),
        ],
      );
    },
  );
  final runner = OpenCodeSessionRunner(
    store,
    stream: transport.stream,
    select: (id) => runtime.select(
      const SessionRunnerSelection(
        agent: 'build',
        model: SessionModelRef(providerId: 'openai', id: 'gpt-5-fixture'),
      ),
      sessionId: id,
    ),
  );
  final coordinator = SessionRunCoordinator(
    store,
    drain: runner.drain,
    reportLifecycleFailure: (error, _) => fail('$error'),
  );
  fixture = _Fixture(server, store, file, coordinator, permissions, reads);
  // Close the permission waits before joining an incomplete run on test failure.
  addTearDown(() async {
    permissions.close();
    await coordinator.close().timeout(const Duration(seconds: 6));
  });
  return fixture;
}

final class _Fixture {
  _Fixture(
    this.server,
    this.store,
    this.file,
    this.coordinator,
    this.permissions,
    this.reads,
  );
  final ModelServer server;
  final OpenCodeSessionStore store;
  final File file;
  final SessionRunCoordinator coordinator;
  final SessionToolPermission permissions;
  final List<Map<String, Object?>> reads;
  SessionToolSelection? selected = _selection;

  void respond(List<(String, String)> calls) {
    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      startOpenCodeResponse(response, 'root');
      if (server.bodies.length > 1) {
        finishOpenCodeResponse(response, 'Acknowledged');
        return;
      }
      for (final (index, (name, arguments)) in calls.indexed) {
        writeOpenCodeResponseCall(
          response,
          index: index,
          name: name,
          arguments: arguments,
          completed: true,
        );
      }
      writeOpenCodeResponseFrame(response, {'type': 'response.completed'});
    };
  }

  Future<void> send() async {
    await store.prompt(
      sessionId: _session,
      prepare: (_) => {'text': 'Check the selected section.'},
    );
    await coordinator.awaitIdle(_session).timeout(const Duration(seconds: 8));
  }

  Future<SessionToolPermissionPrompt> pending() async {
    final watch = Stopwatch()..start();
    while (permissions.pending(_session).isEmpty) {
      if (watch.elapsed > const Duration(seconds: 5)) {
        fail('Permission was not asked.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return permissions.pending(_session).single;
  }

  Future<OpenCodeSessionStore> reopen() async {
    final reopened = await OpenCodeSessionStore.open(file);
    addTearDown(reopened.close);
    return reopened;
  }

  List<Object?> get outputs => [
    for (final item in (server.bodies.last['input'] as List).whereType<Map>())
      if (item['type'] == 'function_call_output') item['output'],
  ];

  Iterable<Object?> get tools => (server.bodies.first['tools'] as List)
      .whereType<Map>()
      .map((tool) => tool['name']);
}
