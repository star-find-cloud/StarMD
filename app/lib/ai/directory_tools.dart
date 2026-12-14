import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'ai_scope.dart';
import 'chat_session.dart';
import 'model_tool_protocol.dart';

/// The UI owns open documents, draft backups and deletion confirmation.
/// A declined operation returns false.
typedef DirectoryAction = Future<bool> Function(
  ChatRequest request,
  DirectoryCommand command,
  void Function() checkCurrent,
);

enum DirectoryOperation { create, move, rename, delete }

class DirectoryCommand {
  const DirectoryCommand(this.operation, this.path, [this.destination]);
  final DirectoryOperation operation;
  final String path;
  final String? destination;
}

class DirectoryTools {
  DirectoryTools(
    this.folder,
    this.run, {
    this.index,
    this.runFile,
    Set<String> filePaths = const {},
    this.selections = const {},
  }) : _managedPaths = filePaths.difference(selections.keys.toSet());
  final String folder;
  final Future<bool> Function(DirectoryCommand)? run;
  final Iterable<String> Function()? index;

  /// Management follows successful writes without extending the read grant.
  final Future<bool> Function(DirectoryCommand, String? content)? runFile;
  final Set<String> _managedPaths;
  final Map<String, AiSelection> selections;

  // Use the spelling published by the Windows file tree throughout the
  // operation. Never fold the new leaf name, even on a case-only rename.
  String _indexed(String path, {bool newLeaf = false, bool file = false}) {
    if (!Platform.isWindows) return path;
    final slash = path.lastIndexOf('/');
    if (newLeaf && slash < 0) return path;
    final existing = newLeaf ? path.substring(0, slash) : path;
    final actual = (file && !newLeaf ? _managedPaths : index?.call())
        ?.where((item) => p.equals(item, existing))
        .firstOrNull;
    return actual == null ? path : '$actual${path.substring(existing.length)}';
  }

  static const _string = {'type': 'string'};
  static const fileDefinitions = [
    ModelTool(
      'create_file',
      'Create a new empty .md or .markdown file in an existing folder. Optional content is queued for user review, never saved automatically. Never overwrites.',
      {'path': _string, 'content': _string},
      optional: {'content'},
    ),
    ModelTool(
      'move_file',
      'Move a listed Markdown file immediately. destination is the full new path including the filename. Its parent must exist.',
      {'path': _string, 'destination': _string},
    ),
    ModelTool(
      'rename_file',
      'Rename a listed Markdown file immediately. new_name is a single filename including its Markdown extension.',
      {'path': _string, 'new_name': _string},
    ),
    ModelTool(
      'delete_file',
      'Delete one listed Markdown file from the working tree only after user confirmation. This does not use the folder recycle bin.',
      {'path': _string},
    ),
  ];

  Iterable<ModelTool> get available => [
    if (run != null) ...definitions,
    if (runFile != null) ...fileDefinitions,
  ];

  static const definitions = [
    ModelTool(
      'create_directory',
      'Create one empty folder directly under an existing parent folder.',
      {'path': _string},
    ),
    ModelTool(
      'move_directory',
      'Move a directory and its contents immediately. destination is the complete new path including the folder name. Its parent must exist.',
      {'path': _string, 'destination': _string},
    ),
    ModelTool(
      'rename_directory',
      'Rename a directory immediately in the same parent. new_name is a single name.',
      {'path': _string, 'new_name': _string},
    ),
    ModelTool(
      'delete_directory',
      'Move a directory and its contents to the recycle bin; the user confirms and may decline.',
      {'path': _string},
    ),
  ];

  Future<String> execute(String name, Map<String, dynamic> args) async {
    String status(String value) => jsonEncode({'status': value});
    final input = args['path'] as String;
    if (!DocumentStore.validRelativePath(input)) return status('invalid_path');
    final file = fileDefinitions.any((tool) => tool.name == name);
    if (file ? runFile == null : run == null) {
      return status('tool_not_authorized');
    }
    final create = name == 'create_directory' || name == 'create_file';
    final path = _indexed(input, newLeaf: create, file: file);
    final DirectoryCommand command;
    switch (name) {
      case 'create_directory':
      case 'create_file':
        command = DirectoryCommand(DirectoryOperation.create, path);
      case 'move_directory':
      case 'move_file':
        final destination = args['destination'] as String;
        if (!DocumentStore.validRelativePath(destination)) {
          return status('invalid_path');
        }
        command = DirectoryCommand(
          DirectoryOperation.move,
          path,
          _indexed(destination, newLeaf: true),
        );
      case 'rename_directory':
      case 'rename_file':
        final leaf = args['new_name'] as String;
        if (leaf.contains('/')) return status('invalid_arguments');
        command = DirectoryCommand(
          DirectoryOperation.rename,
          path,
          path.substring(0, path.lastIndexOf('/') + 1) + leaf,
        );
      case 'delete_directory':
      case 'delete_file':
        command = DirectoryCommand(DirectoryOperation.delete, path);
      default:
        return status('tool_not_authorized');
    }
    for (final target in [path, ?command.destination]) {
      if (!DocumentStore.validRelativePath(target, markdownOnly: file)) {
        return status('invalid_path');
      }
      if (!ChatSession.inside(target, folder)) {
        return status('path_not_authorized');
      }
    }
    if (file &&
        (selections.containsKey(path) ||
            !create && !_managedPaths.contains(path))) {
      return status('path_not_authorized');
    }
    final content = args.containsKey('content')
        ? args['content'] as String
        : null;
    if (content != null && content.isNotEmpty) {
      AiEditProposal.validateInitialContent(content);
    }
    try {
      final done = file
          ? await runFile!(command, content)
          : await run!(command);
      if (!done) return status('cancelled');
      final destination = command.destination;
      if (file) {
        if (create) {
          _managedPaths.add(path);
        } else {
          _managedPaths.remove(path);
          if (destination != null) _managedPaths.add(destination);
        }
      } else if (!create && runFile != null) {
        final children = _managedPaths
            .where((p) => p.startsWith('$path/'))
            .toList();
        _managedPaths.removeAll(children);
        if (destination != null) {
          _managedPaths.addAll(
            children.map((p) => '$destination${p.substring(path.length)}'),
          );
        }
      }
      return jsonEncode({
        'status': 'ok',
        'path': path,
        'destination': ?command.destination,
        if (!file && command.operation == DirectoryOperation.delete)
          'recycled': true,
        if (content != null && content.isNotEmpty)
          'content': 'queued_for_review',
      });
    } on AppError catch (error) {
      return status(switch (error.code) {
        AppErrorCode.invalidPath => 'invalid_path',
        AppErrorCode.pathAlreadyExists => 'path_already_exists',
        AppErrorCode.unsavedDocuments => 'unsaved_documents',
        AppErrorCode.fileChangedExternally => 'file_changed_externally',
        AppErrorCode.unsupportedEncoding => 'unsupported_encoding',
        AppErrorCode.directoryContainsTrash => 'directory_contains_trash',
        AppErrorCode.repositoryBusy => 'repository_busy',
        AppErrorCode.storageFailed ||
        AppErrorCode.draftStorageFailed ||
        AppErrorCode.workspaceCatalogChanged => 'storage_failed',
        _ => throw error,
      });
    }
  }
}
