// Existing StarMD path-management operations, registered on the same
// OpenCode tool boundary as read/edit/patch. All effects share the turn journal.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'chat_session.dart';
import 'file_tools/opencode_file_mutation.dart';
import 'file_tools/opencode_file_workspace.dart';
import 'file_tools/file_tool_execution.dart';
import 'file_tools/workspace_file_image.dart';
import 'file_tools/workspace_file_writer.dart';
import 'session/session_runner.dart';
import 'session/session_tool_registry.dart';

final class ChatPathTools {
  ChatPathTools(
    this.workspace,
    this.execution,
    this.locks, {
    required this.onPathChange,
    void Function(String)? checkPath,
  }) : writer = WorkspaceFileWriter(workspace.documents, checkPath: checkPath);

  final OpenCodeFileWorkspace workspace;
  final FileToolExecution execution;
  final WorkspaceFileWriter writer;
  final OpenCodeFileLocks locks;
  final void Function(SessionToolInvocation, ChatPathChange) onPathChange;

  List<SessionToolDefinition> get definitions => [
    for (final directory in [true, false])
      for (final operation in ['create', 'move', 'rename', 'delete'])
        _definition(operation, directory),
  ];

  SessionToolDefinition _definition(String operation, bool directory) {
    final kind = directory ? 'directory' : 'file';
    const string = {'type': 'string'};
    return SessionToolDefinition(
      name: '${operation}_$kind',
      permission: 'edit',
      handlesPermission: true,
      description: switch (operation) {
        'create' =>
          'Create a new $kind under an existing parent. Never overwrite.',
        'move' =>
          'Move a $kind to the complete destination path. Never overwrite.',
        'rename' =>
          'Rename a $kind in the same parent using a single new name.',
        _ =>
          'Delete the authorized $kind. Changes are recorded for turn recall.',
      },
      parameters: {
        'type': 'object',
        'properties': {
          'path': string,
          if (operation == 'move') 'destination': string,
          if (operation == 'rename') 'new_name': string,
          if (!directory && operation == 'create') 'content': string,
        },
        'required': [
          'path',
          if (operation == 'move') 'destination',
          if (operation == 'rename') 'new_name',
        ],
        'additionalProperties': false,
      },
      outputSchema: const {'type': 'object'},
      execute: (call) => _operate(call, operation, directory),
    );
  }

