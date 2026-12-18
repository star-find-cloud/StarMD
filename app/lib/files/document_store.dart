import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'platform_files.dart' show filesChannel;
import 'workspace_file_mode.dart';
import 'workspace_move.dart';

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
  DocumentSession(this._path, this._text, this._bytes, this._hasBom)
    : _baselineText = _text;

  /// A clean UTF-8 snapshot. The caller retains ownership of [bytes].
  /// Restoring this snapshot requires a separate, reviewed disk baseline.
  factory DocumentSession.fromBytes(String path, Uint8List bytes) =>
      DocumentSession._decode(path, Uint8List.fromList(bytes));

  factory DocumentSession._decode(String path, Uint8List bytes) {
    final bom =
        bytes.length >= 3 &&
        bytes[0] == 239 &&
        bytes[1] == 187 &&
        bytes[2] == 191;
    try {
      // The UTF-8 decoder already skips one BOM. A second U+FEFF is content.
      return DocumentSession(path, utf8.decode(bytes), bytes, bom);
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
  String _baselineText;
  String get text => _text;
  Uint8List _bytes;

  /// Copy of the exact disk baseline; caller owns this recovery snapshot.
  Uint8List get baselineBytes => Uint8List.fromList(_bytes);
  bool _hasBom;
  int _externalGeneration = 0;
  bool get hasBom => _hasBom;
  int revision = 0;
  int savedRevision = 0;
  bool get dirty => revision != savedRevision;

  /// Compare exact on-disk versions, including BOM and original newlines.
  bool sameBaseline(DocumentSession disk) => listEquals(_bytes, disk._bytes);

  /// Adopt a verified on-disk version without editing or writing the document.
  /// Returns false if the snapshot is edited, unrelated or differs in text.
  bool acceptMatchingDisk(DocumentSession disk) {
    if (disk.path != path || disk.dirty || disk.text != text) return false;
    if (dirty || !sameBaseline(disk)) {
      _externalGeneration++;
      _hasBom = disk.hasBom;
      _saved(disk.baselineBytes, revision, disk.text);
    }
    return true;
  }

  void edit(String value) {
    if (value == text) return;
    _text = value;
    revision++;
    if (value == _baselineText) savedRevision = revision;
    notifyListeners();
  }

  void _saved(Uint8List bytes, int writtenRevision, String writtenText) {
    _bytes = bytes;
    _baselineText = writtenText;
    savedRevision = text == writtenText ? revision : writtenRevision;
    notifyListeners();
  }

  void _renamed(String path) {
    _path = path;
    notifyListeners();
  }
}

/// Freeze user intent before entering the shared file/Git queue. Session
/// baselines are replaced on save, never mutated in place.
class _SaveSnapshot {
  _SaveSnapshot(DocumentSession session, DocumentSession? reviewedDisk)
    : path = session.path,
      text = session.text,
      revision = session.revision,
      generation = session._externalGeneration,
      reviewed = reviewedDisk?._bytes,
      bytes = session.dirty ? session._encode() : session._bytes {
    if (reviewedDisk != null &&
        (reviewedDisk.path != path || reviewedDisk.dirty)) {
      throw const AppError(AppErrorCode.editorChanged);
    }
  }

  final String path;
  final String text;
  final int revision;
  final int generation;
  final Uint8List? reviewed;
  final Uint8List bytes;

  // Earlier saves on the same queue can advance the local baseline. A disk
  // adoption, unlike those writes, invalidates requests made before it.
  Uint8List verify(DocumentSession session, Uint8List? disk) {
    if (session.path != path || session._externalGeneration != generation) {
      throw const AppError(AppErrorCode.editorChanged);
    }
    final expected = reviewed ?? session._bytes;
    if (!listEquals(disk, expected)) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
    return expected;
  }

  bool needsWrite(DocumentSession session) =>
      reviewed != null || text != session._baselineText;
}

class WorkspaceListing {
  WorkspaceListing(
    List<String> files,
    List<String> directories,
    List<String> emptyDirectories, {
    this.incomplete = false,
  }) : files = List.unmodifiable(files),
       directories = List.unmodifiable(directories),
       emptyDirectories = List.unmodifiable(emptyDirectories);
  final List<String> files;
  final List<String> directories;
  final List<String> emptyDirectories;
  final bool incomplete;
}

/// Direct children, sorted by workspace-relative path. [isEmpty] includes
/// non-Markdown and hidden entries when checking for physical emptiness.
class DirectoryPage {
  DirectoryPage(
    List<String> directories,
    List<String> files,
    this.isEmpty, {
    List<String> resourceFiles = const [],
  }) : directories = List.unmodifiable(directories),
       files = List.unmodifiable(files),
       resourceFiles = List.unmodifiable(resourceFiles);

  final List<String> directories;
  final List<String> files;
  final List<String> resourceFiles;
  late final List<String> browsableFiles = resourceFiles.isEmpty
      ? files
      : List.unmodifiable([...files, ...resourceFiles]..sort());
  final bool isEmpty;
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

  /// Git-tracked metadata used by the Wiki snapshot and merge flows.
  static const wikiSnapshotPath = '.starmd/wiki.sqlite';

  static bool isInternalDirectoryName(String name) =>
      name.toLowerCase() == '.starmd';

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

  /// Validate the same project boundary even when a reference is missing.
  /// Callers use this to inspect local resources, never to authorize writes.
  Future<File> resolveLocalReference(String relative) async =>
      File(await _resolve(relative, allowMissingParents: true, anyKind: true));

  /// Git may stage a tracked deletion after its parent directory is removed.
  /// This validates a path only; it never creates missing directories.
  Future<void> validateRepositoryPath(String relative) async {
    await _resolve(relative, allowMissingParents: true);
  }

  /// Checks a workspace-relative tool path without following links or creating
  /// missing components. The empty path is the already selected workspace.
  Future<FileSystemEntityType> inspectWorkspacePath(String relative) async {
    if (relative.isEmpty) {
      await _validateRoot();
      return FileSystemEntityType.directory;
    }
    final path = await _resolve(
      relative,
      anyKind: true,
      allowMissingParents: true,
    );
    return FileSystemEntity.type(path, followLinks: false);
  }

  Future<Directory> resolveDirectory(String relative) async {
    if (relative.isEmpty) {
      await _validateRoot();
      return root;
    }
    return Directory(await _resolve(relative, directory: true));
  }

  Future<void> _validateRoot() async {
    if (p.split(root.absolute.path).any(isInternalDirectoryName) ||
        await FileSystemEntity.type(root.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(await root.resolveSymbolicLinks(), root.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }

  /// Lexical validation shared by the workspace index and file resolution.
  /// [legacyDraft] only identifies private recovery records written before
  /// the metadata directory was reserved. It does not grant file access.
  static bool validRelativePath(
    String relative, {
    bool markdownOnly = false,
    bool legacyDraft = false,
  }) =>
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
                    (!legacyDraft && isInternalDirectoryName(s)) ||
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
    bool anyKind = false,
  }) async {
    final wikiSnapshot =
        !anyKind && !directory && !markdownOnly && relative == wikiSnapshotPath;
    if (!wikiSnapshot &&
        !validRelativePath(relative, markdownOnly: markdownOnly)) {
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
              !anyKind &&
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

  /// Create a worktree directory under an existing parent. [beforeWrite] can
  /// stop the queued operation by throwing immediately before creation.
  /// Tool and recovery callers check their version and record the effect in
  /// the same queue as the write. [mode] restores the original POSIX bits.
  Future<void> createDirectory(
    String relative, {
    Future<void> Function()? check,
    void Function()? beforeWrite,
    Future<void> Function()? applied,
    int? mode,
  }) => queue.run(() async {
    try {
      final target = await resolveDirectory(relative);
      if (await target.exists()) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      if (check != null) await check();
      beforeWrite?.call();
      await target.create();
      setWorkspaceFileMode(target.path, mode);
      if (applied != null) await applied();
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
  ) async {
    if (!validRelativePath(relative) ||
        !validRelativePath(name) ||
        name.contains('/')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final next = relative.substring(0, relative.lastIndexOf('/') + 1) + name;
    if (relative == next) return;
    await moveDirectory(relative, next, openDocuments);
  }

  /// Move a worktree directory to the final workspace-relative [destination].
  /// Its parent must exist. A successful move rekeys the supplied descendant
  /// sessions while retaining their edits and disk baselines. [beforeWrite]
  /// can stop the queued operation by throwing immediately before the move.
  Future<void> moveDirectory(
    String relative,
    String destination,
    Iterable<DocumentSession> sessions, {
    Future<void> Function()? check,
    void Function()? beforeWrite,
    Future<void> Function()? applied,
  }) => queue.run(() async {
    if (!validRelativePath(relative) || !validRelativePath(destination)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    try {
      final original = await resolveDirectory(relative);
      final separator = destination.lastIndexOf('/');
      final parent = await resolveDirectory(
        separator < 0 ? '' : destination.substring(0, separator),
      );
      final target = p.join(
        parent.absolute.path,
        destination.substring(separator + 1),
      );
      if (p.isWithin(original.path, target) ||
          !await original.exists() ||
          !await parent.exists()) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final type = await FileSystemEntity.type(target, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          !(type == FileSystemEntityType.directory &&
              Platform.isWindows &&
              relative != destination &&
              p.equals(original.path, target) &&
              await FileSystemEntity.identical(original.path, target))) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      if (check != null) await check();
      beforeWrite?.call();
      await moveWorkspaceEntry(original, target);
      if (applied != null) await applied();
      final affected = sessions.where((session) {
        return validRelativePath(session.path) &&
            p.isWithin(original.path, p.join(root.absolute.path, session.path));
      }).toSet();
      for (final session in affected) {
        session._renamed(
          '$destination${session.path.substring(relative.length)}',
        );
      }
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  /// Rename only the worktree file. Preserve the session and its edit history.
  Future<void> rename(
    DocumentSession session,
    String target, {
    bool allowCaseOnly = false,
    Future<void> Function()? check,
    void Function()? beforeWrite,
    Future<void> Function()? applied,
  }) => queue.run(() async {
    try {
      final original = await _unchanged(session);
      if (session.path == target) return;
      final destination = await resolve(target);
      if (await destination.exists() &&
          !(allowCaseOnly &&
              Platform.isWindows &&
              p.equals(original.path, destination.path) &&
              await FileSystemEntity.identical(
                original.path,
                destination.path,
              ))) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      if (check != null) await check();
      beforeWrite?.call();
      await moveWorkspaceEntry(original, destination.path);
      session._renamed(target);
      if (applied != null) await applied();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  /// Delete a confirmed, unchanged file; never recursively remove a directory.
  Future<void> delete(
    DocumentSession session, {
    void Function()? beforeWrite,
  }) => queue.run(() async {
    try {
      final file = await _unchanged(session);
      beforeWrite?.call();
      await file.delete();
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

  /// Save the revision requested now. After explicit overwrite confirmation,
  /// [reviewedDisk] replaces the expected bytes for this operation only.
  /// [beforeReplace] receives the verified disk bytes inside [queue]. It must
  /// not re-enter the queue. An error aborts replacement.
  Future<SaveOutcome> save(
    DocumentSession session, {
    DocumentSession? reviewedDisk,
    bool Function()? stillCurrent,
    Future<void> Function(Uint8List bytes)? beforeReplace,
  }) => _save(
    session,
    session.path,
    reviewedDisk: reviewedDisk,
    stillCurrent: stillCurrent,
    beforeReplace: beforeReplace,
  );

  Future<SaveOutcome> _save(
    DocumentSession session,
    String relative, {
    int? limitBytes,
    DocumentSession? reviewedDisk,
    bool Function()? stillCurrent,
    Future<void> Function(Uint8List bytes)? beforeReplace,
  }) async {
    final snapshot = _SaveSnapshot(session, reviewedDisk);
    void checkRequest() {
      if (stillCurrent != null && !stillCurrent()) {
        throw const AppError(AppErrorCode.operationCancelled);
      }
    }

    return queue.run(() async {
      checkRequest();
      final bytes = snapshot.bytes;
      if (limitBytes != null && bytes.length > limitBytes) {
        throw const AppError(AppErrorCode.linkedDocumentTooLarge);
      }
      File? temporary;
      var cleanupFailed = false;
      try {
        final file = await resolve(relative);
        final current = await file.readAsBytes();
        snapshot.verify(session, current);
        if (!snapshot.needsWrite(session)) return const SaveOutcome();
        // Exclusive temporary directory prevents clobbering a pre-existing file.
        final tempDir = await file.parent.createTemp('.starmd-save-');
        temporary = File(p.join(tempDir.path, 'content'));
        await temporary.writeAsBytes(bytes, flush: true);
        if (beforeReplace != null) {
          checkRequest();
          await beforeReplace(current);
        }
        await resolve(relative);
        snapshot.verify(session, await file.readAsBytes());
        checkRequest();
        // Android/POSIX rename replaces atomically; never delete the target first.
        await replace(temporary, file);
        session._saved(bytes, snapshot.revision, snapshot.text);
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
  }

  /// Write checked tool/recovery bytes at a regular workspace path. The
  /// caller supplies the per-path baseline check and journals each actual
  /// effect before releasing its mutation lock.
  Future<void> replaceWorkspaceBytes(
    String relative,
    List<int> bytes, {
    required bool createParents,
    required bool existed,
    int? mode,
    required Future<void> Function() check,
    required void Function() dispatch,
    void Function(String physicalPath)? prepared,
    Future<void> Function()? applied,
  }) => queue.run(() async {
    final target = File(
      p.joinAll([root.absolute.path, ...relative.split('/')]),
    );
    final kind = await inspectWorkspacePath(relative);
    if (kind != FileSystemEntityType.file &&
        kind != FileSystemEntityType.notFound) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    await check();
    final permissions = Platform.isWindows
        ? null
        : mode ?? (existed ? (await target.stat()).mode & 511 : null);
    if (createParents) {
      dispatch();
      await target.parent.create(recursive: true);
    }
    final staging = await target.parent.createTemp('.starmd-save-');
    final temporary = File(p.join(staging.path, 'content'));
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      setWorkspaceFileMode(temporary.path, permissions);
      await check();
      dispatch();
      prepared?.call(temporary.path);
      if (existed) {
        await replace(temporary, target);
      } else if (!tryExclusiveWorkspaceMove(temporary.path, target.path)) {
        // Exclusive creation cannot replace a file that appeared after the
        // absence check. A failed write can leave an uncertain physical effect.
        await target.create(exclusive: true);
        prepared?.call(target.path);
        if (bytes.isNotEmpty) {
          final output = await target.open(mode: FileMode.append);
          try {
            setWorkspaceFileMode(target.path, permissions);
            await output.writeFrom(bytes);
            await output.flush();
          } finally {
            await output.close();
          }
        } else {
          setWorkspaceFileMode(target.path, permissions);
        }
      }
      if (applied != null) await applied();
    } finally {
      try {
        await cleanup(staging);
      } on FileSystemException {
        // Temporary cleanup does not change whether the worktree write applied.
      }
    }
  });

  /// Remove one existing regular file after its checked baseline.
  Future<void> removeWorkspaceFile(
    String relative, {
    required Future<void> Function() check,
    required void Function() dispatch,
    Future<void> Function()? applied,
  }) => queue.run(() async {
    if (await inspectWorkspacePath(relative) != FileSystemEntityType.file) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
    await check();
    dispatch();
    await File(p.joinAll([root.absolute.path, ...relative.split('/')]))
        .delete();
    if (applied != null) await applied();
  });

  /// Remove exactly one checked, empty directory. A later or unlisted child
  /// makes this operation fail instead of being removed recursively.
  Future<void> removeWorkspaceDirectory(
    String relative, {
    required Future<void> Function() check,
    required void Function() dispatch,
    required Future<void> Function() applied,
  }) => queue.run(() async {
    final directory = await resolveDirectory(relative);
    await check();
    dispatch();
    await directory.delete();
    await applied();
  });

  /// Distinguish two spellings of one directory entry from two distinct
  /// hard links to the same inode before planning a case-only move.
  Future<bool> sameFileCaseAlias(String from, String to) async {
    if (from == to ||
        from.toLowerCase() != to.toLowerCase() ||
        await inspectWorkspacePath(from) != FileSystemEntityType.file ||
        await inspectWorkspacePath(to) != FileSystemEntityType.file) {
      return false;
    }
    final before = File(p.joinAll([root.absolute.path, ...from.split('/')]));
    final after = File(p.joinAll([root.absolute.path, ...to.split('/')]));
    if (!await FileSystemEntity.identical(before.path, after.path) ||
        !await FileSystemEntity.identical(
          before.parent.path,
          after.parent.path,
        )) {
      return false;
    }
    final oldName = p.basename(before.path), newName = p.basename(after.path);
    if (oldName == newName) return true;
    var matchingEntries = 0;
    await for (final entry in before.parent.list(followLinks: false)) {
      final name = p.basename(entry.path);
      if ((name == oldName || name == newName) && ++matchingEntries > 1) {
        return false;
      }
    }
    return true;
  }

  /// Change a regular file's own spelling on a case-folding filesystem,
  /// without ever unlinking an alias of the same file.
  Future<void> renameWorkspaceFileCase(
    String from,
    String to, {
    required Future<void> Function() check,
    required void Function() dispatch,
    Future<void> Function()? applied,
  }) => queue.run(() async {
    final before = File(p.joinAll([root.absolute.path, ...from.split('/')]));
    final after = File(p.joinAll([root.absolute.path, ...to.split('/')]));
    if (!await sameFileCaseAlias(from, to)) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
    await check();
    dispatch();
    if (p.basename(before.path) != p.basename(after.path)) {
      await before.rename(after.path);
      final expected = p.basename(after.path);
      if (!await after.parent
          .list(followLinks: false)
          .any((entry) => p.basename(entry.path) == expected)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
    }
    if (applied != null) await applied();
  });

  Future<List<String>> list() async => (await scan()).files;

  /// Restore only a missing local file in its existing parent directory.
  /// Freeze [bytes] before queuing and never truncate a concurrently created file.
  Future<void> restoreMissing(
    String path,
    Uint8List bytes, {
    required bool Function() stillCurrent,
  }) {
    final snapshot = Uint8List.fromList(bytes);
    return queue.run(() async {
      try {
        final target = await resolve(path);
        if (!stillCurrent()) {
          throw const AppError(AppErrorCode.operationCancelled);
        }
        await target.create(exclusive: true);
        if (snapshot.isEmpty) return;
        // Open without truncation in case an external writer has already
        // populated our newly created file.
        final output = await (await resolve(path))
            .open(mode: FileMode.writeOnlyAppend);
        try {
          if (await output.length() != 0) {
            throw const AppError(AppErrorCode.fileChangedExternally);
          }
          await output.writeFrom(snapshot);
          await output.flush();
        } finally {
          await output.close();
        }
      } on PathExistsException {
        throw const AppError(AppErrorCode.fileChangedExternally);
      } on FileSystemException {
        throw const AppError(AppErrorCode.storageFailed);
      }
    });
  }

  @protected
  Stream<FileSystemEntity> listEntries(Directory directory) =>
      directory.list(followLinks: false);

  /// Enumerate this directory only, without opening documents or following
  /// links. An inaccessible directory fails without publishing partial entries.
  Future<DirectoryPage> listDirectory(
    String relative, {
    bool Function(String absolutePath)? excludeDirectory,
  }) async {
    try {
      final directory = await resolveDirectory(relative);
      if (excludeDirectory?.call(directory.absolute.path) ?? false) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final files = <String>[];
      final resources = <String>[];
      final directories = <String>[];
      var empty = true;
      final prefix = relative.isEmpty ? '' : '$relative/';
      await for (final entry in listEntries(directory)) {
        empty = false;
        final name = p.basename(entry.path);
        if (!validRelativePath(name)) continue;
        if (entry is Directory) {
          if (excludeDirectory?.call(entry.absolute.path) ?? false) continue;
          directories.add('$prefix$name');
        } else if (entry is File) {
          final path = '$prefix$name';
          switch (p.extension(name).toLowerCase()) {
            case '.md' || '.markdown':
              files.add(path);
            case '.html' || '.js':
              if (!(excludeDirectory?.call(entry.absolute.path) ?? false)) {
                resources.add(path);
              }
          }
        }
      }
      return DirectoryPage(
        directories..sort(),
        files..sort(),
        empty,
        resourceFiles: resources..sort(),
      );
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  /// Browsing may skip inaccessible descendants. The root and callers that
  /// require a complete inventory (including Wiki) always fail closed.
  Future<WorkspaceListing> scan({
    bool Function(String)? excludeDirectory,
    bool allowPartial = false,
  }) async {
    var incomplete = false;
    final paths = <String>[];
    final directories = <String>[];
    final emptyDirectories = <String>[];
    Future<void> visit(Directory dir, String prefix) async {
      var empty = true;
      await for (final entry in listEntries(dir)) {
        empty = false;
        final name = p.basename(entry.path);
        if (!validRelativePath(name)) continue;
        final relative = '$prefix$name';
        if (entry is Directory) {
          if (excludeDirectory?.call(entry.absolute.path) ?? false) continue;
          try {
            await visit(entry, '$relative/');
            directories.add(relative);
          } on FileSystemException {
            if (!allowPartial) rethrow;
            incomplete = true;
          }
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
    return WorkspaceListing(
      paths,
      directories,
      emptyDirectories,
      incomplete: incomplete,
    );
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

  /// Create the exact Markdown path requested by a tool, without the import
  /// suffix policy. Recheck the active grant inside the workspace queue.
  Future<void> createEmptyMarkdown(
    String path, {
    required void Function() beforeWrite,
  }) => queue.run(() async {
    try {
      final target = await resolve(path);
      if (await target.exists()) {
        throw const AppError(AppErrorCode.pathAlreadyExists);
      }
      beforeWrite();
      await target.create(exclusive: true);
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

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
