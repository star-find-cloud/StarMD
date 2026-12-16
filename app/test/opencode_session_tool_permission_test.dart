import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart' show AiSelection;
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';

bool _withinWorkspace(String path) => path.startsWith('notes/');

const _workspace = SessionToolScope.workspace(canAccess: _withinWorkspace);

SessionToolPermissionRequest _read(
  String path, {
  String session = 'session',
  String message = 'message',
  String call = 'call',
  List<String> save = const [],
  SessionToolScope scope = _workspace,
  SessionToolFileTarget? target,
}) => SessionToolPermissionRequest(
  sessionId: session,
  messageId: message,
  callId: call,
  action: 'read',
  resources: [path],
  scope: scope,
  targets: [target ?? SessionToolFileTarget(path)],
  save: save,
);

class _ToolStop {
  final _stopped = Completer<void>();
  int listeners = 0;

  void stop() => _stopped.complete();

  void check() {
    if (_stopped.isCompleted) {
      throw const SessionRunInterrupted(SessionInterruptionReason.user);
    }
  }

  Future<void> signal() {
    listeners++;
    return _stopped.future;
  }

  Future<SessionToolPermissionGrant> call(
    SessionToolPermission permission,
    SessionToolPermissionRequest request,
  ) => permission.authorize(request, whenCancelled: signal, check: check);
}

Matcher _failure(SessionPermissionFailureKind kind, [String? feedback]) =>
    isA<SessionToolPermissionFailure>()
        .having((error) => error.kind, 'kind', kind)
        .having((error) => error.message, 'message', feedback ?? isNotEmpty);

