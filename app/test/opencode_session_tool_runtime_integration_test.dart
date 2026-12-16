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

  for (final change in [
    'selection',
    'workspace',
    'saved',
    'policy',
    'service',
  ]) {
    test('rechecks $change synchronously before dispatch', () async {
      late final _Fixture fixture;
      var scheduled = false;
      var access = true;
      OpenCodeSessionStore? other;
      fixture = await _fixture(
        selectionOnly: change == 'selection',
        rules: [
          if (change != 'saved')
            const SessionPermissionRule(
              'read',
              '*',
              SessionPermissionEffect.allow,
            ),
        ],
        canAccess: (_) {
          if (!scheduled) {
            scheduled = true;
            // The first evaluation returns permission while the grant becomes
            // stale in the microtask gap before registry dispatch.
            scheduleMicrotask(() {
              switch (change) {
                case 'selection':
                  fixture.selected = null;
                case 'workspace':
                  access = false;
                case 'saved':
                  other!.setSavedToolPermissions('fixture', 'read', [
                    'note.md',
                  ], allow: false);
                case 'policy':
                  fixture.permissions.setSessionRules(_session, const [
                    SessionPermissionRule(
                      'read',
                      '*',
                      SessionPermissionEffect.deny,
                    ),
                  ]);
                case 'service':
                  fixture.permissions.close();
              }
            });
          }
          return access;
        },
      );
      if (change == 'saved') {
        fixture.store.setSavedToolPermissions('fixture', 'read', [
          'note.md',
        ], allow: true);
        other = await fixture.reopen();
      }
      fixture.respond([('read', _valid)]);
      await fixture.send();
      expect(scheduled, isTrue);
      expect(fixture.reads, isEmpty);
      expect(fixture.permissions.pending(_session), isEmpty);
      expect(
        fixture.toolErrors['call_0']?['type'],
        change == 'service' ? 'aborted' : 'permission.rejected',
      );
      expect(fixture.server.bodies, hasLength(change == 'service' ? 1 : 2));
      expect(fixture.store.executionSummary(_session).claimedMs, isNull);
    });
  }

  test('fully denied implicit action is hidden and cannot run', () async {
    var called = false;
    final fixture = await _fixture(
      rules: const [
        SessionPermissionRule('grep', '*', SessionPermissionEffect.deny),
      ],
      peer: (_) {
        called = true;
        return const SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': 'unexpected'},
          ],
        );
      },
    );
    fixture.respond([('grep', '{}')]);
    await fixture.send();
    expect(fixture.tools, isNot(contains('grep')));
    expect(fixture.tools, contains('glob'));
    expect(called, isFalse);
    expect(fixture.toolErrors['call_0']?['type'], 'tool.execution');
  });

  test(
    'Windows path deny applies to mixed-case extensions through HTTPS',
    () async {
      final fixture = await _fixture(
        selectionOnly: false,
        windows: true,
        canAccess: (_) => true,
        rules: const [
          SessionPermissionRule('READ', '*.env', SessionPermissionEffect.deny),
          SessionPermissionRule(
            'read',
            'note.md',
            SessionPermissionEffect.allow,
          ),
        ],
      );
      fixture.respond([
        ('read', '{"path":"Secrets.ENV","start":7,"end":11}'),
        ('read', _valid),
      ]);
      await fixture.send();
      expect(fixture.permissions.pending(_session), isEmpty);
      expect(fixture.toolErrors['call_0']?['type'], 'permission.rejected');
      expect(fixture.reads.single['path'], 'note.md');
      expect(fixture.tools, contains('read'));
    },
  );

  test(
    'numeric JSON integer spellings remain ints through approval and execution',
    () async {
      final fixture = await _fixture();
      fixture.respond([('read', '{"path":"note.md","start":7.0,"end":1.1e1}')]);
      final run = fixture.send();
      final prompt = await fixture.pending();
      expect(
        (
          prompt.request.targets.single.start,
          prompt.request.targets.single.end,
        ),
        (7, 11),
      );
      expect(
        fixture.permissions.reply(prompt.id, SessionPermissionReply.once),
        isTrue,
      );
      await run;
      expect(fixture.reads.single['start'], isA<int>());
      expect(fixture.reads.single['end'], isA<int>());
      expect(fixture.outputs, ['note']);
    },
  );

  // Permission replies settle immediately; step.ts:199,228–230,352–370
  // publishes declines after streaming, in provider call order, not UI order.
  test('rejecting the second prompt records both declines in call order after streaming', () async {
    final fixture = await _fixture();
    final providerDone = Completer<void>();
    addTearDown(() {
      if (!providerDone.isCompleted) providerDone.complete();
    });
    fixture.respond([
      ('read', _valid),
      ('read', _valid),
    ], beforeFinish: providerDone.future);
    final run = fixture.send();
    final prompts = await fixture.prompts(2);
    final second = prompts.singleWhere(
      (prompt) => prompt.request.callId == 'call_1',
    );
    expect(
      fixture.permissions.reply(second.id, SessionPermissionReply.reject),
      isTrue,
    );
    // Drain the reply futures while the provider is deliberately still open.
    await Future<void>.delayed(Duration.zero);
    final beforeEof = _firstStepSettlements(fixture.store);
    final pendingAfterReply = fixture.permissions.pending(_session);
    providerDone.complete();
    await run;

    final reopened = await fixture.reopen();
    final settled = _firstStepSettlements(reopened);
    expect(_settlementOrder(settled), [
      (SessionEventKind.stepStreamed, null),
      (SessionEventKind.toolFailed, 'call_0'),
      (SessionEventKind.toolFailed, 'call_1'),
      (SessionEventKind.stepFailed, null),
    ]);
    expect(
      settled
          .where((event) => event.kind == SessionEventKind.toolFailed)
          .map((event) => event.data['error']),
      List.filled(2, {
        'type': 'aborted',
        'message': 'The user declined this tool call',
      }),
    );
    final interrupted = reopened
        .events(_session)
        .singleWhere(
          (event) => event.kind == SessionEventKind.executionInterrupted,
        );
    expect(interrupted.sequence, greaterThan(settled.last.sequence));
    expect(interrupted.data['reason'], 'user');
    expect(beforeEof, isEmpty);
    expect(pendingAfterReply, isEmpty);
    expect(fixture.reads, isEmpty);
    expect(fixture.server.bodies, hasLength(1));
    expect(
      reopened.executionSummary(_session).outcome,
      SessionExecutionOutcome.interrupted,
    );
    expect(reopened.executionSummary(_session).claimedMs, isNull);
  });

  for (final closeService in [false, true]) {
    test(
      'closing ${closeService ? 'service' : 'session'} is not a user decline',
      () async {
        final fixture = await _fixture();
        fixture.respond([('read', _valid)]);
        final run = fixture.send();
        final prompt = await fixture.pending();
        if (closeService) {
          fixture.permissions.close();
        } else {
          fixture.permissions.clearSession(_session);
        }
        await run;
        expect(
          fixture.permissions.reply(prompt.id, SessionPermissionReply.once),
          isFalse,
        );
        expect(
          fixture.toolErrors['call_0']?['message'],
          closeService
              ? 'Permission service closed'
              : 'Session permission scope closed',
        );
        expect(
          fixture.store
              .events(_session)
              .where(
                (event) =>
                    event.kind == SessionEventKind.executionInterrupted &&
                    event.data['reason'] == 'user',
              ),
          isEmpty,
        );
        expect(fixture.reads, isEmpty);
        expect(fixture.server.bodies, hasLength(1));
      },
    );
  }

  // session-step.test.ts:708–721 and runner/llm.ts:105–112,239–253:
  // an old location's declined interaction can settle and continue, rather
  // than recording the user's stop or discarding already settled effects.
  test('replacing the workspace during a permission wait resumes the same execution', () async {
    var priorEffects = 0;
    final successorReads = <Map<String, Object?>>[];
    final fixture = await _fixture(
      peer: (_) {
        priorEffects++;
        return const SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': 'Prior tool completed once'},
          ],
        );
      },
    );
    final oldPermissions = fixture.permissions;
    final successorPermissions = _permissions(fixture.store);
    addTearDown(successorPermissions.close);
    const successorSelection = SessionToolSelection(
      'replacement.md',
      start: 2,
      end: 5,
      revision: 2,
    );
    final successor = SessionToolRuntime(
      registry: SessionToolRegistry([
        SessionToolDefinition(
          name: 'read',
          description: 'Successor workspace reader',
          permission: 'read',
          parameters: const {
            'type': 'object',
            'required': ['path', 'start', 'end'],
            'properties': {
              'path': {'type': 'string'},
              'start': {'type': 'integer'},
              'end': {'type': 'integer'},
            },
          },
          execute: (invocation) {
            successorReads.add(invocation.call.recordInput);
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'Successor tool completed'},
              ],
            );
          },
        ),
      ]),
      permissions: successorPermissions,
      accessFor: (action, invocation) {
        expect(action, 'read');
        final input = invocation.call.recordInput;
        final path = input['path'] as String;
        return (
          scope: SessionToolScope.selection(
            canAccess: (candidate) => candidate == successorSelection.path,
            current: () => successorSelection,
          ),
          resources: [path],
          targets: [
            SessionToolFileTarget(
              path,
              start: input['start'] as int,
              end: input['end'] as int,
              revision: successorSelection.revision,
            ),
          ],
          save: [],
        );
      },
    );
    fixture.server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      startOpenCodeResponse(
        response,
        'replacement-${fixture.server.bodies.length}',
      );
      switch (fixture.server.bodies.length) {
        case 1:
          writeOpenCodeResponseCall(
            response,
            index: 0,
            callId: 'prior_effect',
            name: 'grep',
            arguments: '{}',
            completed: true,
          );
          writeOpenCodeResponseCall(
            response,
            index: 1,
            callId: 'stale_read',
            name: 'read',
            arguments: _valid,
            completed: true,
          );
        case 2:
          writeOpenCodeResponseCall(
            response,
            index: 0,
            callId: 'successor_read',
            name: 'read',
            arguments: '{"path":"replacement.md","start":2,"end":5}',
            completed: true,
          );
        default:
          finishOpenCodeResponse(response, 'Replacement completed');
          return;
      }
      writeOpenCodeResponseFrame(response, {'type': 'response.completed'});
    };

    final run = fixture.send();
    final stale = await fixture.pending();
    expect(stale.request.callId, 'stale_read');
    await _until(
      () => fixture.store
          .events(_session)
          .any(
            (event) =>
                event.kind == SessionEventKind.toolSuccess &&
                event.data['id'] == 'prior_effect',
          ),
    );
    expect(priorEffects, 1);
    expect(fixture.reads, isEmpty);
    final claim = fixture.store.executionSummary(_session).claimedMs;
    expect(claim, isNotNull);

    // Publish the successor service before releasing the stale permission waiter.
    fixture.runtime = successor;
    oldPermissions.close(reloading: true);
    expect(
      oldPermissions.reply(stale.id, SessionPermissionReply.once),
      isFalse,
    );
    expect(oldPermissions.pending(_session), isEmpty);
    await _until(
      () =>
          successorPermissions.pending(_session).isNotEmpty ||
          !fixture.coordinator.isActive(_session),
    );
    expect(
      successorPermissions.pending(_session),
      hasLength(1),
      reason: 'The next model step must reach the replacement broker without a new prompt.',
    );
    final pending = successorPermissions.pending(_session).single;
    expect(pending.request.callId, 'successor_read');
    final target = pending.request.targets.single;
    expect(
      (target.path, target.start, target.end, target.revision),
      ('replacement.md', 2, 5, 2),
    );
    expect(fixture.server.bodies, hasLength(2));
    expect(fixture.store.executionSummary(_session).claimedMs, claim);
    expect(successorReads, isEmpty);
    expect(fixture.reads, isEmpty);

    final handoff = fixture.server.bodies[1];
    final tools = (handoff['tools'] as List).whereType<Map>();
    expect(tools.single['description'], 'Successor workspace reader');
    final replayed = _toolOutputs(handoff);
    expect(replayed.keys, unorderedEquals(['prior_effect', 'stale_read']));
    expect(replayed['prior_effect'], 'Prior tool completed once');
    expect(
      jsonDecode(replayed['stale_read']! as String),
      containsPair('type', 'aborted'),
    );
    expect(
      fixture.store
          .events(_session)
          .where(
            (event) =>
                event.kind == SessionEventKind.executionFailed ||
                event.kind == SessionEventKind.executionInterrupted,
          ),
      isEmpty,
    );

    expect(
      successorPermissions.reply(pending.id, SessionPermissionReply.once),
      isTrue,
    );
    await run;
    expect(fixture.server.bodies, hasLength(3));
    expect(
      _toolOutputs(fixture.server.bodies.last)['successor_read'],
      'Successor tool completed',
    );
    expect(priorEffects, 1);
    expect(fixture.reads, isEmpty);
    expect(successorReads, [
      {'path': 'replacement.md', 'start': 2, 'end': 5},
    ]);

    final reopened = await fixture.reopen();
    final events = reopened.events(_session);
    expect(
      events.where((event) => event.kind == SessionEventKind.inboxEnqueued),
      hasLength(1),
    );
    const lifecycle = {
      SessionEventKind.executionStarted,
      SessionEventKind.executionSucceeded,
      SessionEventKind.executionFailed,
      SessionEventKind.executionInterrupted,
    };
    expect(
      events
          .where((event) => lifecycle.contains(event.kind))
          .map((event) => event.kind),
      [SessionEventKind.executionStarted, SessionEventKind.executionSucceeded],
    );
    expect(
      events
          .where((event) => event.kind == SessionEventKind.toolSuccess)
          .map((event) => event.data['id']),
      ['prior_effect', 'successor_read'],
    );
    final aborted = events.singleWhere(
      (event) => event.kind == SessionEventKind.toolFailed,
    );
    expect(aborted.data, containsPair('id', 'stale_read'));
    expect(aborted.data['error'], containsPair('type', 'aborted'));
    expect(
      reopened.executionSummary(_session).outcome,
      SessionExecutionOutcome.succeeded,
    );
    expect(reopened.executionSummary(_session).claimedMs, isNull);
  });

  // step.ts:408–424. Approval lets one old waiter reach its live grant
  // check; the other carries the recorded decline. A reload beats that
  // internal decline on a clean provider exit, but not an actual stream
  // failure or a coordinator stop.
  for (final (approvedIndex, exit) in [
    (0, 'clean'),
    (1, 'clean'),
    (0, 'eof'),
    (0, 'interrupted'),
  ]) {
    test(
      'mixed permission reload keeps exit priority (approve $approvedIndex, $exit)',
      () async {
        final fixture = await _fixture();
        final providerDone = Completer<void>();
        addTearDown(() {
          if (!providerDone.isCompleted) providerDone.complete();
        });
        fixture.server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          startOpenCodeResponse(response, 'mixed-reload');
          if (fixture.server.bodies.length > 1) {
            finishOpenCodeResponse(
              response,
              'Continued after replacing workspace',
            );
            return;
          }
          for (var i = 0; i < 2; i++) {
            writeOpenCodeResponseCall(
              response,
              index: i,
              name: 'read',
              arguments: _valid,
              completed: true,
            );
          }
          await providerDone.future;
          if (exit == 'clean') {
            writeOpenCodeResponseFrame(response, {
              'type': 'response.completed',
            });
          }
        };

        final run = fixture.send();
        final prompts = await fixture.prompts(2);
        final approved = prompts.singleWhere(
          (prompt) => prompt.request.callId == 'call_$approvedIndex',
        );
        final declined = prompts.singleWhere(
          (prompt) => prompt.request.callId == 'call_${1 - approvedIndex}',
        );
        final old = fixture.permissions;
        // No await between the two decisions and the replacement: the approved
        // old handler cannot dispatch before its permission service closes.
        expect(old.reply(approved.id, SessionPermissionReply.once), isTrue);
        expect(old.reply(declined.id, SessionPermissionReply.reject), isTrue);
        _installToolSuccessor(fixture);
        old.close(reloading: true);
        if (exit == 'interrupted') {
          expect(fixture.coordinator.interrupt(_session), isTrue);
        }
        await Future<void>.delayed(Duration.zero);
        providerDone.complete();
        await run;

        final reopened = await fixture.reopen();
        expect(fixture.reads, isEmpty);
        expect(old.pending(_session), isEmpty);
        final first = _firstStepSettlements(reopened);
        expect(_settlementOrder(first), [
          (SessionEventKind.stepStreamed, null),
          (SessionEventKind.toolFailed, 'call_0'),
          (SessionEventKind.toolFailed, 'call_1'),
          (SessionEventKind.stepFailed, null),
        ]);
        if (exit == 'clean') {
          for (final (index, message) in [
            (approvedIndex, 'Workspace permission service reloaded'),
            (1 - approvedIndex, 'The user declined this tool call'),
          ]) {
            expect(first[index + 1].data['error'], {
              'type': 'aborted',
              'message': message,
            });
          }
          expect(fixture.server.bodies, hasLength(2));
          final next = fixture.server.bodies[1];
          expect(
            (next['tools'] as List).whereType<Map>().single['name'],
            'after_reload',
          );
          final outputs = _toolOutputs(next);
          expect(outputs.keys, unorderedEquals(['call_0', 'call_1']));
          for (final id in outputs.keys) {
            expect(
              jsonDecode(outputs[id]! as String),
              containsPair('type', 'aborted'),
            );
          }
          _expectOnlyExecution(reopened, SessionExecutionOutcome.succeeded);
        } else {
          expect(fixture.server.bodies, hasLength(1));
          if (exit == 'eof') {
            expect(
              first.last.data['error'],
              containsPair('code', 'missing_terminal'),
            );
            _expectOnlyExecution(reopened, SessionExecutionOutcome.failed);
          } else {
            final interrupted = reopened
                .events(_session)
                .singleWhere(
                  (event) =>
                      event.kind == SessionEventKind.executionInterrupted,
                );
            expect(interrupted.data['reason'], 'user');
            _expectOnlyExecution(reopened, SessionExecutionOutcome.interrupted);
          }
        }
      },
    );
  }

  for (final chat in [false, true]) {
    test(
      'reload survives a clean protocol exit with a provider error (Chat: $chat)',
      () async {
        const clippedText =
            'synthetic trailing text after the last confirmed call';
        const unknown = 'synthetic_unknown_finish';
        final providerDone = Completer<void>();
        addTearDown(() {
          if (!providerDone.isCompleted) providerDone.complete();
        });
        var effects = 0;
        final fixture = await _fixture(
          protocol: chat
              ? ModelProtocol.chatCompletions
              : ModelProtocol.responses,
          peer: (_) {
            effects++;
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'Settled before replacement'},
              ],
            );
          },
        );
        final priorId = chat ? 'call-grep-0' : 'prior_effect';
        final staleId = chat ? 'call-read-1' : 'stale_read';
        fixture.server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          if (fixture.server.bodies.length > 1) {
            if (chat) {
              writeChatDelta(response, 'Continued');
              finishChatSse(response);
            } else {
              startOpenCodeResponse(response, 'continued');
              finishOpenCodeResponse(response, 'Continued');
            }
            return;
          }
          if (chat) {
            writeChatTool(response, 0, 'grep', {});
            writeChatTool(response, 1, 'read', {
              'path': 'note.md',
              'start': 7,
              'end': 11,
            });
            // Send a valid choice finish frame, then an orderly HTTP EOF. Do
            // not use [DONE] so EOF, not a sentinel, is the parser's halt.
            writeOpenCodeResponseFrame(response, {
              'choices': [
                {'index': 0, 'delta': {}, 'finish_reason': unknown},
              ],
            });
            return;
          }

          startOpenCodeResponse(response, 'filtered');
          writeOpenCodeResponseCall(
            response,
            index: 0,
            callId: priorId,
            name: 'grep',
            arguments: '{}',
            completed: true,
          );
          writeOpenCodeResponseCall(
            response,
            index: 1,
            callId: staleId,
            name: 'read',
            arguments: _valid,
            completed: true,
          );
          await providerDone.future;
          writeOpenCodeResponseFrame(response, {
            'type': 'response.output_item.done',
            'output_index': 2,
            'item': {
              'type': 'message',
              'id': 'msg_filtered_tail',
              'role': 'assistant',
              'status': 'completed',
              'content': [
                {'type': 'output_text', 'text': clippedText},
              ],
            },
          });
          writeOpenCodeResponseFrame(response, {
            'type': 'response.incomplete',
            'response': {
              'status': 'incomplete',
              'incomplete_details': {'reason': 'content_filter'},
            },
          });
        };

        final run = fixture.send();
        final stale = await fixture.pending();
        expect(stale.request.callId, staleId);
        await _until(
          () => fixture.store
              .events(_session)
              .any(
                (event) =>
                    event.kind == SessionEventKind.toolSuccess &&
                    event.data['id'] == priorId,
              ),
        );
        _installToolSuccessor(fixture);
        fixture.permissions.close(reloading: true);
        expect(
          fixture.permissions.reply(stale.id, SessionPermissionReply.once),
          isFalse,
        );
        await Future<void>.delayed(Duration.zero);
        providerDone.complete();
        await run;

        final reopened = await fixture.reopen();
        final first = _firstStepSettlements(reopened);
        expect(first.last.kind, SessionEventKind.stepFailed);
        expect(
          first.last.data['error'],
          containsPair(
            'type',
            chat ? 'incomplete-stream' : 'provider.content-filter',
          ),
        );
        expect(first.last.data['rawFinish'], chat ? unknown : 'content_filter');
        expect(
          first
              .singleWhere((event) => event.kind == SessionEventKind.toolFailed)
              .data,
          containsPair('id', staleId),
        );
        expect(fixture.server.bodies, hasLength(2));
        final next = fixture.server.bodies[1];
        final outputs = chat
            ? {
                for (final message
                    in (next['messages'] as List).whereType<Map>())
                  if (message['role'] == 'tool')
                    message['tool_call_id']: message['content'],
              }
            : _toolOutputs(next);
        expect(outputs.keys, unorderedEquals([priorId, staleId]));
        expect(outputs[priorId], 'Settled before replacement');
        expect(
          jsonDecode(outputs[staleId]! as String),
          containsPair('type', 'aborted'),
        );
        if (!chat) {
          final oldAssistant = reopened
              .messages(_session)
              .firstWhere(
                (message) =>
                    message.id == first.last.data['assistantMessageID'],
              );
          expect(
            oldAssistant.payload['content'],
            contains(containsPair('text', clippedText)),
          );
          expect(jsonEncode(next), isNot(contains(clippedText)));
        }
        expect(effects, 1);
        expect(fixture.reads, isEmpty);
        _expectOnlyExecution(reopened, SessionExecutionOutcome.succeeded);
      },
    );
  }

  // step.ts:172–174,186–230,361–370. Tool.Error settles in its own
  // fiber. A defect waits for the provider boundary and all sibling exits.
  for (final (defect, afterEof) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'ordinary errors and adapter defects settle differently (defect: $defect, after EOF: $afterEof)',
      () async {
        final active = Completer<void>(), stop = Completer<void>();
        final finishPeer = Completer<void>(), providerDone = Completer<void>();
        final resultProduced = Completer<void>(),
            releaseResult = Completer<void>();
        var effects = 0;
        final fixture = await _fixture(
          peer: (invocation) async {
            final listener = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            invocation.cancellation.registerHardCancel(() async {
              await listener.close();
              stop.complete();
            });
            active.complete();
            await finishPeer.future;
            invocation.cancellation.check();
            await listener.close();
            invocation.cancellation.check();
            effects++;
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'finished'},
              ],
            );
          },
          extra: [
            SessionToolDefinition(
              name: 'bad_result',
              description: 'Test adapter boundary',
              parameters: const {'type': 'object'},
              execute: (_) async {
                await active.future;
                await releaseResult.future;
                resultProduced.complete();
                return defect
                    ? const SessionLocalToolResult(output: (value: 1))
                    : const SessionLocalToolResult(
                        error: {
                          'type': 'tool.execution',
                          'message': 'ordinary error',
                        },
                      );
              },
            ),
          ],
        );
        addTearDown(() {
          if (!finishPeer.isCompleted) finishPeer.complete();
          if (!providerDone.isCompleted) providerDone.complete();
          if (!releaseResult.isCompleted) releaseResult.complete();
        });
        fixture.respond([
          ('grep', '{}'),
          ('bad_result', '{}'),
        ], beforeFinish: providerDone.future);
        final run = fixture.send();
        await active.future.timeout(const Duration(seconds: 4));
        late final List<(SessionEventKind, Object?)> beforeEof;
        late final bool stoppedBeforeEof;
        if (afterEof) {
          beforeEof = _settlementOrder(_firstStepSettlements(fixture.store))
              .toList();
          stoppedBeforeEof = stop.isCompleted;
          providerDone.complete();
          await _until(
            () => _firstStepSettlements(fixture.store)
                .any((event) => event.kind == SessionEventKind.stepStreamed),
          );
          expect(_settlementOrder(_firstStepSettlements(fixture.store)), [
            (SessionEventKind.stepStreamed, null),
          ]);
        }
        releaseResult.complete();
        await resultProduced.future.timeout(const Duration(seconds: 4));
        await Future<void>.delayed(Duration.zero);
        if (!defect) {
          await _until(() => fixture.toolErrors.containsKey('call_1'));
          finishPeer.complete();
          await _until(
            () =>
                _firstStepSettlements(fixture.store)
                    .any((event) => event.kind == SessionEventKind.toolSuccess),
          );
        }
        if (!afterEof) {
          beforeEof = _settlementOrder(_firstStepSettlements(fixture.store))
              .toList();
          stoppedBeforeEof = stop.isCompleted;
          providerDone.complete();
        }

        if (defect) await stop.future.timeout(const Duration(seconds: 4));
        await run;
        final reopened = await fixture.reopen();
        final settled = _firstStepSettlements(reopened);
        expect(stoppedBeforeEof, isFalse);
        if (defect) {
          expect(_settlementOrder(settled), [
            (SessionEventKind.stepStreamed, null),
            (SessionEventKind.toolFailed, 'call_0'),
            (SessionEventKind.toolFailed, 'call_1'),
            (SessionEventKind.stepFailed, null),
          ]);
          expect(
            settled
                .where((event) => event.kind == SessionEventKind.toolFailed)
                .map((event) => (event.data['error'] as Map)['type']),
            ['aborted', 'aborted'],
          );
          expect((settled.last.data['error'] as Map)['type'], 'aborted');
          expect(beforeEof, isEmpty);
          expect(fixture.server.bodies, hasLength(1));
          expect(effects, 0);
        } else {
          expect(_settlementOrder(settled), [
            (SessionEventKind.toolFailed, 'call_1'),
            (SessionEventKind.toolSuccess, 'call_0'),
            (SessionEventKind.stepStreamed, null),
            (SessionEventKind.stepEnded, null),
          ]);
          expect(settled.first.data['error'], {
            'type': 'tool.execution',
            'message': 'ordinary error',
          });
          expect(beforeEof, _settlementOrder(settled).take(2));
          expect(fixture.server.bodies, hasLength(2));
          expect(effects, 1);
          expect(stop.isCompleted, isFalse);
        }
        expect(
          reopened.executionSummary(_session).outcome,
          defect
              ? SessionExecutionOutcome.failed
              : SessionExecutionOutcome.succeeded,
        );
      },
    );
  }

  for (final normalFirst in [false, true]) {
    test(
      'an open provider stream keeps parallel tools live (normal first: $normalFirst)',
      () async {
        final normalStarted = Completer<void>(), halted = Completer<void>();
        final finishNormal = Completer<void>(),
            closeProvider = Completer<void>(),
            resultProduced = Completer<void>();
        var effects = 0;
        final fixture = await _fixture(
          peer: (invocation) async {
            final resource = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            invocation.cancellation.registerHardCancel(() async {
              await resource.close();
              halted.complete();
            });
            normalStarted.complete();
            await finishNormal.future;
            invocation.cancellation.check();
            await resource.close();
            invocation.cancellation.check();
            effects++;
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'normal before EOF'},
              ],
            );
          },
          extra: [
            SessionToolDefinition(
              name: 'bad_result',
              description: 'Test contract failure during streaming',
              parameters: const {'type': 'object'},
              execute: (_) {
                resultProduced.complete();
                return const SessionLocalToolResult(output: (value: 1));
              },
            ),
          ],
        );
        addTearDown(() {
          if (!finishNormal.isCompleted) finishNormal.complete();
          if (!closeProvider.isCompleted) closeProvider.complete();
        });
        final normalIndex = normalFirst ? 0 : 1;
        final defectIndex = 1 - normalIndex;
        fixture.server.handler = (request) async {
          final response = request.response;
          startModelSse(response);
          startOpenCodeResponse(response, 'defect-open');
          if (fixture.server.bodies.length > 1) {
            finishOpenCodeResponse(response, 'Recovered');
            return;
          }
          void sendNormal() => writeOpenCodeResponseCall(
            response,
            index: normalIndex,
            name: 'grep',
            arguments: '{}',
            completed: true,
          );
          if (normalFirst) {
            sendNormal();
            await normalStarted.future;
          }
          writeOpenCodeResponseCall(
            response,
            index: defectIndex,
            name: 'bad_result',
            arguments: '{}',
            completed: true,
          );
          if (!normalFirst) {
            // Let the typed contract violation reach the runtime before the
            // delayed sibling's call arrives, without expecting durable failure.
            await resultProduced.future;
            await Future<void>.delayed(Duration.zero);
            sendNormal();
          }
          await closeProvider.future;
          writeOpenCodeResponseFrame(response, {'type': 'response.completed'});
        };
        final run = fixture.send();
        await normalStarted.future.timeout(const Duration(seconds: 4));
        await resultProduced.future.timeout(const Duration(seconds: 4));
        await Future<void>.delayed(Duration.zero);
        finishNormal.complete();
        late final List<SessionEvent> beforeEof;
        try {
          await _until(
            () =>
                halted.isCompleted ||
                fixture.store
                    .events(_session)
                    .any(
                      (event) =>
                          event.kind == SessionEventKind.toolSuccess &&
                          event.data['id'] == 'call_$normalIndex',
                    ),
          );
          expect(halted.isCompleted, isFalse);
          expect(effects, 1);
          expect(fixture.server.bodies, hasLength(1));
          beforeEof = _firstStepSettlements(fixture.store);
        } finally {
          closeProvider.complete();
        }
        await run;
        expect(fixture.server.bodies, hasLength(2));
        final reopened = await fixture.reopen();
        final settled = _firstStepSettlements(reopened);
        expect(_settlementOrder(settled), [
          (SessionEventKind.toolSuccess, 'call_$normalIndex'),
          (SessionEventKind.stepStreamed, null),
          (SessionEventKind.toolFailed, 'call_$defectIndex'),
          (SessionEventKind.stepEnded, null),
        ]);
        expect(_settlementOrder(beforeEof), _settlementOrder(settled).take(1));
        expect((settled[2].data['error'] as Map)['type'], 'unknown');
        expect(
          reopened.executionSummary(_session).outcome,
          SessionExecutionOutcome.succeeded,
        );
      },
    );
  }

  test('the Dart minimum integer does not reach a tool over HTTPS', () async {
    final received = <int>[];
    final fixture = await _fixture(
      extra: [
        SessionToolDefinition(
          name: 'number_probe',
          description: 'Synthetic integer decode',
          parameters: const {
            'type': 'object',
            'required': ['value'],
            'properties': {
              'value': {'type': 'integer'},
            },
          },
          execute: (invocation) {
            received.add(invocation.call.recordInput['value'] as int);
            return const SessionLocalToolResult(
              content: [
                {'type': 'text', 'text': 'accepted'},
              ],
            );
          },
        ),
      ],
    );
    fixture.respond([
      ('number_probe', '{"value":-9223372036854775808}'),
      ('number_probe', '{"value":-9007199254740991}'),
      ('number_probe', '{"value":9007199254740991}'),
    ]);
    await fixture.send();
    expect(received, [-9007199254740991, 9007199254740991]);
    expect(
      fixture.toolErrors['call_0']?['message'],
      contains('Expected integer'),
    );
  });
}

