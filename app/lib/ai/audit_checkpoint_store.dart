import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart' show WorkspaceQueue;

class _CheckpointQueue extends WorkspaceQueue {
  int operations = 0;
}

/// Application-private atomic checkpoint storage for resumable semantic audits.
/// Stores only structured checkpoint metadata with SHA-256 integrity, never
/// credentials or full document copies.
class AuditCheckpointStore {
  AuditCheckpointStore(this.directory);
  final Directory directory;

  static final _queues = <String, _CheckpointQueue>{};

  static String normalizePrompt(String prompt) =>
      prompt.trim().replaceAll(RegExp(r'\s+'), ' ');

  static String promptHash(String prompt) =>
      sha256.convert(utf8.encode(normalizePrompt(prompt))).toString();

  static String keyFor({
    required String workspaceRoot,
    required String relativePath,
    required int start,
    required int end,
    String prompt = '',
  }) => sha256
      .convert(
        utf8.encode(
          '${p.canonicalize(workspaceRoot)}\n$relativePath\n$start:$end\n${promptHash(prompt)}',
        ),
      )
      .toString();

  File _file(String name) => File(p.join(directory.path, name));
  File _checkpointFile(String key) => _file('$key.json');
  File _pendingFile(String key) => _file('$key.pending');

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
    final queue = _queues.putIfAbsent(key, _CheckpointQueue.new);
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
      final lockFile = _file('audit.lock');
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

  /// Loads and verifies a stored checkpoint. Returns null if absent, corrupt,
  /// checksum-mismatched or using an unknown envelope version.
  Future<Map<String, dynamic>?> load(String key) => _locked(() async {
    final file = _checkpointFile(key);
    if (await _fileType(file) == FileSystemEntityType.notFound) return null;
    try {
      final raw = utf8.decode(await file.readAsBytes());
      final envelope = jsonDecode(raw);
      if (envelope is! Map ||
          envelope['version'] != 1 ||
          envelope['checkpoint'] is! Map<String, dynamic>) {
        return null;
      }
      final checkpoint = envelope['checkpoint'] as Map<String, dynamic>;
      final digest = sha256
          .convert(utf8.encode(jsonEncode(checkpoint)))
          .toString();
      if (envelope['sha256'] != digest) return null;
      return checkpoint;
    } catch (_) {
      return null;
    }
  });

  /// Atomically writes [checkpoint] using a temporary file and rename.
  Future<void> save(String key, Map<String, Object?> checkpoint) =>
      _locked(() async {
        final destination = _checkpointFile(key);
        final pending = _pendingFile(key);
        await _fileType(destination);
        await _fileType(pending);
        final body = jsonEncode(checkpoint);
        final digest = sha256.convert(utf8.encode(body)).toString();
        final envelope = '{"version":1,"sha256":"$digest","checkpoint":$body}';
        try {
          await pending.writeAsString(envelope, flush: true);
          await pending.rename(destination.path);
        } finally {
          if (await pending.exists()) await pending.delete();
        }
      });

  /// Removes a completed or invalidated checkpoint if present.
  Future<void> delete(String key) => _locked(() async {
    final file = _checkpointFile(key);
    if (await _fileType(file) != FileSystemEntityType.notFound) {
      await file.delete();
    }
  });
}