void main() {
  test('Windows drive and UNC resources ignore case even against an explicit sensitive host', () {
    final service = SessionToolPermission(
      caseInsensitive: false,
      rules: const [
        SessionPermissionRule(
          'read',
          'C:/Notes/*',
          SessionPermissionEffect.deny,
        ),
        SessionPermissionRule(
          'read',
          '//ROOT/Share/*',
          SessionPermissionEffect.deny,
        ),
        SessionPermissionRule(
          'read',
          'local:C:/Notes/*',
          SessionPermissionEffect.deny,
        ),
        SessionPermissionRule(
          'read',
          'win:C:/Notes/*',
          SessionPermissionEffect.deny,
        ),
        SessionPermissionRule(
          'read',
          'wrk_abc:C:/Notes/*',
          SessionPermissionEffect.deny,
        ),
      ],
    );
    for (final resource in [
      'c:/notes/file.md',
      r'\\ROOT\share\file.md',
      'local:c:/notes/file.md',
      'win:c:/notes/file.md',
      'wrk_abc:c:/notes/file.md',
    ]) {
      // Real StarMD paths are resolved separately; these strings exercise
      // upstream's policy resource language without exposing a host path.
      expect(
        service.evaluate(
          SessionToolPermissionRequest(
            sessionId: 'session',
            messageId: 'message',
            callId: 'call',
            action: 'read',
            resources: [resource],
            scope: _workspace,
            targets: const [SessionToolFileTarget('notes/policy-fixture.md')],
          ),
        ),
        SessionPermissionEffect.deny,
        reason: resource,
      );
    }
  });

  test('artifact_publish requires an exact named allow', () {
    final request = SessionToolPermissionRequest(
      sessionId: 'session',
      messageId: 'message',
      callId: 'call',
      action: 'artifact_publish',
      resources: ['console:owner'],
      scope: _workspace,
    );
    final service = SessionToolPermission(
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
        SessionPermissionRule(
          'artifact_*',
          'console:*',
          SessionPermissionEffect.allow,
        ),
      ],
    );
    expect(service.evaluate(request), SessionPermissionEffect.ask);
    service.setSessionRules('session', const [
      SessionPermissionRule(
        'artifact_publish',
        'console:*',
        SessionPermissionEffect.allow,
      ),
    ]);
    expect(service.evaluate(request), SessionPermissionEffect.allow);
    service.setSessionRules('session', const [
      SessionPermissionRule(
        'artifact_*',
        'console:*',
        SessionPermissionEffect.deny,
      ),
    ]);
    expect(service.evaluate(request), SessionPermissionEffect.deny);
  });

  test('published bare decline survives a subsequent stop before either waiter resumes', () async {
    final service = SessionToolPermission();
    final firstStop = _ToolStop();
    final secondStop = _ToolStop();
    final first = firstStop(service, _read('notes/a.md', call: 'origin'));
    final second = secondStop(service, _read('notes/b.md', call: 'peer'));
    final completed = <String>[];
    final observed = Future.wait([
      expectLater(
        first,
        throwsA(_failure(SessionPermissionFailureKind.declined)),
      ).then((_) => completed.add('origin')),
      expectLater(
        second,
        throwsA(_failure(SessionPermissionFailureKind.declined)),
      ).then((_) => completed.add('peer')),
    ]);
    expect(
      service.reply(
        service
            .pending('session')
            .singleWhere((prompt) => prompt.request.callId == 'peer')
            .id,
        SessionPermissionReply.reject,
      ),
      isTrue,
    );
    firstStop.stop();
    secondStop.stop();
    await observed;
    expect(completed, ['peer', 'origin']);
    expect(service.pending('session'), isEmpty);
  });

  for (final reopenSession in [false, true]) {
    test(
      'lifecycle shutdown never acts as user decline (session clear: $reopenSession)',
      () async {
        final service = SessionToolPermission();
        final waiting = _ToolStop()(service, _read('notes/a.md'));
        final observed = expectLater(
          waiting,
          throwsA(
            _failure(
              SessionPermissionFailureKind.closed,
              reopenSession
                  ? 'Session permission scope closed'
                  : 'Permission service closed',
            ),
          ),
        );
        if (reopenSession) {
          service.clearSession('session');
        } else {
          service.close();
        }
        await observed;
        expect(service.pending('session'), isEmpty);
      },
    );
  }
  test('replacing the workspace service invalidates its waits, receipts and stale approvals', () async {
    var writes = 0;
    SessionToolPermission workspaceConnection() => SessionToolPermission(
      loadSaved: () => const [],
      saveRules: (_, _, _) => writes++,
    );
    final previous = workspaceConnection();
    final stop = _ToolStop();
    final receiving = stop(previous, _read('notes/issued.md', call: 'issued'));
    previous.reply(
      previous.pending('session').single.id,
      SessionPermissionReply.once,
    );
    final issued = await receiving;
    expect(issued.checkBeforeDispatch, returnsNormally);
    final pending = _read(
      'notes/waiting.md',
      call: 'waiting',
      save: ['notes/waiting.md'],
    );
    final waiting = stop(previous, pending);
    final failed = _failure(
      SessionPermissionFailureKind.reloaded,
      'Workspace permission service reloaded',
    );
    final observed = expectLater(waiting, throwsA(failed));
    final expired = previous.pending('session').single;

    // Owner installs the successor in the runner before replacing the service.
    final successor = workspaceConnection();
    previous.close(reloading: true);
    previous.close();

    await observed;
    expect(issued.checkBeforeDispatch, throwsA(failed));
    await expectLater(stop(previous, pending), throwsA(failed));
    expect(previous.pending('session'), isEmpty);
    expect(previous.evaluate(pending), SessionPermissionEffect.deny);
    expect(previous.reply(expired.id, SessionPermissionReply.always), isFalse);
    expect(successor.evaluate(pending), SessionPermissionEffect.ask);
    final fresh = stop(successor, pending);
    expect(successor.reply(expired.id, SessionPermissionReply.always), isFalse);
    expect(writes, isZero);
    final current = successor.pending('session').single;
    successor.reply(current.id, SessionPermissionReply.once);
    expect((await fresh).checkBeforeDispatch, returnsNormally);
    expect(writes, isZero);
  });

  test('plain close stays closed when called again as a reload', () async {
    final service = SessionToolPermission();
    final request = _read('notes/waiting.md');
    final stop = _ToolStop();
    final waiting = stop(service, request);
    final closed = _failure(
      SessionPermissionFailureKind.closed,
      'Permission service closed',
    );
    final observed = expectLater(waiting, throwsA(closed));
    service.close();
    service.close(reloading: true);
    await observed;
    await expectLater(stop(service, request), throwsA(closed));
  });

  test('Windows action and non-file resource matching follows the host not the file override', () {
    final request = SessionToolPermissionRequest(
      sessionId: 'session',
      messageId: 'message',
      callId: 'call',
      action: 'lookup',
      resources: ['PUBLIC/NOTE'],
      scope: _workspace,
    );
    const rule = SessionPermissionRule(
      'LOOKUP',
      'public/*',
      SessionPermissionEffect.deny,
    );
    final windows = SessionToolPermission(
      windows: true,
      caseInsensitive: false,
      rules: [rule],
    );
    final linux = SessionToolPermission(
      windows: false,
      caseInsensitive: true,
      rules: [rule],
    );
    expect(windows.evaluate(request), SessionPermissionEffect.deny);
    expect(linux.evaluate(request), SessionPermissionEffect.ask);

    const broad = SessionPermissionRule(
      'LOOKUP',
      '*',
      SessionPermissionEffect.deny,
    );
    windows.setSessionRules('session', const [broad]);
    linux.setSessionRules('session', const [broad]);
    expect(windows.actionDisabled('session', 'lookup'), isTrue);
    expect(linux.actionDisabled('session', 'lookup'), isFalse);

    final saved = SessionToolPermission(
      windows: true,
      caseInsensitive: false,
      loadSaved: () => [('LOOKUP', 'public/*')],
      saveRules: (_, _, _) {},
    );
    expect(saved.evaluate(request), SessionPermissionEffect.allow);
  });

  test('explicit local file override and POSIX workspace paths stay distinct on Windows', () {
    SessionToolPermissionRequest request(String resource) =>
        SessionToolPermissionRequest(
          sessionId: 'session',
          messageId: 'message',
          callId: 'call',
          action: 'read',
          resources: [resource],
          scope: _workspace,
          targets: const [SessionToolFileTarget('notes/policy-fixture.md')],
        );
    const rules = [
      SessionPermissionRule(
        'READ',
        'docs/private/*',
        SessionPermissionEffect.deny,
      ),
      SessionPermissionRule(
        'read',
        'wrk_abc:/docs/private/*',
        SessionPermissionEffect.deny,
      ),
    ];
    final defaults = SessionToolPermission(windows: true, rules: rules);
    final sensitive = SessionToolPermission(
      windows: true,
      caseInsensitive: false,
      rules: rules,
    );
    expect(
      defaults.evaluate(request('docs/PRIVATE/a.md')),
      SessionPermissionEffect.deny,
    );
    expect(
      sensitive.evaluate(request('docs/PRIVATE/a.md')),
      SessionPermissionEffect.ask,
    );
    expect(
      defaults.evaluate(request('wrk_abc:/docs/private/a.md')),
      SessionPermissionEffect.deny,
    );
    expect(
      defaults.evaluate(request('wrk_abc:/docs/PRIVATE/a.md')),
      SessionPermissionEffect.ask,
    );
  });

  test(
    'a dispatch grant rechecks the editor, including the gap after allow once',
    () async {
      final service = SessionToolPermission();
      const path = 'notes/edited.md';
      SessionToolSelection? selected = const SessionToolSelection(
        path,
        start: 4,
        end: 9,
        revision: 7,
      );
      final scope = SessionToolScope.selection(
        canAccess: _withinWorkspace,
        current: () => selected,
      );
      final operation = _ToolStop();
      final waiting = operation(
        service,
        _read(
          path,
          scope: scope,
          target: const SessionToolFileTarget(
            path,
            start: 4,
            end: 8,
            revision: 7,
          ),
        ),
      );
      final id = service.pending('session').single.id;
      service.reply(id, SessionPermissionReply.once);
      final grant = await waiting;
      expect(grant.checkBeforeDispatch, returnsNormally);
      expect(service.pending('session'), isEmpty);
      selected = const SessionToolSelection(
        path,
        start: 4,
        end: 9,
        revision: 8,
      );
      expect(
        grant.checkBeforeDispatch,
        throwsA(_failure(SessionPermissionFailureKind.blocked)),
      );
      selected = null;
      expect(
        grant.checkBeforeDispatch,
        throwsA(_failure(SessionPermissionFailureKind.blocked)),
      );
    },
  );

  test('once survives ask without prompting, but fresh deny, stop and session clear invalidate grants', () async {
    const path = 'notes/a.md';
    final service = SessionToolPermission();
    final operation = _ToolStop();
    final request = _read(path);
    final waiting = operation(service, request);
    service.reply(
      service.pending('session').single.id,
      SessionPermissionReply.once,
    );
    final grant = await waiting;
    expect(service.evaluate(request), SessionPermissionEffect.ask);
    expect(grant.checkBeforeDispatch, returnsNormally);
    expect(service.pending('session'), isEmpty);
    service.setSessionRules('session', const [
      SessionPermissionRule('read', '*', SessionPermissionEffect.deny),
    ]);
    expect(
      grant.checkBeforeDispatch,
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    service.setSessionRules('session', const [
      SessionPermissionRule('read', '*', SessionPermissionEffect.allow),
    ]);
    final stillLive = await operation(service, request);
    final secondStop = _ToolStop();
    final other = await secondStop(service, request);
    secondStop.stop();
    expect(other.checkBeforeDispatch, throwsA(isA<SessionRunInterrupted>()));
    service.clearSession('session');
    expect(
      grant.checkBeforeDispatch,
      throwsA(_failure(SessionPermissionFailureKind.closed)),
    );
    expect(
      stillLive.checkBeforeDispatch,
      throwsA(_failure(SessionPermissionFailureKind.closed)),
    );
    service.setSessionRules('session', const [
      SessionPermissionRule('read', '*', SessionPermissionEffect.allow),
    ]);
    final fresh = await operation(service, request);
    expect(fresh.checkBeforeDispatch, returnsNormally);
    service.close();
    expect(
      fresh.checkBeforeDispatch,
      throwsA(_failure(SessionPermissionFailureKind.closed)),
    );
  });

  test('both selected and secondary saved grants fail after another workspace connection revokes', () async {
    const path = 'notes/a.md';
    final rules = <(String, String)>{};
    SessionToolPermission connection() => SessionToolPermission(
      loadSaved: () => rules,
      saveRules: (action, resources, allow) {
        for (final resource in resources) {
          if (allow) {
            rules.add((action, resource));
          } else {
            rules.remove((action, resource));
          }
        }
      },
    );
    final first = connection();
    final other = connection();
    final operation = _ToolStop();
    final selected = operation(
      first,
      _read(path, call: 'selected', save: [path]),
    );
    final secondary = operation(first, _read(path, call: 'secondary'));
    first.reply(
      first.pending('session').first.id,
      SessionPermissionReply.always,
    );
    final grants = await Future.wait([selected, secondary]);
    for (final grant in grants) {
      expect(grant.checkBeforeDispatch, returnsNormally);
    }
    expect(other.revoke('read', path), isTrue);
    for (final grant in grants) {
      expect(
        grant.checkBeforeDispatch,
        throwsA(_failure(SessionPermissionFailureKind.blocked)),
      );
    }
    expect(first.pending('session'), isEmpty);
  });

  test('ordered configuration, wildcard and resource deny beat ask', () async {
    const allow = SessionPermissionEffect.allow;
    const ask = SessionPermissionEffect.ask;
    const deny = SessionPermissionEffect.deny;
    final service = SessionToolPermission(
      caseInsensitive: true,
      rules: const [
        SessionPermissionRule('*', '*', allow),
        SessionPermissionRule('read', r'notes\private?.md', deny),
        SessionPermissionRule('read', 'notes/review/*', ask),
      ],
    );
    final public = _read('notes/public.md');
    final secret = _read('notes/PRIVATE1.MD');
    final review = _read('notes/review/a.md');
    expect(service.evaluate(public), allow);
    expect(service.evaluate(secret), deny);
    expect(service.evaluate(review), ask);
    final targets = [public, secret, review];
    expect(
      service.evaluate(
        SessionToolPermissionRequest(
          sessionId: 'session',
          messageId: 'message',
          callId: 'batch',
          action: 'read',
          resources: targets.expand((target) => target.resources).toList(),
          scope: _workspace,
          targets: targets.expand((target) => target.targets).toList(),
        ),
      ),
      deny,
    );
    service.setSessionRules('session', const [
      SessionPermissionRule('read', 'notes/private1.md', ask),
    ]);
    expect(service.evaluate(secret), ask);
    expect(
      service.evaluate(_read('notes/PRIVATE1.MD', session: 'other')),
      deny,
    );

    final operation = _ToolStop();
    await operation(service, public);
    await expectLater(
      operation(service, _read('outside/public.md')),
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    expect(service.pending('session'), isEmpty);
    // Only an actual permission wait opts a tool into cooperative stop.
    expect(operation.listeners, isZero);
  });

  test(
    'definition filtering needs a deny covering every possible resource',
    () {
      const deny = SessionPermissionEffect.deny;
      const ask = SessionPermissionEffect.ask;
      final service = SessionToolPermission(
        rules: const [
          SessionPermissionRule('read', 'notes/private/*', deny),
          SessionPermissionRule('edit', '*', deny),
          SessionPermissionRule('edit', 'notes/secret/*', deny),
        ],
      );
      expect(service.actionDisabled('session', 'read'), isFalse);
      expect(service.actionDisabled('session', 'edit'), isTrue);
      service.setSessionRules('session', const [
        SessionPermissionRule('edit', 'notes/example.md', ask),
      ]);
      expect(service.actionDisabled('session', 'edit'), isFalse);
      expect(service.actionDisabled('other', 'edit'), isTrue);
    },
  );

  test(
    'physical reads require actual targets and a matching policy resource',
    () async {
      final service = SessionToolPermission(
        rules: const [
          SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
        ],
      );
      for (final (resources, targets) in [
        (['notes/a.md'], <SessionToolFileTarget>[]),
        (<String>[], [const SessionToolFileTarget('notes/a.md')]),
      ]) {
        final request = SessionToolPermissionRequest(
          sessionId: 'session',
          messageId: 'message',
          callId: 'read',
          action: 'read',
          resources: resources,
          scope: _workspace,
          targets: targets,
        );
        expect(service.evaluate(request), SessionPermissionEffect.deny);
        await expectLater(
          _ToolStop()(service, request),
          throwsA(_failure(SessionPermissionFailureKind.blocked)),
        );
      }
    },
  );

  test('allow once leaves the next lookup unapproved', () async {
    final service = SessionToolPermission();
    final operation = _ToolStop();
    final request = _read('notes/plan.md');
    final first = operation(service, request);
    final prompt = service.pending('session').single;
    expect(prompt.request.callId, 'call');
    expect(prompt.canSave, isFalse);
    expect(operation.listeners, 1);
    expect(service.reply(prompt.id, SessionPermissionReply.once), isTrue);
    await first;
    expect(service.pending('session'), isEmpty);
    expect(service.evaluate(request), SessionPermissionEffect.ask);
  });

  test('allow always settles related asks but not policy denies; revoke removes fallback', () async {
    final service = SessionToolPermission();
    final operation = _ToolStop();
    final seed = _read('notes/design/plan.md', save: ['notes/design/*']);
    final related = _read('notes/design/map.md', session: 'other');
    final unrelated = _read('notes/other/plan.md');
    service.setSessionRules('guarded', const [
      SessionPermissionRule(
        'read',
        'notes/design/*',
        SessionPermissionEffect.deny,
      ),
    ]);
    final first = operation(service, seed);
    final second = operation(service, related);
    final unrelatedWait = operation(service, unrelated);
    final prompt = service.pending('session').first;
    expect(prompt.canSave, isTrue);
    expect(service.reply(prompt.id, SessionPermissionReply.always), isTrue);
    await Future.wait([first, second]);
    expect(service.pending('other'), isEmpty);
    expect(service.pending('session').single.request, same(unrelated));
    await expectLater(
      operation(service, _read('notes/design/plan.md', session: 'guarded')),
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    expect(service.evaluate(seed), SessionPermissionEffect.allow);
    expect(service.revoke('read', 'notes/design/*'), isTrue);
    expect(service.evaluate(seed), SessionPermissionEffect.ask);
    expect(service.revoke('read', 'notes/design/*'), isFalse);
    final pending = service.pending('session').single;
    service.reply(pending.id, SessionPermissionReply.once);
    await unrelatedWait;
  });

  test(
    'reopen restores only explicit saved workspace grants and honors revoke',
    () async {
      final durable = <(String, String)>{};
      final batches = <List<Object>>[];
      SessionToolPermission reopen() => SessionToolPermission(
        loadSaved: () => durable,
        saveRules: (action, resources, allow) {
          batches.add([action, resources, allow]);
          for (final resource in resources) {
            final rule = (action, resource);
            allow ? durable.add(rule) : durable.remove(rule);
          }
        },
        rules: const [
          SessionPermissionRule(
            'read',
            'notes/shared/private.md',
            SessionPermissionEffect.deny,
          ),
        ],
      );
      final service = reopen();
      final operation = _ToolStop();
      final selected = _read(
        'notes/shared/selected.md',
        save: ['notes/shared/selected.md'],
        scope: SessionToolScope.selection(
          canAccess: _withinWorkspace,
          current: () => const SessionToolSelection(
            'notes/shared/selected.md',
            start: 0,
            end: 2,
            revision: 1,
          ),
        ),
        target: const SessionToolFileTarget(
          'notes/shared/selected.md',
          start: 0,
          end: 2,
          revision: 1,
        ),
      );
      final exact = _read('notes/once.md', save: ['notes/once.md']);
      final saved = _read(
        'notes/shared/a.md',
        save: ['notes/shared/a.md', 'notes/shared/b.md'],
      );
      for (final (request, reply) in [
        (selected, SessionPermissionReply.always),
        (exact, SessionPermissionReply.once),
        (saved, SessionPermissionReply.always),
      ]) {
        final answer = operation(service, request);
        expect(
          service.reply(service.pending('session').single.id, reply),
          isTrue,
        );
        await answer;
      }
      expect(batches, [
        [
          'read',
          ['notes/shared/a.md', 'notes/shared/b.md'],
          true,
        ],
      ]);
      service.close();

      final restarted = reopen();
      for (final path in ['notes/shared/a.md', 'notes/shared/b.md']) {
        expect(restarted.evaluate(_read(path)), SessionPermissionEffect.allow);
      }
      for (final path in [
        'notes/once.md',
        'notes/shared/selected.md',
        'notes/shared/c.md',
      ]) {
        expect(restarted.evaluate(_read(path)), SessionPermissionEffect.ask);
      }
      expect(
        restarted.evaluate(_read('notes/shared/private.md')),
        SessionPermissionEffect.deny,
      );
      expect(restarted.revoke('read', 'notes/shared/a.md'), isTrue);
      expect(batches.last, [
        'read',
        ['notes/shared/a.md'],
        false,
      ]);
      final restartedAgain = reopen();
      expect(restartedAgain.evaluate(saved), SessionPermissionEffect.ask);
      expect(
        restartedAgain.evaluate(_read('notes/shared/b.md')),
        SessionPermissionEffect.allow,
      );
    },
  );

  test('failed durable save does not settle or grant a pending ask', () async {
    var saveCount = 0;
    final service = SessionToolPermission(
      loadSaved: () => const [],
      saveRules: (_, _, _) {
        saveCount++;
        throw StateError('private workspace store unavailable');
      },
    );
    final request = _read('notes/a.md', save: ['notes/a.md']);
    final waiting = _ToolStop()(service, request);
    final id = service.pending('session').single.id;
    expect(
      () => service.reply(id, SessionPermissionReply.always),
      throwsStateError,
    );
    expect(saveCount, 1);
    expect(service.pending('session').single.id, id);
    expect(service.evaluate(request), SessionPermissionEffect.ask);
    expect(service.reply(id, SessionPermissionReply.once), isTrue);
    await waiting;
    expect(service.evaluate(request), SessionPermissionEffect.ask);
  });

  for (final feedback in [null, 'Use the selected excerpt only.']) {
    test(
      'reject settles only asks in the same session and message (feedback: $feedback)',
      () async {
        final service = SessionToolPermission();
        final operation = _ToolStop();
        final calls = [
          operation(service, _read('notes/a.md', call: 'first')),
          operation(service, _read('notes/b.md', call: 'same-message')),
          operation(
            service,
            _read('notes/c.md', call: 'different-message', message: 'future'),
          ),
          operation(
            service,
            _read('notes/d.md', call: 'different-session', session: 'other'),
          ),
        ];
        final reason = feedback == null
            ? SessionPermissionFailureKind.declined
            : SessionPermissionFailureKind.corrected;
        final rejections = [
          expectLater(calls[0], throwsA(_failure(reason, feedback))),
          expectLater(calls[1], throwsA(_failure(reason, feedback))),
        ];
        final first = service.pending('session').first;
        expect(
          service.reply(
            first.id,
            SessionPermissionReply.reject,
            feedback: feedback,
          ),
          isTrue,
        );
        await Future.wait(rejections);
        final remaining = service.pending('session').single;
        expect(remaining.request.messageId, 'future');
        final other = service.pending('other').single;
        service.reply(remaining.id, SessionPermissionReply.once);
        service.reply(other.id, SessionPermissionReply.once);
        await Future.wait(calls.skip(2));
      },
    );
  }

  test('selection grant applies to exact UTF-16 bounds and never broadens the path', () async {
    final service = SessionToolPermission(
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
      ],
    );
    const path = 'notes/a.md';
    const text = 'a 😀 bc d';
    // The emoji occupies two UTF-16 code units. The attached editor range is
    // [2, 7), bounded by the space after a and the space before d.
    final editor = AiSelection(2, 7, 4, text);
    SessionToolSelection? selection = SessionToolSelection(
      path,
      start: editor.start,
      end: editor.end,
      revision: editor.revision,
    );
    var canAccess = true;
    final scope = SessionToolScope.selection(
      canAccess: (path) => canAccess && _withinWorkspace(path),
      current: () => selection,
    );
    SessionToolPermissionRequest access(SessionToolFileTarget target) =>
        _read(target.path, scope: scope, target: target);
    final operation = _ToolStop();
    const inside = SessionToolFileTarget(path, start: 2, end: 7, revision: 4);
    await operation(service, access(inside));
    await operation(
      service,
      access(const SessionToolFileTarget(path, start: 2, end: 2, revision: 4)),
    );
    for (final target in const [
      SessionToolFileTarget(path), // not granted the whole file
      SessionToolFileTarget('notes/sibling.md', start: 2, end: 7, revision: 4),
      SessionToolFileTarget(path, start: 1, end: 7, revision: 4),
      SessionToolFileTarget(path, start: 2, end: 8, revision: 4),
      SessionToolFileTarget(path, start: 7, end: 7, revision: 4),
      SessionToolFileTarget(path, start: 7, end: 4, revision: 4),
      SessionToolFileTarget(path, start: 2, end: 7, revision: 3),
    ]) {
      await expectLater(
        operation(service, access(target)),
        throwsA(_failure(SessionPermissionFailureKind.blocked)),
      );
    }
    canAccess = false;
    expect(
      () => service.assertScope(access(inside)),
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    canAccess = true;
    selection = null;
    expect(service.evaluate(access(inside)), SessionPermissionEffect.deny);
    expect(service.pending('session'), isEmpty);
  });

  test('real editor edits shift disjoint scopes and expire overlapping pending scopes', () async {
    final service = SessionToolPermission();
    const path = 'notes/edited.md';
    AiSelection? tracked = const AiSelection(2, 8, 4, 'a target z');
    final scope = SessionToolScope.selection(
      canAccess: _withinWorkspace,
      current: () {
        final range = tracked;
        return range == null
            ? null
            : SessionToolSelection(
                path,
                start: range.start,
                end: range.end,
                revision: range.revision,
              );
      },
    );
    tracked = tracked.transformForEdit('long target z', 5);
    expect((tracked?.start, tracked?.end), (5, 11));
    final stale = _read(
      path,
      scope: scope,
      target: const SessionToolFileTarget(path, start: 2, end: 8, revision: 4),
    );
    final current = _read(
      path,
      scope: scope,
      target: const SessionToolFileTarget(path, start: 5, end: 11, revision: 5),
    );
    expect(service.evaluate(stale), SessionPermissionEffect.deny);
    expect(service.evaluate(current), SessionPermissionEffect.ask);
    final pending = _ToolStop()(service, current);
    final failed = expectLater(
      pending,
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    final prompt = service.pending('session').single;
    tracked = tracked!.transformForEdit('long forged z', 6);
    expect(tracked, isNull);
    service.scopeChanged('session');
    expect(service.reply(prompt.id, SessionPermissionReply.once), isFalse);
    await failed;
    expect(service.pending('session'), isEmpty);
  });

  test('selection always cannot save a file rule, and a late approval rechecks scope', () async {
    final service = SessionToolPermission();
    const path = 'notes/plan.md';
    SessionToolSelection? selection = const SessionToolSelection(
      path,
      start: 5,
      end: 11,
      revision: 10,
    );
    final selectionRequest = _read(
      path,
      save: const [path],
      scope: SessionToolScope.selection(
        canAccess: _withinWorkspace,
        current: () => selection,
      ),
      target: const SessionToolFileTarget(
        path,
        start: 5,
        end: 11,
        revision: 10,
      ),
    );
    final operation = _ToolStop();
    final first = operation(service, selectionRequest);
    final prompt = service.pending('session').single;
    expect(prompt.canSave, isFalse);
    expect(service.reply(prompt.id, SessionPermissionReply.always), isTrue);
    await first;
    expect(service.evaluate(_read(path)), SessionPermissionEffect.ask);

    final second = operation(service, selectionRequest);
    final failed = expectLater(
      second,
      throwsA(_failure(SessionPermissionFailureKind.blocked)),
    );
    service.reply(
      service.pending('session').single.id,
      SessionPermissionReply.once,
    );
    selection = null;
    await failed;
  });

  test(
    'stop clears the ask and a stale always click cannot save anything',
    () async {
      final service = SessionToolPermission();
      final operation = _ToolStop();
      final request = _read('notes/plan.md', save: ['notes/plan.md']);
      final pending = operation(service, request);
      final interrupted = expectLater(
        pending,
        throwsA(isA<SessionRunInterrupted>()),
      );
      final prompt = service.pending('session').single;
      operation.stop();
      expect(service.reply(prompt.id, SessionPermissionReply.always), isFalse);
      await interrupted;
      expect(service.pending('session'), isEmpty);
      expect(service.evaluate(request), SessionPermissionEffect.ask);

      final reopened = SessionToolPermission();
      final fresh = _ToolStop()(reopened, request);
      expect(reopened.reply(prompt.id, SessionPermissionReply.always), isFalse);
      final live = reopened.pending('session').single;
      reopened.reply(live.id, SessionPermissionReply.once);
      await fresh;
    },
  );
}
