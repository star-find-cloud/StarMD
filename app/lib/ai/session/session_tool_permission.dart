// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/permission.ts, permission/policy.ts, file-access.ts, util/wildcard.ts.
import 'dart:async';
import 'dart:math';

enum SessionPermissionEffect { allow, ask, deny }

enum SessionPermissionReply { once, always, reject }

enum SessionPermissionFailureKind { blocked, declined, corrected }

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
    : this._(canAccess, null);

  const SessionToolScope.selection({
    required bool Function(String) canAccess,
    required SessionToolSelection? Function() current,
  }) : this._(canAccess, current);

  const SessionToolScope._(this.canAccess, this._current);

  final bool Function(String path) canAccess;
  final SessionToolSelection? Function()? _current;

  bool _contains(List<SessionToolFileTarget> targets) {
    if (targets.isEmpty) return true;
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

typedef _Pending = ({
  SessionToolPermissionPrompt prompt,
  void Function() checkCancellation,
  Completer<SessionToolPermissionFailure?> reply,
});

/// One service per app workspace. Explicit always decisions are workspace-local
/// fallback rules, never restored from chat history. The app may supply its
/// private, workspace-specific saved grants and an atomic persistence callback.
final class SessionToolPermission {
  SessionToolPermission({
    List<SessionPermissionRule> rules = const [],
    this.caseInsensitive = false,
    Iterable<(String action, String resource)> Function()? loadSaved,
    void Function(String action, List<String> resources, bool allow)? saveRules,
  }) : _rules = List.unmodifiable(rules),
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

  /// Whether the app's canonical file resources compare case-insensitively.
  final bool caseInsensitive;
  final _sessionRules = <String, List<SessionPermissionRule>>{};
  final _saved = <(String, String)>{};
  final _pending = <String, _Pending>{};
  var _closed = false;

  static const _pathActions = {'read', 'edit', 'external_directory'};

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
      if (request.sessionId != sessionId) continue;
      if (!_isLive(item)) continue;
      if (!_inScope(request) ||
          _evaluateRules(request) == SessionPermissionEffect.deny) {
        _settle(item, _blocked(request));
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
    for (final item in _pending.values.toList()) {
      if (item.prompt.request.sessionId == sessionId) {
        _settle(item, _declined);
      }
    }
  }

  void close() {
    _closed = true;
    for (final item in _pending.values.toList()) {
      _settle(item, _declined);
    }
  }

  /// Reports only a denial covering every resource of [action]. A narrower
  /// deny cannot hide a reachable tool, and a later narrow allow or ask keeps
  /// it visible. Saved fallback grants never override a configured deny.
  bool actionDisabled(String sessionId, String action) {
    if (_closed) return true;
    var allDenied = false;
    for (final rule in _configured(sessionId)) {
      if (!_matches(action, rule.action, false)) continue;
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
      _closed || !_inScope(request)
      ? SessionPermissionEffect.deny
      : _evaluateRules(request);

  Future<void> authorize(
    SessionToolPermissionRequest request, {
    required Future<void> Function() whenCancelled,
    required void Function() check,
  }) async {
    check();
    if (_closed) throw _declined;
    switch (evaluate(request)) {
      case SessionPermissionEffect.deny:
        throw _blocked(request);
      case SessionPermissionEffect.allow:
        return;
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
      reply: Completer<SessionToolPermissionFailure?>(),
    );
    _pending[prompt.id] = item;
    try {
      final failure = await Future.any([
        item.reply.future,
        whenCancelled().then<SessionToolPermissionFailure?>((_) => null),
      ]);
      check();
      if (failure != null) throw failure;
      if (_closed) throw _declined;
      // Recheck against the actual app boundary and configured denies even if
      // the user's decision already settled while the handler was suspended.
      if (evaluate(request) == SessionPermissionEffect.deny) {
        throw _blocked(request);
      }
    } finally {
      _pending.remove(prompt.id);
    }
  }

  bool reply(String id, SessionPermissionReply decision, {String? feedback}) {
    final selected = _pending[id];
    if (selected == null || !_isLive(selected)) return false;
    final request = selected.prompt.request;
    if (decision == SessionPermissionReply.reject) {
      final failure = feedback == null || feedback.isEmpty
          ? _declined
          : SessionToolPermissionFailure(
              SessionPermissionFailureKind.corrected,
              feedback,
            );
      for (final item in _pending.values.toList()) {
        final other = item.prompt.request;
        if (other.sessionId == request.sessionId &&
            other.messageId == request.messageId) {
          _settle(item, failure);
        }
      }
      return true;
    }
    if (evaluate(request) == SessionPermissionEffect.deny) {
      _settle(selected, _blocked(request));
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
    _settle(selected);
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

  void _settle(_Pending item, [SessionToolPermissionFailure? failure]) {
    _pending.remove(item.prompt.id);
    item.reply.complete(failure);
  }

  bool _inScope(SessionToolPermissionRequest request) =>
      (!_pathActions.contains(request.action) || request.targets.isNotEmpty) &&
      (request.targets.isEmpty || request.resources.isNotEmpty) &&
      request.scope._contains(request.targets);

  List<SessionPermissionRule> _configured(String sessionId) => [
    ..._rules,
    ...?_sessionRules[sessionId],
  ];

  // Read the project's current durable grants so a different connection's
  // revocation is not masked by a stale snapshot held by a running session.
  Iterable<(String, String)> _savedRules() => _loadSaved?.call() ?? _saved;

  SessionPermissionEffect _evaluateRules(SessionToolPermissionRequest request) {
    final action = request.action;
    final ignoreCase = _pathActions.contains(action) && caseInsensitive;
    final rules = _configured(request.sessionId);
    Iterable<(String, String)>? savedRules;
    var result = SessionPermissionEffect.allow;
    for (final resource in request.resources) {
      var effect = SessionPermissionEffect.ask;
      for (final rule in rules.reversed) {
        if (_matches(action, rule.action, false) &&
            _matches(resource, rule.resource, ignoreCase)) {
          effect = rule.effect;
          break;
        }
      }
      if (effect == SessionPermissionEffect.deny) return effect;
      if (effect == SessionPermissionEffect.ask &&
          !(savedRules ??= _savedRules()).any(
            (saved) =>
                _matches(action, saved.$1, false) &&
                _matches(resource, saved.$2, ignoreCase),
          )) {
        result = effect;
      }
    }
    return result;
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

  static SessionToolPermissionFailure _blocked(
    SessionToolPermissionRequest request,
  ) => SessionToolPermissionFailure(
    SessionPermissionFailureKind.blocked,
    'Permission denied: ${request.action}',
  );
}
