import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';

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
  DocumentSession(this.path, this._text, this._bytes, this.hasBom);
  final String path;
  String _text;
  String get text => _text;
  Uint8List _bytes;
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
}

class DocumentStore {
  DocumentStore(this.root, this.queue, {this.replace = _replace});
  final Directory root;
  final WorkspaceQueue queue;

  /// Platform replacement boundary, injectable for interruption/failure tests.
  final Future<void> Function(File temporary, File target) replace;
  static Future<void> _replace(File temporary, File target) async {
    await temporary.rename(target.path);
  }

  /// Reject traversal, metadata paths and every symlink component.
  Future<File> resolve(String relative, {bool markdownOnly = true}) async {
    final parts = relative.split('/');
    if (p.isAbsolute(relative) ||
        relative.contains('\\') ||
        parts.any(
          (s) =>
              s.isEmpty || s == '.' || s == '..' || s.toLowerCase() == '.git',
        ) ||
        (markdownOnly &&
            ![
              '.md',
              '.markdown',
            ].contains(p.extension(relative).toLowerCase()))) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    var current = root.absolute.path;
    if (await FileSystemEntity.type(current, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    for (var i = 0; i < parts.length; i++) {
      current = p.join(current, parts[i]);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link ||
          (i < parts.length - 1 && type != FileSystemEntityType.directory) ||
          (i == parts.length - 1 &&
              type != FileSystemEntityType.file &&
              type != FileSystemEntityType.notFound)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
    }
    return File(current);
  }

  Future<DocumentSession> open(String relative) async {
    try {
      final bytes = await (await resolve(relative)).readAsBytes();
      final bom =
          bytes.length >= 3 &&
          bytes[0] == 239 &&
          bytes[1] == 187 &&
          bytes[2] == 191;
      final text = utf8.decode(bom ? bytes.sublist(3) : bytes);
      return DocumentSession(relative, text, bytes, bom);
    } on AppError {
      rethrow;
    } on FormatException {
      throw const AppError(AppErrorCode.unsupportedEncoding);
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<void> save(DocumentSession session) => queue.run(() async {
    final text = session.text;
    final revision = session.revision;
    File? temporary;
    try {
      final file = await resolve(session.path);
      if (!listEquals(await file.readAsBytes(), session._bytes)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      if (!session.dirty) return;
      final bytes = Uint8List.fromList([
        if (session.hasBom) ...[239, 187, 191],
        ...utf8.encode(text),
      ]);
      // Exclusive temporary directory prevents clobbering a pre-existing file.
      final tempDir = await file.parent.createTemp('.starmd-save-');
      temporary = File(p.join(tempDir.path, 'content'));
      await temporary.writeAsBytes(bytes, flush: true);
      await resolve(session.path);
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
        if (await temporary.exists()) await temporary.delete();
        if (await temporary.parent.exists()) await temporary.parent.delete();
      }
    }
  });

  Future<List<String>> list() async {
    final paths = <String>[];
    Future<void> visit(Directory dir, String prefix) async {
      await for (final entry in dir.list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (name == '.git' || name.startsWith('.starmd-save-')) continue;
        final relative = '$prefix$name';
        if (entry is Directory) {
          await visit(entry, '$relative/');
        }
        if (entry is File &&
            ['.md', '.markdown'].contains(p.extension(name).toLowerCase())) {
          paths.add(relative);
        }
      }
    }

    await visit(root, '');
    paths.sort();
    return List.unmodifiable(paths);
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
  Future<String> import(String name, List<int> bytes) => queue.run(() async {
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    var relative = name;
    var counter = 1;
    while (await (await resolve(relative)).exists()) {
      relative = '$base (${counter++})$ext';
    }
    try {
      await (await resolve(relative)).writeAsBytes(bytes, flush: true);
      return relative;
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });
}
