// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/permission.ts, permission/policy.ts, file-access.ts, util/wildcard.ts.
import 'dart:async';
import 'dart:io';
import 'dart:math';

enum SessionPermissionEffect { allow, ask, deny }

enum SessionPermissionReply { once, always, reject }

enum SessionPermissionFailureKind {
  blocked,
  declined,
  corrected,
  cancelled,
  closed,
  reloaded,
}

final class SessionToolPermissionFailure implements Exception {
  const SessionToolPermissionFailure(this.kind, this.message);

  final SessionPermissionFailureKind kind;
  final String message;
}

final class SessionPermissionRule {
  const SessionPermissionRule(this.action, this.resource, this.effect);

  final String action, resource;
  final SessionPermissionEffect effect;
}

/// Canonical app path with optional half-open UTF-16 offsets. The revision
/// belongs to the editor snapshot from which the operation's offsets came.
final class SessionToolFileTarget {
  const SessionToolFileTarget(this.path, {this.start, this.end, this.revision});

  final String path;
  final int? start, end, revision;
}

/// Current range of the *attached* editor selection, not a new live cursor
/// selection or a string search for the old contents.
final class SessionToolSelection {
  const SessionToolSelection(
    this.path, {
    required this.start,
    required this.end,
    required this.revision,
  });

  final String path;
  final int start, end, revision;
}

/// Hard StarMD file-access boundary. The app resolves canonical paths and
/// supplies current platform authority here; a policy answer can't grant an
/// OS capability or widen a selection. This boundary never touches disk.
final class SessionToolScope {
  const SessionToolScope.workspace({required bool Function(String) canAccess})
    : this._(canAccess, null, null);

  const SessionToolScope.selection({
    required bool Function(String) canAccess,
    required SessionToolSelection? Function() current,
  }) : this._(canAccess, current, null);

  /// Multi-path file tools decide the existing app grant for each target.
  const SessionToolScope.targets(SessionToolScope Function(String) resolve)
    : this._(_targetAccess, null, resolve);

  static bool _targetAccess(String _) => false;

  const SessionToolScope._(this.canAccess, this._current, this._resolveTarget);

  final bool Function(String path) canAccess;
  final SessionToolSelection? Function()? _current;
  final SessionToolScope Function(String)? _resolveTarget;

  SessionToolScope forTarget(String path) => _resolveTarget?.call(path) ?? this;

  /// The current selection-only capability, if this is a selection scope.
  SessionToolSelection? get selection => _current?.call();
  bool get selectionOnly => _current != null;

  bool allowsTarget(SessionToolFileTarget target) => _contains([target]);

  bool _contains(List<SessionToolFileTarget> targets) {
    if (targets.isEmpty) return true;
    final resolveTarget = _resolveTarget;
    if (resolveTarget != null) {
      return targets.every(
        (target) => resolveTarget(target.path).allowsTarget(target),
      );
    }
    final readSelection = _current;
    final selection = readSelection?.call();
    if (readSelection != null && selection == null) return false;
    for (final target in targets) {
      if (!canAccess(target.path)) return false;
      if (selection != null) {
        final start = target.start, end = target.end;
        if (target.path != selection.path ||
            target.revision != selection.revision ||
            start == null ||
            end == null ||
            start < selection.start ||
            start >= selection.end ||
            end < start ||
            end > selection.end) {
          return false;
        }
      }
    }
    return true;
  }
}

/// Supplied by the trusted tool adapter *after* decoding the model's inputs.
/// [targets] must describe every path the operation will access, separately
/// from the resource strings matched by policy. [save] contains only patterns
/// supplied by that adapter for an explicit always reply.
final class SessionToolPermissionRequest {
  SessionToolPermissionRequest({
    required this.sessionId,
    required this.messageId,
    required this.callId,
    required this.action,
    required List<String> resources,
    required this.scope,
    List<SessionToolFileTarget> targets = const [],
    List<String> save = const [],
  }) : resources = List.unmodifiable(resources),
       targets = List.unmodifiable(targets),
       save = List.unmodifiable(save);

