import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../../files/document_store.dart';
import 'workspace_file_identity.dart';

/// One workspace path at a checked point in time. A directory owns no child
/// data. Its empty blob is distinguished from a zero-byte file by [directory].
final class WorkspaceFileImage {
  const WorkspaceFileImage(
    this.version,
    this.bytes,
    this.digest,
    this.mode,
    this.name,
  );

  const WorkspaceFileImage.missing() : this(_missing, null, null, null, null);

  factory WorkspaceFileImage.existing(
    String identity,
    Uint8List bytes,
    int? mode,
    String? name,
    bool directory,
  ) {
    final digest = directory ? _directory : sha256.convert(bytes).toString();
    return WorkspaceFileImage(
      (directory ? _directoryPrefix : '') +
          identity +
          fileVersionContent(mode, digest, name),
      bytes.asUnmodifiableView(),
      digest,
      mode,
      name,
    );
  }

  final String version;
  final Uint8List? bytes;
  final String? digest, name;
  final int? mode;
  bool get directory => digest == _directory;

  /// A weak version can detect changes during a write, but cannot establish
  /// ownership of the path when recovering it later.
  bool get reliable => reliableVersion(version);

  /// Compare entries across renames without accepting a same-byte replacement.
  String? get entryId {
    if (!reliable || version == _missing) return null;
    final identity = version.split('|').first;
    return directory ? identity : workspaceFileEntryId(identity);
  }

  bool matchesIdentity(String? identity) {
    final prefix = directory ? _directoryPrefix : '';
    return identity != null && version.startsWith('$prefix$identity|');
  }

  static bool reliableVersion(String version) =>
      version == _missing ||
      version.startsWith('windows:') ||
      version.startsWith('linux:') ||
      version.startsWith('${_directoryPrefix}windows:') ||
      version.startsWith('${_directoryPrefix}linux:');

  /// Read only [path], in workspace-relative form. [checkPath] may reject
  /// access both before and after reading. Tests can supply [identityOf] to
  /// exercise filesystems without native identity support.
  static Future<WorkspaceFileImage> capture(
    DocumentStore workspace,
    String path, {
    void Function(String)? checkPath,
    String? Function(String, {required bool directory}) identityOf =
        workspaceFileIdentity,
  }) async {
    if (!DocumentStore.validRelativePath(path)) throw _invalid;
    checkPath?.call(path);
    final type = await workspace.inspectWorkspacePath(path);
    if (type == FileSystemEntityType.notFound) {
      checkPath?.call(path);
      return const WorkspaceFileImage.missing();
    }
    final directory = type == FileSystemEntityType.directory;
    if (!directory && type != FileSystemEntityType.file) throw _invalid;
    Future<FileSystemEntity> resolve() => directory
        ? workspace.resolveDirectory(path)
        : workspace.resolve(path, markdownOnly: false);

    Future<(String, int?)> evidence(FileSystemEntity file) async {
      final identity = identityOf(file.path, directory: directory);
      if (Platform.isWindows && identity != null) return (identity, null);
      final stat = await file.stat();
      if (stat.type != type) throw _conflict;
      final mode = Platform.isWindows ? null : stat.mode & 0x1ff;
      if (identity != null) return (identity, mode);
      // Directory size and timestamps can change with unrelated children.
      if (directory) return ('weak:stat', mode);
      return (
        'weak:stat:${stat.size}:${stat.changed.microsecondsSinceEpoch}:'
            '${stat.modified.microsecondsSinceEpoch}:${stat.mode}',
        mode,
      );
    }

    final file = await resolve();
    final before = await evidence(file);
    final name = Platform.isWindows ? await _windowsBasename(file) : null;
    final actual = name == null
        ? path
        : path.substring(0, path.lastIndexOf('/') + 1) + name;
    if (actual != path) checkPath?.call(actual);
    final bytes = directory ? Uint8List(0) : await (file as File).readAsBytes();
    final image = WorkspaceFileImage.existing(
      before.$1,
      bytes,
      before.$2,
      name,
      directory,
    );
    final checked = await resolve();
    // Coarse stat times alone can miss a same-size edit during the read.
    // Verify weak file contents again without retaining a second copy.
    if (!directory && !image.reliable) {
      final digest = await sha256.bind((checked as File).openRead()).single;
      if (digest.toString() != image.digest) throw _conflict;
    }
    if (before != await evidence(checked) ||
        (name != null && await _windowsBasename(checked) != name)) {
      throw _conflict;
    }
    checkPath?.call(path);
    if (actual != path) checkPath?.call(actual);
    return image;
  }

  /// Resolve the actual spelling of a Windows leaf without coalescing
  /// ambiguous names in case-sensitive directories.
  static Future<String> _windowsBasename(FileSystemEntity file) async {
    final requested = p.basename(file.path);
    String? found;
    await for (final entry in file.parent.list(followLinks: false)) {
      final candidate = p.basename(entry.path);
      if (!p.equals(candidate, requested)) continue;
      if (found != null ||
          (file is Directory ? entry is! Directory : entry is! File) ||
          !DocumentStore.validRelativePath(candidate) ||
          !await FileSystemEntity.identical(file.path, entry.path)) {
        throw _conflict;
      }
      found = candidate;
    }
    return found ?? (throw _conflict);
  }
}

/// Stable suffix shared by captured images and persisted originals.
String fileVersionContent(int? mode, String? digest, String? name) {
  final encoded = name == null ? '' : base64Url.encode(utf8.encode(name));
  return '|$mode|$digest|$encoded';
}

const _missing = 'missing';
const _directory = 'directory';
const _directoryPrefix = 'directory:';
const _conflict = AppError(AppErrorCode.fileChangedExternally);
const _invalid = AppError(AppErrorCode.invalidPath);
