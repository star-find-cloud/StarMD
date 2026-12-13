import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'chat_session.dart';
import 'model_tool_protocol.dart';

/// The UI owns open documents, draft backups and the recycle bin. Only a
/// declined recycle operation returns false.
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
  DirectoryTools(this.folder, this.run, {this.index});
  final String folder;
  final Future<bool> Function(DirectoryCommand) run;
  final Iterable<String> Function()? index;

  // Use the spelling published by the Windows file tree throughout the
  // operation. Never fold the new leaf name, even on a case-only rename.
  String _indexed(String path, {bool newLeaf = false}) {
    if (!Platform.isWindows || index == null) return path;
    final slash = path.lastIndexOf('/');
    if (newLeaf && slash < 0) return path;
    final existing = newLeaf ? path.substring(0, slash) : path;
    final actual = index!()
        .where((item) => p.equals(item, existing))
        .firstOrNull;
    return actual == null ? path : '$actual${path.substring(existing.length)}';
  }

  static const _string = {'type': 'string'};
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
    final path = _indexed(input, newLeaf: name == 'create_directory');
    final DirectoryCommand command;
    switch (name) {
      case 'create_directory':
        command = DirectoryCommand(DirectoryOperation.create, path);
      case 'move_directory':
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
        final leaf = args['new_name'] as String;
        if (leaf.contains('/')) return status('invalid_arguments');
        command = DirectoryCommand(
          DirectoryOperation.rename,
          path,
          path.substring(0, path.lastIndexOf('/') + 1) + leaf,
        );
      case 'delete_directory':
        command = DirectoryCommand(DirectoryOperation.delete, path);
      default:
        return status('tool_not_authorized');
    }
    for (final target in [path, ?command.destination]) {
      if (!DocumentStore.validRelativePath(target)) {
        return status('invalid_path');
      }
      if (!ChatSession.inside(target, folder)) {
        return status('path_not_authorized');
      }
    }
    try {
      if (!await run(command)) return status('cancelled');
      return jsonEncode({
        'status': 'ok',
        'path': path,
        'destination': ?command.destination,
        if (command.operation == DirectoryOperation.delete) 'recycled': true,
      });
    } on AppError catch (error) {
      return status(switch (error.code) {
        AppErrorCode.invalidPath => 'invalid_path',
        AppErrorCode.pathAlreadyExists => 'path_already_exists',
        AppErrorCode.unsavedDocuments => 'unsaved_documents',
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
