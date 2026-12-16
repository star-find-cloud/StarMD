// Adapted from OpenCode v2.5.0, core/src/session/instructions.ts and
// core/src/instruction-discovery.ts. See app/assets/opencode_session/LICENSE.opencode.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../session/session_runner.dart';
import '../session/session_store.dart';
import 'opencode_file_workspace.dart';

/// Read-triggered guidance in the already authorized workspace. Its content
/// is a synthetic model message, never evidence of tool or filesystem access.
final class OpenCodeFileInstructions {
  OpenCodeFileInstructions(this.workspace, this.sessions);

  final OpenCodeFileWorkspace workspace;
  final OpenCodeSessionStore sessions;
  final _inFlight = <String, Set<String>>{};
  static const _names = ['AGENTS.md', 'CLAUDE.md'];
  static const _maxBytes = 512 * 1024;

  String _key(String path) =>
      Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);

  Future<void> discover(
    SessionToolInvocation call,
    String path, {
    required bool directory,
    required void Function() verifyRead,
  }) async {
    if (workspace.selectionOnly(call)) return;
    final root = workspace.root.path;
    final dirs = <String>[];
    var dir = directory ? path : p.dirname(path);
    while (p.isWithin(root, dir)) {
      if (directory || _key(p.join(dir, _names.first)) != _key(path)) {
        dirs.add(dir);
      }
      dir = p.dirname(dir);
    }
    if (dirs.isEmpty) return;
    final active = _inFlight.putIfAbsent(call.sessionId, () => {});
    final claimed = dirs.where((item) => active.add(_key(item))).toList();
    if (claimed.isEmpty) return;
    try {
      final seen = sessions
          .injectedFileInstructionPaths(call.sessionId)
          .map(_key)
          .toSet();
      final loaded = <({String path, String content})>[];
      for (final parent in claimed) {
        for (final name in _names) {
          verifyRead();
          final candidate = p.join(parent, name);
          if (seen.contains(_key(candidate))) break;
          if (!directory && _key(candidate) == _key(path) ||
              !workspace.alreadyAllowed(call, 'read', candidate)) {
            continue;
          }
          final content = await _read(call, candidate, verifyRead);
          if (content != null) {
            loaded.add((path: candidate, content: content));
            break;
          }
        }
      }
      verifyRead();
      final current = [
        for (final file in loaded)
          if (workspace.alreadyAllowed(call, 'read', file.path)) file,
      ];
      if (current.isEmpty) return;
      sessions.recordSynthetic(
        call.sessionId,
        current
            .map((file) => 'Instructions from: ${file.path}\n${file.content}')
            .join('\n\n'),
        description:
            'Loaded ${current.map((file) => workspace.relative(file.path)).join(', ')}',
        metadata: {
          'instruction': {
            'paths': [for (final file in current) file.path],
          },
        },
      );
    } on AppError {
      // Guidance discovery is best-effort; the successful requested read is
      // still useful if its ancestor or instruction history is unavailable.
    } finally {
      active.removeAll(claimed.map(_key));
      if (active.isEmpty) _inFlight.remove(call.sessionId);
    }
  }

  Future<String?> _read(
    SessionToolInvocation call,
    String path,
    void Function() verifyRead,
  ) async {
    try {
      if (await workspace.inspect(path) != FileSystemEntityType.file) {
        return null;
      }
      verifyRead();
      if (!workspace.alreadyAllowed(call, 'read', path)) return null;
      final file = await File(path).open();
      try {
        if (await file.length() > _maxBytes) return null;
        final bytes = await file.read(_maxBytes + 1);
        verifyRead();
        if (bytes.length > _maxBytes ||
            !workspace.alreadyAllowed(call, 'read', path)) {
          return null;
        }
        return utf8.decode(bytes, allowMalformed: true);
      } finally {
        await file.close();
      }
    } on FileSystemException {
      return null;
    } on AppError {
      return null;
    }
  }
}