  final String sessionId, messageId, callId, action;
  final List<String> resources, save;
  final SessionToolScope scope;
  final List<SessionToolFileTarget> targets;
}

final class SessionToolPermissionPrompt {
  const SessionToolPermissionPrompt._(this.id, this.request, this.canSave);

  final String id;
  final SessionToolPermissionRequest request;
  final bool canSave;
}

/// The authority for one decoded invocation. The adapter checks again in
/// the same synchronous turn that starts its handler.
final class SessionToolPermissionGrant {
  const SessionToolPermissionGrant._(this._check);

  final void Function() _check;

  void checkBeforeDispatch() => _check();
}

typedef _PermissionSettlement = ({
  bool once,
  SessionToolPermissionFailure? failure,
});

typedef _Pending = ({
  SessionToolPermissionPrompt prompt,
  void Function() checkCancellation,
  Completer<_PermissionSettlement> reply,
});

/// One service per app workspace. Explicit always decisions are workspace-local
/// fallback rules, never restored from chat history. The app may supply its
/// private, workspace-specific saved grants and an atomic persistence callback.
final class SessionToolPermission {
  SessionToolPermission({
    List<SessionPermissionRule> rules = const [],
    this.caseInsensitive,
    bool? windows,
    Iterable<(String action, String resource)> Function()? loadSaved,
    void Function(String action, List<String> resources, bool allow)? saveRules,
  }) : _rules = List.unmodifiable(rules),
       _windows = windows ?? Platform.isWindows,
       _loadSaved = loadSaved,
       _saveRules = saveRules {
    if ((loadSaved == null) != (saveRules == null)) {
      throw ArgumentError('Saved permission load and write must be paired');
    }
  }

  final List<SessionPermissionRule> _rules;
  final Iterable<(String action, String resource)> Function()? _loadSaved;
  final void Function(String action, List<String> resources, bool allow)?
  _saveRules;

  /// Case preference for the app's canonical file resources. Windows drive
  /// and UNC resources still ignore case even with an explicit false.
  final bool? caseInsensitive;
  final bool _windows;
  final _sessionRules = <String, List<SessionPermissionRule>>{};
  final _sessionGenerations = <String, int>{};
  final _saved = <(String, String)>{};
  final _pending = <String, _Pending>{};
  SessionToolPermissionFailure? _closure;
  String? Function(String sessionId)? _parentSession;
  SessionToolScope Function(String sessionId)? _liveSessionScope;

  /// Installs the trusted workspace's child relationship and live scope.
  /// A child ruleset can restrict, but never countermand its ancestors.
  void bindSubagentTree({
    required String? Function(String sessionId) parentOf,
    required SessionToolScope Function(String sessionId) scopeOf,
  }) {
    if (_parentSession != null) {
      throw StateError('This workspace already has a subagent permission tree');
    }
    _parentSession = parentOf;
    _liveSessionScope = scopeOf;
  }

  Iterable<String> _ancestry(String sessionId) sync* {
    String? current = sessionId;
    while (current != null) {
      yield current;
      current = _parentSession?.call(current);
    }
  }

  static const _pathActions = {
    'read',
    'edit',
    'external_directory',
    'glob',
    'grep',
  };
  static final _windowsResource = RegExp(r'^(?:[A-Za-z]:[\\/]|//|\\\\)');
  static final _machineName = RegExp(r'^[a-z][a-z0-9-]{1,62}$');
  static final _workspaceId = RegExp(r'^wrk_[A-Za-z0-9_-]+$');

  /// Ordered configuration: a session rule can replace an earlier agent rule.
  void setSessionRules(String sessionId, List<SessionPermissionRule> rules) {
    _sessionRules[sessionId] = List.unmodifiable(rules);
    scopeChanged(sessionId);
  }

  List<SessionToolPermissionPrompt> pending(String sessionId) => [
    for (final item in _pending.values)
      if (item.prompt.request.sessionId == sessionId) item.prompt,
  ];

