import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

typedef _Stamp = (FileSystemEntityType, int, DateTime, DateTime);

/// Watches one absolute path, including replacements of its directory entry.
/// The owner validates the path and compares bytes in [onStable]. Only the
/// owner reads content, and only one of its callbacks can run at a time.
class ExternalMonitor {
  ExternalMonitor({required File file, required this.onStable})
    : _file = file.absolute {
    _listen();
    // Close the gap between opening the document and subscribing.
    recheck();
    _poll = Timer.periodic(const Duration(milliseconds: 450), (_) => _probe());
  }

  final File _file;
  final Future<void> Function() onStable;
  late final Timer _poll;
  StreamSubscription<FileSystemEvent>? _events;
  Timer? _timer;
  _Stamp? _last;
  String? _movedTo;
  bool _closed = false;
  bool _watchLost = false;
  bool _probing = false;
  bool _checking = false;
  bool _again = false;
  int _generation = 0;
  int _failures = 0;

  /// Capture at callback entry to reject stale async results. A metadata poll
  /// that finds no change leaves the generation untouched.
  int get generation => _generation;

  /// Untrusted absolute destination from a paired OS rename event, if any.
  /// Check the old path is missing and validate the new path before using it.
  String? get movedTo => _movedTo;

  void _listen() {
    if (_closed || _events != null) return;
    try {
      _events = _file.parent.watch().listen(
        (event) {
          _watchLost = false;
          final target = event is FileSystemMoveEvent
              ? event.destination
              : null;
          if (p.equals(event.path, _file.path)) {
            _movedTo =
                target != null && p.equals(p.dirname(target), _file.parent.path)
                ? target
                : null;
          } else if (target != null && p.equals(target, _file.path)) {
            _movedTo = null;
          } else {
            return;
          }
          // A replacement can preserve size and timestamps.
          recheck();
        },
        onDone: _lostWatch,
        onError: (Object _) => _lostWatch(),
        cancelOnError: true,
      );
    } on FileSystemException {
      // The directory itself may be temporarily missing.
    } on UnsupportedError {
      // Keep polling metadata on filesystems without notifications.
    }
  }

  void _lostWatch() {
    _events = null;
    // Unsupported shares may return a stream that fails on every subscribe.
    // Only one forced content read is useful until events actually resume.
    if (!_watchLost) recheck();
    _watchLost = true;
  }

  Future<_Stamp> _stat() async {
    final info = await _file.stat();
    return (info.type, info.size, info.modified, info.changed);
  }

  Future<void> _probe() async {
    if (_closed || _checking || _probing || _timer != null) return;
    _probing = true;
    _listen();
    final generation = _generation;
    try {
      final stamp = await _stat();
      if (generation == _generation && stamp != _last) recheck();
    } on FileSystemException {
      if (generation == _generation) recheck();
    } finally {
      _probing = false;
    }
  }

  /// Request a content check even if the filesystem metadata did not change.
  void recheck() => _schedule(const Duration(milliseconds: 200));

  void _schedule(Duration delay, {_Stamp? waitingFor}) {
    if (_closed) return;
    final generation = ++_generation;
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      if (_checking) {
        _again = true;
      } else {
        unawaited(_check(generation, waitingFor));
      }
    });
  }

  Future<void> _check(int generation, _Stamp? waitingFor) async {
    _checking = true;
    try {
      final stamp = await _stat();
      if (_closed || generation != _generation) return;
      if (stamp.$1 == FileSystemEntityType.file) _movedTo = null;
      if ((stamp.$1 != FileSystemEntityType.file || stamp.$2 == 0) &&
          stamp != waitingFor) {
        // Truncate/write and delete/rename often span multiple event batches.
        _schedule(const Duration(milliseconds: 400), waitingFor: stamp);
        return;
      }
      _last = stamp;
      await onStable();
      _failures = 0;
    } on Exception {
      // A writer can hold an exclusive lock after its final change event.
      if (generation == _generation) {
        _schedule(Duration(milliseconds: _failures++ == 0 ? 300 : 1500));
      }
    } finally {
      _checking = false;
      if (_again && _timer == null) recheck();
      _again = false;
    }
  }

  /// Stop future callbacks. The owner must still guard an in-flight result.
  void dispose() {
    if (_closed) return;
    _closed = true;
    _generation++;
    _poll.cancel();
    _timer?.cancel();
    unawaited(_events?.cancel());
  }
}