void _installToolSuccessor(_Fixture fixture) {
  final permissions = _permissions(fixture.store);
  addTearDown(permissions.close);
  fixture.runtime = SessionToolRuntime(
    registry: SessionToolRegistry([
      SessionToolDefinition(
        name: 'after_reload',
        description: 'Replacement workspace tool',
        parameters: const {'type': 'object'},
        execute: (_) => fail('This fixture expects a text-only continuation'),
      ),
    ]),
    permissions: permissions,
    accessFor: (_, _) => fail('Unscoped fixture must not ask'),
  );
}

void _expectOnlyExecution(
  OpenCodeSessionStore store,
  SessionExecutionOutcome outcome,
) {
  final events = store.events(_session);
  expect(
    events.where((event) => event.kind == SessionEventKind.inboxEnqueued),
    hasLength(1),
  );
  const lifecycle = {
    SessionEventKind.executionStarted,
    SessionEventKind.executionSucceeded,
    SessionEventKind.executionFailed,
    SessionEventKind.executionInterrupted,
  };
  expect(
    events
        .where((event) => lifecycle.contains(event.kind))
        .map((event) => event.kind),
    [
      SessionEventKind.executionStarted,
      switch (outcome) {
        SessionExecutionOutcome.succeeded =>
          SessionEventKind.executionSucceeded,
        SessionExecutionOutcome.failed => SessionEventKind.executionFailed,
        SessionExecutionOutcome.interrupted =>
          SessionEventKind.executionInterrupted,
      },
    ],
  );
  expect(store.executionSummary(_session).outcome, outcome);
}

