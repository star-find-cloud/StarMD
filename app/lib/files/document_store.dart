import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'platform_files.dart' show filesChannel;

part 'linked_documents.dart';

/// One queue is shared by file saves and Git mutations for this workspace.
class WorkspaceQueue {
  Future<void> _tail = Future.value();
  Future<T> run<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

class DocumentSession extends ChangeNotifier {
  DocumentSession(this._path, this._text, this._bytes, this.hasBom);
  factory DocumentSession._decode(String path, Uint8List bytes) {
    final bom =
        bytes.length >= 3 &&
        bytes[0] == 239 &&
        bytes[1] == 187 &&
        bytes[2] == 191;
    try {
      return DocumentSession(
        path,
        utf8.decode(bom ? bytes.sublist(3) : bytes),
        bytes,
        bom,
      );
    } on FormatException {
      throw const AppError(AppErrorCode.unsupportedEncoding);
    }
  }
  Uint8List _encode() => Uint8List.fromList([
    if (hasBom) ...[239, 187, 191],
    ...utf8.encode(text),
  ]);
  String _path;
  String get path => _path;
  String _text;
  String get text => _text;
  Uint8List _bytes;

  /// Copy of the exact disk baseline; caller owns this recovery snapshot.
  Uint8List get baselineBytes => Uint8List.fromList(_bytes);
  final bool hasBom;
  int revision = 0;
  int savedRevision = 0;
  bool get dirty => revision != savedRevision;
  void edit(String value) {
    if (value == text) return;
    _text = value;
    revision++;
    notifyListeners();
  }

  void _saved(Uint8List bytes, int revision) {
    _bytes = bytes;
    savedRevision = revision;
    notifyListeners();
  }

  void _renamed(String path) {
    _path = path;
    notifyListeners();
  }
}

class WorkspaceListing {
  WorkspaceListing(
    List<String> files,
    List<String> directories,
    List<String> emptyDirectories,
  ) : files = List.unmodifiable(files),
      directories = List.unmodifiable(directories),
      emptyDirectories = List.unmodifiable(emptyDirectories);
  final List<String> files;
  final List<String> directories;
  final List<String> emptyDirectories;
}

class DocumentStore {
  DocumentStore(
    this.root,
    this.queue, {
    this.replace = _replace,
    this.cleanup = _cleanup,
  });
  final Directory root;
  final WorkspaceQueue queue;

  /// Platform replacement boundary, injectable for interruption/failure tests.
  final Future<void> Function(File temporary, File target) replace;
  final Future<void> Function(Directory temporary) cleanup;
  static Future<void> _cleanup(Directory directory) async {
    final file = File(p.join(directory.path, 'content'));
    if (await file.exists()) await file.delete();
    if (await directory.exists()) await directory.delete();
  }

  static Future<void> _replace(File temporary, File target) async {
    await temporary.rename(target.path);
  }

  /// Reject traversal, metadata paths and every symlink component.
  Future<File> resolve(String relative, {bool markdownOnly = true}) async =>
      File(await _resolve(relative, markdownOnly: markdownOnly));

  /// Git may stage a tracked deletion after its parent directory is removed.
  /// This validates a path only; it never creates missing directories.
  Future<void> validateRepositoryPath(String relative) async {
    await _resolve(relative, allowMissingParents: true);
  }

  Future<Directory> resolveDirectory(String relative) async {
    if (relative.isEmpty) {
      await _validateRoot();
      return root;
    }
    return Directory(await _resolve(relative, directory: true));
  }