  /// Cancels permission waits whose app authority expired (selection edits,
  /// detach, capability revocation) or whose new policy denies the operation.
  void scopeChanged(String sessionId) {
    for (final item in _pending.values.toList()) {
      final request = item.prompt.request;
      if (!_ancestry(request.sessionId).contains(sessionId)) continue;
      if (!_isLive(item)) continue;
      if (!_inScope(request) ||
          _evaluateRules(request) == SessionPermissionEffect.deny) {
        _settle(item, failure: _blocked(request));
      }
    }
  }

  /// Removes this exact saved rule. Session configuration remains untouched.
  /// A persistence failure is reported without pretending the rule was revoked.
  bool revoke(String action, String resource) {
    if (!_savedRules().contains((action, resource))) return false;
    if (_saveRules case final save?) {
      save(action, [resource], false);
    } else {
      _saved.remove((action, resource));
    }
    return true;
  }

  void clearSession(String sessionId) {
    _sessionRules.remove(sessionId);
    _sessionGenerations[sessionId] = _generation(sessionId) + 1;
    for (final item in _pending.values.toList()) {
      if (_ancestry(item.prompt.request.sessionId).contains(sessionId)) {
        _settle(item, failure: _sessionClosed);
      }
    }
  }

  /// Use [reloading] only once the active runner can select a successor for
  /// this workspace. Later teardown retains the first closure reason.
  void close({bool reloading = false}) {
    if (_closure != null) return;
    final failure = reloading ? _serviceReloaded : _serviceClosed;
    _closure = failure;
    for (final item in _pending.values.toList()) {
      _settle(item, failure: failure);
    }
  }

  /// Reports only a denial covering every resource of [action]. A narrower
  /// deny cannot hide a reachable tool, and a later narrow allow or ask keeps
  /// it visible. Saved fallback grants never override a configured deny.
  bool actionDisabled(String sessionId, String action) {
    if (_closure != null) return true;
    return _ancestry(sessionId).any((id) => _actionDisabledHere(id, action));
  }

  bool _actionDisabledHere(String sessionId, String action) {
    var allDenied = false;
    for (final rule in _configured(sessionId)) {
      if (!_matchesAction(action, rule.action, rule.effect)) continue;
      if (RegExp(r'^\*+(?: \*)?$').hasMatch(rule.resource)) {
        allDenied = rule.effect == SessionPermissionEffect.deny;
      } else if (rule.effect != SessionPermissionEffect.deny) {
        allDenied = false;
      }
    }
    return allDenied;
  }

  /// Hard scope can also be checked by a tool immediately before its I/O.
  void assertScope(SessionToolPermissionRequest request) {
    if (!_inScope(request)) throw _blocked(request);
  }

  SessionPermissionEffect evaluate(SessionToolPermissionRequest request) =>
      _closure != null || !_inScope(request)
      ? SessionPermissionEffect.deny
      : _evaluateRules(request);

  Future<SessionToolPermissionGrant> authorize(
    SessionToolPermissionRequest request, {
    required Future<void> Function() whenCancelled,
    required void Function() check,
  }) async {
    check();
    if (_closure case final failure?) throw failure;
    final generations = {
      for (final id in _ancestry(request.sessionId)) id: _generation(id),
    };
    switch (evaluate(request)) {
      case SessionPermissionEffect.deny:
        throw _blocked(request);
      case SessionPermissionEffect.allow:
        return _grant(request, generations, check);
      case SessionPermissionEffect.ask:
        break;
    }

    final prompt = SessionToolPermissionPrompt._(
      _newRequestId(),
      request,
      request.scope._current == null && request.save.isNotEmpty,
    );
    final item = (
      prompt: prompt,
      checkCancellation: check,
      reply: Completer<_PermissionSettlement>(),
    );
    _pending[prompt.id] = item;
    try {
      final settlement = await Future.any<_PermissionSettlement?>([
        item.reply.future,
        whenCancelled().then<_PermissionSettlement?>((_) => null),
      ]);
      // A bare reply has already declined this pending invocation. The
      // runner may now stop the rest of the batch before this waiter resumes.
      final published =
          settlement ??
          (item.reply.isCompleted ? await item.reply.future : null);
      if (published?.failure case final failure?
          when failure.kind == SessionPermissionFailureKind.declined) {
        throw failure;
      }
      check();
      if (settlement == null) throw _cancelled;
      if (settlement.failure case final failure?) throw failure;
      final grant = _grant(request, generations, check, once: settlement.once);
      grant.checkBeforeDispatch();
      return grant;
    } finally {
      _pending.remove(prompt.id);
    }
  }

