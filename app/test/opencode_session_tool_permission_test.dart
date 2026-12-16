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

  Future<void> call(
    SessionToolPermission permission,
    SessionToolPermissionRequest request,
  ) => permission.authorize(request, whenCancelled: signal, check: check);
}

Matcher _failure(SessionPermissionFailureKind kind, [String? feedback]) =>
    isA<SessionToolPermissionFailure>()
        .having((error) => error.kind, 'kind', kind)
        .having((error) => error.message, 'message', feedback ?? isNotEmpty);

void main() {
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