SessionToolPermission _permissions(
  OpenCodeSessionStore store, {
  List<SessionPermissionRule> rules = const [],
  bool? windows,
}) => SessionToolPermission(
  rules: rules,
  windows: windows,
  loadSaved: () => store.savedToolPermissions('fixture'),
  saveRules: (action, resources, allow) =>
      store.setSavedToolPermissions('fixture', action, resources, allow: allow),
);

Future<_Fixture> _fixture({
  SessionToolExecutor? peer,
  bool selectionOnly = true,
  List<SessionPermissionRule> rules = const [],
  bool? windows,
  bool Function(String)? canAccess,
  List<SessionToolDefinition> extra = const [],
  ModelProtocol protocol = ModelProtocol.responses,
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
    protocol: protocol,
  );
  final transport = OpenCodeModelTransport(
    clientFactory: server.client,
    authorize: (_) => (config: config, key: 'test-key'),
  );
  final permissions = _permissions(store, rules: rules, windows: windows);
  addTearDown(permissions.close);
  final reads = <Map<String, Object?>>[];
  late final _Fixture fixture;
  final registry = SessionToolRegistry([
    ...extra,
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
                canAccess: canAccess ?? (_) => true,
                current: () => fixture.selected,
              )
            : SessionToolScope.workspace(
                canAccess: canAccess ?? (path) => path == 'note.md',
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
    select: (id) => fixture.runtime.select(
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
  fixture = _Fixture(
    server,
    store,
    file,
    coordinator,
    permissions,
    reads,
    runtime,
  );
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
    this.runtime,
  );
  final ModelServer server;
  final OpenCodeSessionStore store;
  final File file;
  final SessionRunCoordinator coordinator;
  final SessionToolPermission permissions;
  final List<Map<String, Object?>> reads;
  SessionToolRuntime runtime;
  SessionToolSelection? selected = _selection;

  void respond(List<(String, String)> calls, {Future<void>? beforeFinish}) {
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
      if (beforeFinish != null) await beforeFinish;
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

  Future<SessionToolPermissionPrompt> pending() async =>
      (await prompts(1)).single;

  Future<List<SessionToolPermissionPrompt>> prompts(int count) async {
    await _until(() => permissions.pending(_session).length >= count);
    return permissions.pending(_session);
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

  Map<String, Map> get toolErrors => {
    for (final event in store.events(_session))
      if (event.kind == SessionEventKind.toolFailed)
        event.data['id'] as String: event.data['error'] as Map,
  };

  Iterable<Object?> get tools => (server.bodies.first['tools'] as List)
      .whereType<Map>()
      .map((tool) => tool['name']);
}

Map<Object?, Object?> _toolOutputs(Map<String, dynamic> body) => {
  for (final item in (body['input'] as List).whereType<Map>())
    if (item['type'] == 'function_call_output') item['call_id']: item['output'],
};

List<SessionEvent> _firstStepSettlements(OpenCodeSessionStore store) {
  final events = store.events(_session);
  final assistant = events
      .firstWhere((event) => event.kind == SessionEventKind.stepStarted)
      .data['assistantMessageID'];
  const terminals = {
    SessionEventKind.toolFailed,
    SessionEventKind.toolSuccess,
    SessionEventKind.stepStreamed,
    SessionEventKind.stepEnded,
    SessionEventKind.stepFailed,
  };
  return events
      .where(
        (event) =>
            event.data['assistantMessageID'] == assistant &&
            terminals.contains(event.kind),
      )
      .toList();
}

Iterable<(SessionEventKind, Object?)> _settlementOrder(
  List<SessionEvent> events,
) => events.map((event) => (event.kind, event.data['id']));

Future<void> _until(bool Function() predicate) async {
  final watch = Stopwatch()..start();
  while (!predicate()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('Expected staged tool state was not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