  bool reply(String id, SessionPermissionReply decision, {String? feedback}) {
    final selected = _pending[id];
    if (selected == null || !_isLive(selected)) return false;
    final request = selected.prompt.request;
    if (decision == SessionPermissionReply.reject) {
      final correction = feedback == null || feedback.isEmpty
          ? null
          : SessionToolPermissionFailure(
              SessionPermissionFailureKind.corrected,
              feedback,
            );
      final failure = correction ?? _declined;
      _settle(selected, failure: failure);
      for (final item in _pending.values.toList()) {
        final other = item.prompt.request;
        if (other.sessionId != request.sessionId ||
            other.messageId != request.messageId) {
          continue;
        }
        if (correction == null && !_isLive(item)) continue;
        _settle(item, failure: failure);
      }
      return true;
    }
    if (evaluate(request) == SessionPermissionEffect.deny) {
      _settle(selected, failure: _blocked(request));
      return false;
    }
    final save =
        decision == SessionPermissionReply.always && selected.prompt.canSave;
    if (save) {
      // Commit the batch before granting anything. A failed write leaves the
      // ask live so the user may retry or explicitly choose once.
      if (_saveRules case final persist?) {
        persist(request.action, request.save, true);
      } else {
        for (final resource in request.save) {
          _saved.add((request.action, resource));
        }
      }
    }
    _settle(selected, once: !save);
    if (save) {
      for (final item in _pending.values.toList()) {
        if (_isLive(item) &&
            evaluate(item.prompt.request) == SessionPermissionEffect.allow) {
          _settle(item);
        }
      }
    }
    return true;
  }

  bool _isLive(_Pending item) {
    try {
      item.checkCancellation();
      return true;
    } on Exception {
      // The awaiting call propagates the original cancellation via its check.
      _settle(item);
      return false;
    }
  }

  void _settle(
    _Pending item, {
    bool once = false,
    SessionToolPermissionFailure? failure,
  }) {
    _pending.remove(item.prompt.id);
    item.reply.complete((once: once, failure: failure));
  }

  int _generation(String sessionId) => _sessionGenerations[sessionId] ?? 0;

  SessionToolPermissionGrant _grant(
    SessionToolPermissionRequest request,
    Map<String, int> generations,
    void Function() check, {
    bool once = false,
  }) => SessionToolPermissionGrant._(() {
    check();
    if (_closure case final failure?) throw failure;
    if (generations.entries.any(
      (entry) => _generation(entry.key) != entry.value,
    )) {
      throw _sessionClosed;
    }
    assertScope(request);
    final current = _evaluateRules(request, useSaved: !once);
    if (current == SessionPermissionEffect.deny ||
        (!once && current == SessionPermissionEffect.ask)) {
      throw _blocked(request);
    }
  });

  bool _inScope(SessionToolPermissionRequest request) =>
      (!_pathActions.contains(request.action) || request.targets.isNotEmpty) &&
      (request.targets.isEmpty || request.resources.isNotEmpty) &&
      request.scope._contains(request.targets) &&
      (_liveSessionScope == null ||
          _ancestry(request.sessionId)
              .skip(1)
              .every(
                (id) => _liveSessionScope!(id)._contains(request.targets),
              ));

  List<SessionPermissionRule> _configured(String sessionId) => [
    ..._rules,
    ...?_sessionRules[sessionId],
  ];

  // Read the project's current durable grants so a different connection's
  // revocation is not masked by a stale snapshot held by a running session.
  Iterable<(String, String)> _savedRules() => _loadSaved?.call() ?? _saved;

  SessionPermissionEffect _evaluateRules(
    SessionToolPermissionRequest request, {
    bool useSaved = true,
  }) {
    var result = SessionPermissionEffect.allow;
    for (final id in _ancestry(request.sessionId)) {
      final local = _evaluateLocal(request, id, useSaved);
      if (local == SessionPermissionEffect.deny) return local;
      if (local == SessionPermissionEffect.ask) result = local;
    }
    return result;
  }