  Future<SessionLocalToolResult> _operate(
    SessionToolInvocation call,
    String operation,
    bool directory,
  ) async {
    final applied = <String>[];
    // Landed paths whose recall record could not be confirmed.
    final recall = <String>{};
    try {
      final input = call.call.recordInput;
      final from = workspace.canonical(input['path'] as String);
      final source = workspace.relative(from);
      if (source.isEmpty) throw const AppError(AppErrorCode.invalidPath);
      final leaf = input['new_name'] as String?;
      if (leaf != null &&
          (!DocumentStore.validRelativePath(leaf) || leaf.contains('/'))) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final to = operation == 'rename'
          ? workspace.canonical(p.join(p.dirname(from), leaf!))
          : operation == 'move'
          ? workspace.canonical(input['destination'] as String)
          : null;
      final target = to == null ? null : workspace.relative(to);
      if (target?.isEmpty == true ||
          (!directory &&
              !DocumentStore.validRelativePath(source, markdownOnly: true)) ||
          (!directory &&
              target != null &&
              !DocumentStore.validRelativePath(target, markdownOnly: true))) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      if (from == to) {
        return const SessionLocalToolResult(
          output: (value: {'applied': <String>[]}),
        );
      }
      if (directory && to != null && p.isWithin(from, to)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final paths = [from, ?to];
      final initial = await workspace.authorize(call, 'edit', paths);
      void check() {
        call.cancellation.check();
        initial.checkBeforeDispatch();
        workspace.assertCurrentScope(call, 'edit', paths);
      }

      Future<Map<String, FileSystemEntityType>> currentTree() async {
        check();
        final type = await workspace.inspect(from);
        if (type !=
            (directory
                ? FileSystemEntityType.directory
                : FileSystemEntityType.file)) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        final result = {from: type};
        if (directory) {
          await for (final item in Directory(
            from,
          ).list(recursive: true, followLinks: false)) {
            check();
            final entry = workspace.canonical(item.path);
            workspace.assertCurrentScope(call, 'edit', [entry]);
            final kind = await workspace.inspect(entry);
            if (kind != FileSystemEntityType.directory &&
                kind != FileSystemEntityType.file) {
              throw const AppError(AppErrorCode.invalidPath);
            }
            result[entry] = kind;
          }
        }
        return result;
      }

      final tree = operation == 'create'
          ? const <String, FileSystemEntityType>{}
          : await currentTree();
      final destination = <String, String>{
        if (to != null)
          for (final entry in tree.keys)
            entry: entry == from
                ? to
                : workspace.canonical(
                    p.join(to, p.relative(entry, from: from)),
                  ),
      };
      final affected = {...paths, ...tree.keys, ...destination.values};
      final grant = await workspace.authorize(call, 'edit', affected.toList());
      void dispatch() {
        check();
        grant.checkBeforeDispatch();
        workspace.assertCurrentScope(call, 'edit', affected.toList());
      }

      await locks.run(affected, () async {
        dispatch();
        final originals = <String, WorkspaceFileImage>{};
        for (final path in affected) {
          final relative = workspace.relative(path);
          originals[relative] = await writer.capture(relative);
        }
        void checkPaths() {
          for (final path in originals.keys) {
            writer.checkPath?.call(path);
          }
        }

        Future<void> verify() async {
          checkPaths();
          if (operation != 'create') {
            final fresh = await currentTree();
            if (fresh.length != tree.length ||
                !tree.entries.every(
                  (entry) => fresh[entry.key] == entry.value,
                )) {
              throw const AppError(AppErrorCode.fileChangedExternally);
            }
            for (final path in tree.keys) {
              final relative = workspace.relative(path);
              await writer.validate(relative, originals[relative]!);
            }
            // The store checked for collisions before awaiting this callback.
            // Recheck the destination last, after the source tree traversal.
            if (target != null) {
              await writer.validate(target, originals[target]!);
            }
          } else if (originals[source]!.bytes != null) {
            throw const AppError(AppErrorCode.pathAlreadyExists);
          }
        }

        await execution.run(call, originals, recall, (effects) async {
          void dispatchChange() {
            dispatch();
            checkPaths();
            for (final path in originals.keys) {
              effects.dispatch(path);
            }
          }

          if (operation == 'create') {
            final kind = await workspace.inspect(from);
            if (kind != FileSystemEntityType.notFound) {
              throw const AppError(AppErrorCode.pathAlreadyExists);
            }
            if (directory) {
              await workspace.documents.createDirectory(
                source,
                check: verify,
                beforeWrite: dispatchChange,
                applied: () {
                  applied.add(source);
                  return effects.directory(
                    source,
                    writer.landedIdentity(source, directory: true),
                  );
                },
              );
            } else {
              await workspace.documents.resolveDirectory(
                p.posix.dirname(source) == '.' ? '' : p.posix.dirname(source),
              );
              final bytes = utf8.encode(input['content'] as String? ?? '');
              if (originals[source]!.bytes != null) {
                throw const AppError(AppErrorCode.pathAlreadyExists);
              }
              await writer.apply(
                source,
                originals[source]!,
                bytes,
                createParents: false,
                dispatch: dispatchChange,
                applied: (identity) {
                  applied.add(source);
                  return effects.file(source, bytes, identity: identity);
                },
              );
            }
          } else if (to != null) {
            final next = target!;
            if (directory) {
              await workspace.documents.moveDirectory(
                source,
                next,
                const [],
                check: verify,
                beforeWrite: dispatchChange,
                applied: () async {
                  onPathChange(call, (
                    source: source,
                    destination: next,
                    directory: true,
                  ));
                  final movedPaths = {
                    for (final entry in destination.entries)
                      workspace.relative(entry.key): workspace.relative(
                        entry.value,
                      ),
                  };
                  for (final entry in movedPaths.entries) {
                    applied.add(entry.value);
                    if (!p.equals(entry.key, entry.value)) {
                      applied.add(entry.key);
                    }
                  }
                  await effects.moved(movedPaths);
                },
              );
            } else {
              final document = await workspace.documents.open(source);
              try {
                await verify();
                await workspace.documents.rename(
                  document,
                  next,
                  allowCaseOnly: true,
                  check: verify,
                  beforeWrite: dispatchChange,
                  applied: () async {
                    onPathChange(call, (
                      source: source,
                      destination: next,
                      directory: false,
                    ));
                    applied.add(next);
                    if (!p.equals(from, to)) applied.add(source);
                    await effects.moved({source: next});
                  },
                );
              } finally {
                document.dispose();
              }
            }
          } else {
            final entries = tree.entries.toList()
              ..sort((a, b) => b.key.length.compareTo(a.key.length));
            for (final entry in entries) {
              final relative = workspace.relative(entry.key);
              Future<void> verifyOne() async {
                await writer.validate(relative, originals[relative]!);
              }

              void dispatchOne() {
                dispatch();
                writer.checkPath?.call(relative);
                effects.dispatch(relative);
              }

              Future<void> removed() async {
                onPathChange(call, (
                  source: relative,
                  destination: null,
                  directory: entry.value == FileSystemEntityType.directory,
                ));
                applied.add(relative);
                await effects.file(relative, null, identity: null);
              }

              if (entry.value == FileSystemEntityType.directory) {
                await workspace.documents.removeWorkspaceDirectory(
                  relative,
                  check: verifyOne,
                  dispatch: dispatchOne,
                  applied: removed,
                );
              } else {
                await workspace.documents.removeWorkspaceFile(
                  relative,
                  check: verifyOne,
                  dispatch: dispatchOne,
                  applied: removed,
                );
              }
            }
          }
        });
      }, cancellation: call.cancellation);
      return SessionLocalToolResult(
        output: (
          value: {
            'applied': applied,
            if (recall.isNotEmpty) 'recallUnconfirmed': recall.toList(),
          },
        ),
      );
    } catch (error) {
      final failure = workspace.failure(
        error,
        'The requested path operation could not finish.',
      );
      if (failure == null) rethrow;
      if (applied.isEmpty) return failure;
      final partial = {
        'applied': applied,
        if (recall.isNotEmpty) 'recallUnconfirmed': recall.toList(),
      };
      return SessionLocalToolResult(
        error: {...?failure.error, ...partial},
        metadata: partial,
        content: [
          {'type': 'text', 'text': jsonEncode(partial)},
        ],
      );
    }
  }
}
