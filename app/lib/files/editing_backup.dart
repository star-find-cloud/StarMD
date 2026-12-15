import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_backups.dart';
import 'document_store.dart';

typedef _Location = (String, String);

_Location _location(String root, String path) => (
  p.canonicalize(root),
  path.startsWith(LinkedDocument.keyPrefix)
      ? path
      : p.canonicalize(p.join(root, path)),
);

typedef _Write = Future<void> Function();

/// Coalesce changes during IO. A clean revision removes only temporary bytes.
/// No full document or disk baseline is stored in the metadata catalog.
class EditingBackup extends ChangeNotifier {
  EditingBackup(this.store);
  final DocumentBackups store;
  final _bindings = <DocumentSession, (String, VoidCallback)>{};
  // A failed cleanup must not retain a closed editor or clear a subsequent
  // editor's copy. A new write at that location supersedes the old retry.
  final _pending = <_Location, _Write>{};
  final _failed = <_Location, (AppErrorCode, _Write)>{};
  Future<void>? _running;
  bool _disposed = false;
  AppErrorCode? get failure => _failed.values.firstOrNull?.$1;
  AppErrorCode? failureFor(DocumentSession session) {
    final binding = _bindings[session];
    return binding == null
        ? null
        : _failed[_location(binding.$1, session.path)]?.$1;
  }

  void bind(DocumentStore workspace, DocumentSession session, {String? name}) {
    final root = workspace.root.absolute.path;
    var modified = false;
    void capture() {
      if (!session.dirty && !modified) return;
      modified = session.dirty;
      final path = session.path;
      final bom = session.hasBom;
      final text = session.text;
      _pending[_location(root, path)] = modified
          ? () => store.protect(root, path, [
              if (bom) ...[239, 187, 191],
              ...utf8.encode(text),
            ], name: name)
          : () => store.clearEditing(root, path);
      _start();
    }

    _bindings[session] = (root, capture);
    session.addListener(capture);
    if (session.dirty) capture();
  }

  void unbind(DocumentSession session) {
    final capture = _bindings.remove(session);
    if (capture != null) session.removeListener(capture.$2);
  }

  void _start() => _running ??= Future<void>.microtask(_drain);

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final location = _pending.keys.first;
      final action = _pending.remove(location)!;
      final previous = _failed.remove(location);
      try {
        await action();
      } catch (error) {
        _failed[location] = (
          error is AppError ? error.code : AppErrorCode.draftStorageFailed,
          action,
        );
      }
      if (!_disposed && (previous != null || _failed.containsKey(location))) {
        notifyListeners();
      }
    }
    _running = null;
  }

  Future<void> flush() async {
    for (final entry in _failed.entries) {
      _pending.putIfAbsent(entry.key, () => entry.value.$2);
    }
    if (_pending.isNotEmpty) _start();
    while (_running != null) {
      await _running;
    }
    if (failure case final code?) throw AppError(code);
  }

  @override
  void dispose() {
    _disposed = true;
    for (final session in _bindings.keys.toList()) {
      unbind(session);
    }
    super.dispose();
  }
}