  SessionPermissionEffect _evaluateLocal(
    SessionToolPermissionRequest request,
    String sessionId,
    bool useSaved,
  ) {
    final action = request.action;
    final rules = _configured(sessionId);
    final asks = <String>[];
    for (final resource in request.resources) {
      var effect = SessionPermissionEffect.ask;
      for (final rule in rules.reversed) {
        if (_matchesAction(action, rule.action, rule.effect) &&
            _matches(resource, rule.resource, _ignoresCase(action, resource))) {
          effect = rule.effect;
          break;
        }
      }
      if (effect == SessionPermissionEffect.deny) return effect;
      if (effect == SessionPermissionEffect.ask) asks.add(resource);
    }
    if (asks.isEmpty) return SessionPermissionEffect.allow;
    if (useSaved) {
      final saved = _savedRules();
      if (asks.every(
        (resource) => saved.any(
          (rule) =>
              _matchesAction(action, rule.$1, SessionPermissionEffect.allow) &&
              _matches(resource, rule.$2, _ignoresCase(action, resource)),
        ),
      )) {
        return SessionPermissionEffect.allow;
      }
    }
    return SessionPermissionEffect.ask;
  }

  bool _matchesAction(
    String action,
    String pattern,
    SessionPermissionEffect effect,
  ) =>
      !(action == 'artifact_publish' &&
          effect == SessionPermissionEffect.allow &&
          pattern != action) &&
      _matches(action, pattern, _windows);

  bool _ignoresCase(String action, String resource) {
    if (!_pathActions.contains(action) ||
        action == 'glob' ||
        action == 'grep') {
      return _windows;
    }
    if (_windowsResource.hasMatch(resource)) return true;
    final colon = resource.indexOf(':');
    if (colon > 1) {
      final prefix = resource.substring(0, colon);
      final workspace = _workspaceId.hasMatch(prefix);
      if ((workspace || prefix == 'local' || _machineName.hasMatch(prefix)) &&
          _windowsResource.hasMatch(resource.substring(colon + 1))) {
        return true;
      }
      if (workspace) return false;
    }
    // StarMD has no paired-environment case provider. Prefixed non-Windows
    // resources that are not workspace IDs use the same local fallback.
    return caseInsensitive ?? (_windows || Platform.isMacOS);
  }

  static bool _matches(String input, String pattern, bool ignoreCase) {
    var escaped = RegExp.escape(pattern.replaceAll(r'\', '/'))
        .replaceAll(r'\*', '.*')
        .replaceAll(r'\?', '.');
    if (escaped.endsWith(' .*')) {
      escaped = '${escaped.substring(0, escaped.length - 3)}( .*)?';
    }
    return RegExp(
      '^$escaped\$',
      caseSensitive: !ignoreCase,
      dotAll: true,
    ).hasMatch(input.replaceAll(r'\', '/'));
  }

  static String _newRequestId() {
    final random = Random.secure();
    final hex = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return 'permission-$hex';
  }

  static const _declined = SessionToolPermissionFailure(
    SessionPermissionFailureKind.declined,
    'Permission request declined',
  );

  static const _cancelled = SessionToolPermissionFailure(
    SessionPermissionFailureKind.cancelled,
    'Permission request cancelled',
  );

  static const _sessionClosed = SessionToolPermissionFailure(
    SessionPermissionFailureKind.closed,
    'Session permission scope closed',
  );

  static const _serviceClosed = SessionToolPermissionFailure(
    SessionPermissionFailureKind.closed,
    'Permission service closed',
  );

  static const _serviceReloaded = SessionToolPermissionFailure(
    SessionPermissionFailureKind.reloaded,
    'Workspace permission service reloaded',
  );

  static SessionToolPermissionFailure _blocked(
    SessionToolPermissionRequest request,
  ) => SessionToolPermissionFailure(
    SessionPermissionFailureKind.blocked,
    'Permission denied: ${request.action}',
  );
}
