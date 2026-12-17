import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../session/session_runner.dart';
import '../session/session_store.dart';
import 'opencode_turn_file_backup.dart';
import 'workspace_file_image.dart';

/// Joins tool effects to their owning chat turn, including subagent effects.
/// Runs inside the existing path locks, without an additional work queue.
final class FileToolExecution {
  FileToolExecution(this._sessions, this._backup, {this.onApplied});

  final OpenCodeSessionStore _sessions;
  final OpencodeTurnFileBackup _backup;
  final void Function(String sessionId, String turnId, String path)? onApplied;

  Future<void> run(
    SessionToolInvocation call,
    Map<String, WorkspaceFileImage> originals,
    Set<String> unconfirmed,
    Future<void> Function(FileToolEffects effects) perform, {
    String? movedTo,
  }) async {
    final owner = _sessions.fileMutationOwner(
      call.sessionId,
      call.assistantMessageId,
    );
    if (owner == null) throw const AppError(AppErrorCode.invalidInput);
    final attempt = await _backup.begin(
      sessionId: owner.sessionId,
      turnId: owner.turnId,
      originals: originals,
      movedTo: movedTo,
    );
    final effects = FileToolEffects._(
      attempt,
      unconfirmed,
      (path) => onApplied?.call(owner.sessionId, owner.turnId, path),
    );
    try {
      await perform(effects);
    } finally {
      if (!await attempt.finish()) unconfirmed.addAll(effects._landed);
      if (movedTo != null && effects._landed.any(unconfirmed.contains)) {
        unconfirmed.add(movedTo);
      }
    }
  }

  Future<
    ({List<String> confirmed, List<String> unchanged, List<String> ambiguous})?
  >
  restartEvidence(
    String sessionId,
    String assistantId,
    bool Function(String) allowed,
  ) async {
    final owner = _sessions.fileMutationOwner(sessionId, assistantId);
    if (owner == null) return null;
    return _backup.assessRestart(
      sessionId: owner.sessionId,
      turnId: owner.turnId,
      allowed: allowed,
    );
  }
}

/// Reports physical effects before recording their recovery evidence.
final class FileToolEffects {
  FileToolEffects._(this._attempt, this._unconfirmed, this._notify);
  final OpencodeTurnFileMutation _attempt;
  final Set<String> _unconfirmed;
  final void Function(String) _notify;
  final _landed = <String>{};

  void dispatch(String path) => _attempt.markDispatched(path);

  void _publish(String path) {
    _landed.add(path);
    _notify(path);
  }

  Future<void> file(
    String path,
    List<int>? bytes, {
    required String? identity,
    String? basename,
  }) => _record(
    path,
    bytes == null
        ? const OpencodeTurnFileResult.missing()
        : OpencodeTurnFileResult.bytes(
            bytes,
            identity: identity,
            basename: basename,
          ),
  );

  Future<void> directory(String path, String? identity) =>
      _record(path, OpencodeTurnFileResult.directory(identity));

  Future<void> _record(String path, OpencodeTurnFileResult expected) async {
    _publish(path);
    if (!await _attempt.recordApplied(path, expected: expected)) {
      _unconfirmed.add(path);
    }
  }

  Future<void> moved(Map<String, String> paths) async {
    for (final entry in paths.entries) {
      _publish(entry.value);
      if (!p.equals(entry.key, entry.value)) _publish(entry.key);
    }
    if (!await _attempt.recordMoves(paths)) {
      _unconfirmed.addAll(_landed);
    }
  }
}
