import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart' show WorkspaceQueue;

class _StoreQueue extends WorkspaceQueue {
  int operations = 0;
}

typedef _Snapshot = ({String raw, List<Map<String, dynamic>> records});

/// An application-private directory, separate from every project worktree.
/// Call [load] before [save]. Other instances cannot overwrite a newer save.
class ChatHistoryStore {
  ChatHistoryStore(this.directory);
  final Directory directory;

  // OS locks alone do not serialize all writers in the same process on POSIX.
  static final _queues = <String, _StoreQueue>{};
  String? _baseline;
  bool _loaded = false;

  File _file(String name) => File(p.join(directory.path, name));
  File get _primary => _file('history.json');
  File get _mirror => _file('recovery.json');
  File get _pending => _file('pending.json');

  Future<FileSystemEntityType> _fileType(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const AppError(AppErrorCode.storageFailed);
    }
    return type;
  }

  Future<T> _locked<T>(Future<T> Function() work) {
    final key = p.canonicalize(directory.absolute.path);
    final queue = _queues.putIfAbsent(key, _StoreQueue.new);
    queue.operations++;
    return queue.run(() => _withFileLock(work)).whenComplete(() {
      if (--queue.operations == 0) _queues.remove(key);
    });
  }

  Future<T> _withFileLock<T>(Future<T> Function() work) async {
    RandomAccessFile? lock;
    try {
      await directory.create(recursive: true);
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const AppError(AppErrorCode.storageFailed);
      }
      final lockFile = _file('history.lock');
      await _fileType(lockFile);
      lock = await lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      return await work();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    } finally {
      await lock?.close();
    }
  }

  static _Snapshot _decode(String raw) {
    final envelope = jsonDecode(raw);
    if (envelope is! Map || envelope['version'] is! int) {
      throw const FormatException();
    }
    // A newer schema is authoritative, even alongside a readable older mirror.
    if (envelope['version'] != 1) {
      throw const AppError(AppErrorCode.storageFailed);
    }
    final records = envelope['records'];
    if (records is! List ||
        records.any((record) => record is! Map<String, dynamic>)) {
      throw const FormatException();
    }
    if (envelope['sha256'] !=
        sha256.convert(utf8.encode(jsonEncode(records))).toString()) {
      throw const FormatException();
    }
    return (raw: raw, records: records.cast<Map<String, dynamic>>());
  }

  static Future<_Snapshot> _readSnapshot(File file) async {
    // Decode off the UI isolate, including malformed UTF-8 and checksumming.
    final bytes = await file.readAsBytes();
    return Isolate.run(() => _decode(utf8.decode(bytes)));
  }

  Future<({_Snapshot? snapshot, bool primaryValid})> _current() async {
    var hasFile = false;
    for (final file in [_primary, _mirror]) {
      if (await _fileType(file) == FileSystemEntityType.notFound) continue;
      hasFile = true;
      try {
        return (
          snapshot: await _readSnapshot(file),
          primaryValid: file.path == _primary.path,
        );
      } on FormatException {
        // Interrupted/corrupt data may be recovered from the second copy.
      }
    }
    if (hasFile) throw const AppError(AppErrorCode.storageFailed);
    return (snapshot: null, primaryValid: false);
  }

  Future<List<Map<String, dynamic>>> load() => _locked(() async {
    _loaded = false;
    final current = await _current();
    _baseline = current.snapshot?.raw;
    _loaded = true;
    return current.snapshot?.records ?? [];
  });

  static String _envelope(String body) {
    final digest = sha256.convert(utf8.encode(body));
    return '{"version":1,"sha256":"$digest","records":$body}';
  }

  // Keep the isolate entry outside the locked closure: a store subclass may
  // own UI callbacks, and older snapshots need not travel with this body.
  static Future<String> _encodeBody(String body) =>
      Isolate.run(() => _envelope(body));

  Future<void> _replace(File destination, String raw) async {
    await _pending.writeAsString(raw, flush: true);
    await _pending.rename(destination.path);
  }

  /// Capture the supplied JSON projection immediately, then commit in order.
  /// A successful deletion is reflected in both copies before this completes.
  Future<void> save(List<Map<String, dynamic>> records) {
    final body = jsonEncode(records);
    return _locked(() async {
      if (!_loaded) throw const AppError(AppErrorCode.storageFailed);
      final current = await _current();
      final previous = current.snapshot?.raw;
      if (previous != _baseline) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      // An unusable mirror or staging path blocks saves but does not prevent
      // the user from opening a valid committed primary.
      await _fileType(_mirror);
      await _fileType(_pending);
      final next = await _encodeBody(body);
      try {
        // Keep an authoritative, complete old primary until the final rename.
        // This also covers first use and recovery from a damaged primary.
        if (!current.primaryValid) {
          final restored = previous ?? _envelope('[]');
          await _replace(_primary, restored);
          _baseline = restored;
        }
        await _replace(_mirror, next);
        await _replace(_primary, next);
        _baseline = next;
      } finally {
        if (await _pending.exists()) await _pending.delete();
      }
    });
  }
}