  Future<void> _validateRoot() async {
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(await root.resolveSymbolicLinks(), root.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }

  /// Lexical validation shared by the workspace index and file resolution.
  static bool validRelativePath(String relative, {bool markdownOnly = false}) =>
      !(p.isAbsolute(relative) ||
          relative.contains('\\') ||
          relative
              .split('/')
              .any(
                (s) =>
                    s.isEmpty ||
                    s == '.' ||
                    s == '..' ||
                    s.toLowerCase() == '.git' ||
                    s.toLowerCase().startsWith('.starmd-') ||
                    s.endsWith('.') ||
                    s.endsWith(' ') ||
                    RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(s) ||
                    RegExp(
                      r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
                      caseSensitive: false,
                    ).hasMatch(s),
              ) ||
          (markdownOnly &&
              ![
                '.md',
                '.markdown',
              ].contains(p.extension(relative).toLowerCase())));

  Future<String> _resolve(
    String relative, {
    bool markdownOnly = false,
    bool directory = false,
    bool allowMissingParents = false,
  }) async {
    if (!validRelativePath(relative, markdownOnly: markdownOnly)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final parts = relative.split('/');
    var current = root.absolute.path;
    await _validateRoot();
    for (var i = 0; i < parts.length; i++) {
      current = p.join(current, parts[i]);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link ||
          (i < parts.length - 1 &&
              type != FileSystemEntityType.directory &&
              !(allowMissingParents &&
                  type == FileSystemEntityType.notFound)) ||
          (i == parts.length - 1 &&
              type !=
                  (directory
                      ? FileSystemEntityType.directory
                      : FileSystemEntityType.file) &&
              type != FileSystemEntityType.notFound)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
    }
    return current;
  }

  Future<void> createDirectory(String relative) => queue.run(() async {
    try {
      final target = await resolveDirectory(relative);
      if (await target.exists()) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      await target.create();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  Future<File> _unchanged(DocumentSession session) async {
    if (session.dirty) throw const AppError(AppErrorCode.unsavedDocuments);
    final file = await resolve(session.path);
    if (!listEquals(await file.readAsBytes(), session._bytes)) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
    return file;
  }

  Future<void> renameDirectory(
    String relative,
    String name,
    Iterable<DocumentSession> openDocuments,
  ) => queue.run(() async {
    if (!validRelativePath(relative) ||
        !validRelativePath(name) ||
        name.contains('/')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final next = relative.substring(0, relative.lastIndexOf('/') + 1) + name;
    if (relative == next) return;
    try {
      final original = await resolveDirectory(relative);
      final destination = Directory(p.join(original.parent.path, name));
      final type = await FileSystemEntity.type(
        destination.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          !(Platform.isWindows &&
              p.equals(original.path, destination.path) &&
              await FileSystemEntity.identical(
                original.path,
                destination.path,
              ))) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      await original.rename(destination.path);
      for (final session in openDocuments) {
        if (session.path.startsWith('$relative/')) {
          session._renamed('$next${session.path.substring(relative.length)}');
        }
      }
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  /// Rename only the worktree file. Preserve the session and its edit history.
  Future<void> rename(DocumentSession session, String target) =>
      queue.run(() async {
        try {
          final original = await _unchanged(session);
          if (session.path == target) return;
          final destination = await resolve(target);
          if (await destination.exists()) {
            throw const AppError(AppErrorCode.pathAlreadyExists);
          }
          await original.rename(destination.path);
          session._renamed(target);
        } on FileSystemException {
          throw const AppError(AppErrorCode.storageFailed);
        }
      });

  /// Delete a confirmed, unchanged file; never recursively remove a directory.
  Future<void> delete(DocumentSession session) => queue.run(() async {
    try {
      await (await _unchanged(session)).delete();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  Future<DocumentSession> open(String relative) async {
    try {
      final bytes = await (await resolve(relative)).readAsBytes();
      return DocumentSession._decode(relative, bytes);
    } on AppError {
      rethrow;
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<SaveOutcome> save(DocumentSession session) =>
      _save(session, session.path);

  Future<SaveOutcome> _save(
    DocumentSession session,
    String relative, {
    int? limitBytes,
  }) => queue.run(() async {
    final bytes = session._encode();
    if (limitBytes != null && bytes.length > limitBytes) {
      throw const AppError(AppErrorCode.linkedDocumentTooLarge);
    }
    final revision = session.revision;
    final dirty = session.dirty;
    File? temporary;
    var cleanupFailed = false;
    try {
      final file = await resolve(relative);
      if (!listEquals(await file.readAsBytes(), session._bytes)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      if (!dirty) return const SaveOutcome();
      // Exclusive temporary directory prevents clobbering a pre-existing file.
      final tempDir = await file.parent.createTemp('.starmd-save-');
      temporary = File(p.join(tempDir.path, 'content'));
      await temporary.writeAsBytes(bytes, flush: true);
      await resolve(relative);
      if (!listEquals(await file.readAsBytes(), session._bytes)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      // Android/POSIX rename replaces atomically; never delete the target first.
      await replace(temporary, file);
      session._saved(bytes, revision);
    } on AppError {
      rethrow;
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    } finally {
      if (temporary != null) {
        try {
          await cleanup(temporary.parent);
        } on FileSystemException {
          // Keep the original failure, or report cleanup separately after a
          // successful replacement. The saved revision remains authoritative.
          cleanupFailed = true;
        }
      }
    }
    return SaveOutcome(cleanupFailed: cleanupFailed);
  });

  Future<List<String>> list() async => (await scan()).files;

  Future<WorkspaceListing> scan({
    bool Function(String)? excludeDirectory,
  }) async {
    final paths = <String>[];
    final directories = <String>[];
    final emptyDirectories = <String>[];
    Future<void> visit(Directory dir, String prefix) async {
      var empty = true;
      await for (final entry in dir.list(followLinks: false)) {
        empty = false;
        final name = p.basename(entry.path);
        if (!validRelativePath(name)) continue;
        final relative = '$prefix$name';
        if (entry is Directory) {
          if (excludeDirectory?.call(entry.absolute.path) ?? false) continue;
          directories.add(relative);
          await visit(entry, '$relative/');
        }
        if (entry is File &&
            ['.md', '.markdown'].contains(p.extension(name).toLowerCase())) {
          paths.add(relative);
        }
      }
      if (empty && prefix.isNotEmpty) emptyDirectories.add(prefix);
    }

    try {
      await _validateRoot();
      await visit(root, '');
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
    paths.sort();
    directories.sort();
    return WorkspaceListing(paths, directories, emptyDirectories);
  }

  Future<String> preview(String path) async {
    final handle = await (await resolve(path)).open();
    try {
      return utf8
          .decode(await handle.read(512), allowMalformed: true)
          .replaceFirst('\uFEFF', '')
          .split(RegExp(r'\r\n|\r|\n'))
          .take(3)
          .join('\n');
    } finally {
      await handle.close();
    }
  }

  /// Import bytes unchanged. Duplicate names receive a suffix; never overwrite.
  Future<String> import(String name, List<int> bytes) =>
      _createFile(name, bytes, markdownOnly: true);

  Future<String> createDocument(String relative) {
    if (!validRelativePath(relative)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return _createFile(
      p.posix.extension(relative).isEmpty ? '$relative.md' : relative,
      const [],
      markdownOnly: false,
    );
  }

  Future<String> _createFile(
    String name,
    List<int> bytes, {
    required bool markdownOnly,
  }) => queue.run(() async {
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    final parent = p.posix.dirname(name);
    var relative = name;
    var counter = 1;
    while (await (await resolve(
      relative,
      markdownOnly: markdownOnly,
    )).exists()) {
      final nextName = '$base (${counter++})$ext';
      relative = parent == '.' ? nextName : p.posix.join(parent, nextName);
    }
    try {
      final target = await resolve(relative, markdownOnly: markdownOnly);
      await target.create(exclusive: true);
      await target.writeAsBytes(bytes, flush: true);
      return relative;
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });
}

class SaveOutcome {
  const SaveOutcome({this.cleanupFailed = false});
  final bool cleanupFailed;
}
