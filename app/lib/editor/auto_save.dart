import 'dart:async';

import '../files/document_store.dart';

/// Schedules writes for one session. The owner handles write errors, checks
/// [canSave] again inside its file queue and calls [dispose] before detaching.
class AutoSave {
  AutoSave({
    required this.session,
    required this.enabled,
    required this.composing,
    required this.blocked,
    required this.save,
  }) : _heldRevision = session.revision,
       _revision = session.revision,
       _dirty = session.dirty {
    session.addListener(_sessionChanged);
  }

  final DocumentSession session;
  final bool Function() enabled, composing, blocked;
  final Future<void> Function() save;
  int _heldRevision;
  int _revision;
  bool _dirty;
  bool _enabled = false, _composing = false;
  Timer? _timer;
  Future<void>? _running;
  int _generation = 0;
  int? _writing;
  bool _due = false, _flushing = false, _disposed = false;
  bool _worktreePaused = false, _resumeAfterWorktree = false;

  /// The current queued write is still eligible. This never bypasses the
  /// store's independent baseline check against the latest disk bytes.
  bool get canSave =>
      !_disposed &&
      !_worktreePaused &&
      (_writing == null || _writing == _generation) &&
      session.revision != _heldRevision &&
      session.dirty &&
      enabled() &&
      !composing() &&
      !blocked();

  void _sessionChanged() {
    // An older write can complete after an undo to the original baseline.
    // That makes the unchanged current revision dirty again.
    if (_revision == session.revision && _dirty == session.dirty) return;
    _revision = session.revision;
    _dirty = session.dirty;
    _schedule();
  }

  /// Notify after an IME update. Selection-only events do not restart the timer.
  void inputChanged() {
    if (!_disposed && _composing != composing()) _schedule();
  }

  /// Invalidate queued writes on disable, even if enabled again before dequeue.
  void preferencesChanged() {
    if (!_disposed && _enabled != enabled()) _schedule();
  }

  /// Keep a pending autosave across a Git/merge worktree lock. If its timer
  /// is still active when the lock clears, keep the original deadline.
  void setWorktreePaused(bool paused) {
    if (_disposed || paused == _worktreePaused) return;
    _worktreePaused = paused;
    if (paused) {
      _resumeAfterWorktree = _timer?.isActive == true || _running != null;
    } else if (_resumeAfterWorktree) {
      _resumeAfterWorktree = false;
      if (_timer?.isActive != true) _schedule();
    }
  }

  /// Keep an explicitly draft-only change out of the worktree. A later
  /// edit makes the session eligible again. Manual saves remain independent.
  void holdDraft() {
    if (_disposed) return;
    _heldRevision = session.revision;
    _schedule();
  }

  void _schedule() {
    _generation++;
    _timer?.cancel();
    _due = false;
    _enabled = enabled();
    _composing = composing();
    if (!_dirty || _revision == _heldRevision || !_enabled || _composing) {
      return;
    }
    if (_worktreePaused) {
      _resumeAfterWorktree = true;
      return;
    }
    if (_flushing) return;
    _timer = Timer(const Duration(seconds: 1), () {
      _due = true;
      unawaited(_run());
    });
  }

  /// Attempt the latest eligible edit now. Concurrent flushes join the same
  /// write, including any later edits made before that write completes.
  Future<void> flush() {
    if (_disposed) return _running ?? Future.value();
    _timer?.cancel();
    _flushing = true;
    return _run();
  }

  Future<void> _run() => _running ??= Future<void>.microtask(_drain);

  Future<void> _drain() async {
    try {
      while ((_due || _flushing) && canSave) {
        _due = false;
        _writing = _generation;
        await save();
        // A failure or rejection can leave this revision dirty. Don't spin.
        if (_writing == _generation) break;
        _writing = null;
      }
    } finally {
      _writing = null;
      _flushing = false;
      _due = false;
      _running = null;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    session.removeListener(_sessionChanged);
  }
}
