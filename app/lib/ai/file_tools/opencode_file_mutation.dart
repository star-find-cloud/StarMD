// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/{file-write,file-mutation,tool/plugin/{write,edit,patch}}.ts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../session/session_runner.dart';
import '../session/session_store.dart';
import '../session/session_tool_permission.dart';
import '../session/session_tool_registry.dart';
import 'opencode_file_edit.dart';
import 'opencode_file_diff.dart';
import 'opencode_file_patch.dart';
import 'opencode_file_workspace.dart';
import 'opencode_turn_file_backup.dart';

typedef _Bytes = List<int>;

/// One transaction lock per canonical path, not per workspace. A patch takes
/// its sorted set of paths before reading or changing any of them.
final class OpenCodeFileLocks {
  final _tails = <String, Future<void>>{};

  Future<T> run<T>(
    Iterable<String> paths,
    Future<T> Function() operation, {
    SessionToolCancellation? cancellation,
  }) async {
    final keys =
        paths
            .map((path) => Platform.isWindows ? path.toLowerCase() : path)
            .toSet()
            .toList()
          ..sort();
    final ready = Future.wait<void>([for (final key in keys) ?_tails[key]]);
    final done = Completer<void>();
    for (final key in keys) {
      _tails[key] = done.future;
    }
    try {
      if (cancellation == null) {
        await ready;
      } else {
        await Future.any<void>([
          ready.then<void>((_) {}),
          cancellation.stopSignal,
        ]);
        cancellation.check();
      }
      return await operation();
    } finally {
      // If a cancelled waiter never owned the paths, successors still inherit
      // the predecessors. This does not hold up cancellation settlement.
      unawaited(
        ready.then((_) {
          for (final key in keys) {
            if (identical(_tails[key], done.future)) _tails.remove(key);
          }
          done.complete();
        }),
      );
    }
  }
}

final class OpenCodeFileMutations {
  OpenCodeFileMutations({
    required this.workspace,
    required this.sessions,
    required this.backup,
    required this.locks,
    this.onPathChange,
  });

  final OpenCodeFileWorkspace workspace;
  final OpenCodeSessionStore sessions;
  final OpencodeTurnFileBackup backup;
  final OpenCodeFileLocks locks;
  final void Function(SessionToolInvocation, String, String?)? onPathChange;

  /// Read-only journal facts for the interrupted step. Ask is not treated
  /// as allow here: startup must not expose a path or open a permission prompt.
  Future<
    ({List<String> confirmed, List<String> unchanged, List<String> ambiguous})?
  >
  restartEvidence(
    String sessionId,
    String assistantId, {
    required SessionToolScope Function(String sessionId) scopeForSession,
  }) async {
    final owner = sessions.fileMutationOwner(sessionId, assistantId);
    if (owner == null) return null;
    return backup.assessRestart(
      sessionId: owner.sessionId,
      turnId: owner.turnId,
      allowed: (relative) {
        try {
          final path = workspace.canonical(relative);
          final access = workspace.permissions.evaluate(
            SessionToolPermissionRequest(
              sessionId: sessionId,
              messageId: assistantId,
              callId: 'restart-evidence',
              action: 'read',
              scope: scopeForSession(sessionId),
              resources: [path],
              targets: [SessionToolFileTarget(path)],
            ),
          );
          return access == SessionPermissionEffect.allow;
        } on AppError {
          return false;
        }
      },
    );
  }

  List<SessionToolDefinition> get tools => [
    SessionToolDefinition(
      name: 'write',
      permission: 'edit',
      handlesPermission: true,
      description: 'Writes a file to the local filesystem, overwriting if one exists. Missing parent directories are created automatically. For partial changes, use edit instead.',
      parameters: _schema({
        'path': 'Path to the file to write to',
        'content': 'Content to write to the file',
      }),
      outputSchema: const {'type': 'string'},
      execute: _write,
    ),
    SessionToolDefinition(
      name: 'edit',
      permission: 'edit',
      handlesPermission: true,
      description: r'''Edit by replacing exact text. Preserve indentation and omit the line number prefixes from Read. Write line breaks as \n to preserve LF, CRLF and mixed endings. To change endings explicitly, oldString and newString must differ only in \r. If there is no exact match, typographic quotes, dashes or spaces and then trailing whitespace are considered. oldString must match once unless replaceAll is true.''',
      parameters: _schema({
        'path': 'File to edit',
        'oldString': 'Exact text to find and replace',
        'newString': 'Text to replace oldString with; must differ',
      }, replaceAll: true),
      outputSchema: const {'type': 'string'},
      execute: _edit,
    ),
    SessionToolDefinition(
      name: 'patch',
      permission: 'edit',
      handlesPermission: true,
      description: '''Apply multi-file edits inside *** Begin Patch and *** End Patch. Start each operation with *** Add File: <path> (prefix each line with +), *** Delete File: <path>, or *** Update File: <path> (optional *** Move to: <path>, then @@ [context] hunks with space/-/+ line prefixes).''',
      parameters: _schema({
        'patchText':
            'The full patch text describing add, update, and delete operations',
      }),
      outputSchema: const {'type': 'object', 'additionalProperties': false},
      execute: _patch,
    ),
  ];

  static Map<String, Object?> _schema(
    Map<String, String> requiredFields, {
    bool replaceAll = false,
  }) => {
    'type': 'object',
    'properties': {
      for (final field in requiredFields.entries)
        field.key: {'type': 'string', 'description': field.value},
      if (replaceAll)
        'replaceAll': {
          'type': 'boolean',
          'description': 'Replace every occurrence. Defaults to false.',
        },
    },
    'required': requiredFields.keys.toList(),
  };

  Future<_Bytes?> _current(String path) async {
    final type = await workspace.inspect(path);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw FormatException(
        'Path is not a regular file: ${workspace.relative(path)}',
      );
    }
    return File(path).readAsBytes();
  }

  static bool _bom(_Bytes? bytes) =>
      bytes != null &&
      bytes.length >= 3 &&
      bytes[0] == 239 &&
      bytes[1] == 187 &&
      bytes[2] == 191;

  static final _leadingBom = RegExp(r'^﻿+');

  static String _decode(_Bytes bytes, {bool lenient = false}) {
    try {
      return utf8
          .decode(bytes, allowMalformed: lenient)
          .replaceFirst(_leadingBom, '');
    } on FormatException {
      throw const FormatException(
        'File is not valid UTF-8. It was left unchanged.',
      );
    }
  }

  static _Bytes _encode(String text, {bool preserveBom = false}) {
    final hasBom = text.startsWith('\uFEFF');
    return [
      if (hasBom || preserveBom) ...[239, 187, 191],
      ...utf8.encode(hasBom ? text.replaceFirst(_leadingBom, '') : text),
    ];
  }

  Future<OpencodeTurnFileMutation> _begin(
    SessionToolInvocation call,
    Iterable<String> paths,
  ) {
    final owner = sessions.fileMutationOwner(
      call.sessionId,
      call.assistantMessageId,
    );
    if (owner == null) throw const AppError(AppErrorCode.invalidInput);
    return backup.begin(
      sessionId: owner.sessionId,
      turnId: owner.turnId,
      paths: paths.map(workspace.relative),
    );
  }

  Future<void> _apply(
    SessionToolInvocation call,
    String path,
    _Bytes? expected,
    _Bytes? output,
    void Function() checkGrant, {
    void Function()? onLanded,
  }) async {
    if (listEquals(expected, output) && output == null) return;
    final relative = workspace.relative(path);
    final mutation = await _begin(call, [path]);
    Future<void> validate() async {
      if (!listEquals(await _current(path), expected)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      await mutation.checkBeforeWrite(relative);
    }

    void dispatch() {
      call.cancellation.check();
      checkGrant();
    }

    Future<void> applied() async {
      onLanded?.call();
      await mutation.recordApplied(
        relative,
        expected: output == null
            ? const OpencodeTurnFileResult.missing()
            : OpencodeTurnFileResult.bytes(output),
      );
    }

    try {
      if (output == null) {
        await workspace.documents.removeWorkspaceFile(
          relative,
          check: validate,
          dispatch: dispatch,
          applied: applied,
        );
      } else {
        await workspace.documents.replaceWorkspaceBytes(
          relative,
          output,
          createParents: true,
          existed: expected != null,
          check: validate,
          dispatch: dispatch,
          applied: applied,
        );
      }
    } finally {
      await mutation.finish();
    }
  }

  Future<void> _recase(
    SessionToolInvocation call,
    String from,
    String to,
    _Bytes output,
    void Function() checkGrant,
  ) async {
    final before = workspace.relative(from);
    final after = workspace.relative(to);
    final mutation = await _begin(call, [from, to]);
    try {
      await workspace.documents.renameWorkspaceFileCase(
        before,
        after,
        check: () => mutation.checkBeforeWrite(before),
        dispatch: () {
          call.cancellation.check();
          checkGrant();
        },
        applied: () async {
          onPathChange?.call(call, before, after);
          await mutation.recordApplied(
            after,
            expected: OpencodeTurnFileResult.bytes(
              output,
              basename: p.basename(to),
            ),
          );
        },
      );
    } finally {
      await mutation.finish();
    }
  }

  Future<SessionLocalToolResult> _run(
    SessionToolInvocation call,
    Future<SessionLocalToolResult> Function() operation,
  ) async {
    try {
      return await operation();
    } on FormatException catch (error) {
      return workspace.failureResult(error.message);
    } catch (error) {
      final result = workspace.failure(
        error,
        'Unable to complete ${call.call.name} in the selected workspace.',
      );
      if (result != null) return result;
      rethrow;
    }
  }

  Future<SessionLocalToolResult> _write(
    SessionToolInvocation call,
  ) => _run(call, () async {
    final input = call.call.recordInput;
    final path = workspace.canonical(input['path'] as String);
    return locks.run([path], () async {
      final grant = await workspace.authorize(call, 'edit', [path]);
      grant.checkBeforeDispatch();
      final before = await _current(path);
      final after = _encode(
        input['content'] as String,
        preserveBom: _bom(before),
      );
      await _apply(call, path, before, after, () {
        grant.checkBeforeDispatch();
        workspace.assertCurrentScope(call, 'edit', [path]);
      });
      return SessionLocalToolResult(
        output: (
          value:
              '${before == null ? 'Created' : 'Wrote'} file successfully: ${workspace.relative(path)}',
        ),
      );
    }, cancellation: call.cancellation);
  });

  Future<SessionLocalToolResult> _edit(
    SessionToolInvocation call,
  ) => _run(call, () async {
    final input = call.call.recordInput;
    final path = workspace.canonical(input['path'] as String);
    final oldString = input['oldString'] as String;
    final newString = input['newString'] as String;
    if (oldString == newString) {
      throw const FormatException(
        'No changes to apply: oldString and newString are identical.',
      );
    }
    if (oldString.isEmpty) {
      throw const FormatException(
        'oldString must not be empty. Use write to create or overwrite a file.',
      );
    }
    return locks.run([path], () async {
      final selectionOnly = workspace.selectionOnly(call);
      final selected = selectionOnly ? workspace.selectionFor(call) : null;
      final document = selectionOnly ? workspace.editorFor?.call(path) : null;
      final targets = [
        SessionToolFileTarget(
          path,
          start: selected?.start,
          end: selected?.end,
          revision: selected?.revision,
        ),
      ];
      void checkEditor() {
        if (selectionOnly &&
            (selected == null ||
                document == null ||
                !identical(document, workspace.editorFor?.call(path)) ||
                document.revision != selected.revision ||
                document.dirty)) {
          throw const AppError(AppErrorCode.aiContextChanged);
        }
      }

      final grant = await workspace.authorize(call, 'edit', [
        path,
      ], targets: targets);
      void checkDispatch() {
        grant.checkBeforeDispatch();
        workspace.assertCurrentScope(call, 'edit', [path], targets: targets);
        checkEditor();
      }

      checkDispatch();
      final before = await _current(path);
      if (before == null) {
        throw FormatException('File not found: ${workspace.relative(path)}');
      }
      final whole = selected == null ? _decode(before) : utf8.decode(before);
      if (selected != null &&
          (document!.text != whole ||
              !listEquals(document.baselineBytes, before) ||
              selected.end > whole.length)) {
        throw const AppError(AppErrorCode.fileChangedExternally);
      }
      final source = selected == null
          ? whole
          : whole.substring(selected.start, selected.end);
      final all = input['replaceAll'] == true;
      final change = deriveOpenCodeEdit(
        source,
        oldString,
        newString,
        replaceAll: all,
      );
      if (change.matches == 0) {
        final hint =
            selected == null && workspace.alreadyAllowed(call, 'read', path)
            ? openCodeEditMissHint(source, oldString, newString)
            : null;
        throw FormatException(
          'Could not find oldString in $path. It must match exactly, including whitespace and indentation.${hint == null ? '' : '\n\n$hint'}',
        );
      }
      if (change.matches != 1 && !all) {
        throw FormatException(
          'Found ${change.matches} matches for oldString, but expected exactly one. Add more surrounding context to make oldString unique, or set replaceAll to true to replace every occurrence.',
        );
      }
      if (change.text == source) {
        throw FormatException(
          'No changes to apply: the edit leaves $path unchanged.',
        );
      }
      final next = selected == null
          ? change.text
          : whole.replaceRange(selected.start, selected.end, change.text);
      final bytes = selected == null
          ? _encode(next, preserveBom: _bom(before))
          : [
              if (_bom(before)) ...[239, 187, 191],
              ...utf8.encode(next),
            ];
      await _apply(call, path, before, bytes, checkDispatch);
      return SessionLocalToolResult(
        metadata: {
          'files': [
            openCodeFileDiff(
              workspace.relative(path),
              source,
              selected == null
                  ? _decode(bytes)
                  : utf8.decode(utf8.encode(change.text)),
            ),
          ],
        },
        output: (
          value:
              'Edited ${workspace.relative(path)} (${change.matches} replacement${change.matches == 1 ? '' : 's'})',
        ),
      );
    }, cancellation: call.cancellation);
  });

  Future<SessionLocalToolResult> _patch(
    SessionToolInvocation call,
  ) => _run(call, () async {
    final text = call.call.recordInput['patchText'] as String;
    if (text.isEmpty) throw const FormatException('patchText is required');
    final changes = parseOpenCodePatch(text);
    if (changes.isEmpty) {
      throw const FormatException('patch rejected: empty patch');
    }
    final hunks = [
      for (final hunk in changes)
        (
          hunk: hunk,
          source: workspace.canonical(hunk.path),
          destination: hunk.moveTo == null
              ? null
              : workspace.canonical(hunk.moveTo!),
        ),
    ];
    final paths = {
      for (final item in hunks) ...[item.source, ?item.destination],
    };
    return locks.run(paths, () async {
      final batch = paths.toList();
      final selections = <String, SessionToolSelection>{};
      for (final path in batch) {
        if (!workspace.selectionOnly(call, path)) continue;
        final selected = workspace.selectionFor(call, path);
        if (selected == null ||
            hunks.any(
              (item) =>
                  (p.equals(item.source, path) &&
                      (item.destination != null ||
                          item.hunk.kind != OpenCodePatchKind.update)) ||
                  (item.destination != null &&
                      p.equals(item.destination!, path)),
            )) {
          throw const AppError(AppErrorCode.aiContextChanged);
        }
        selections[path] = selected;
      }
      final selectionEditors = {
        for (final entry in selections.entries)
          entry.key: workspace.editorFor?.call(entry.value.path),
      };
      final targets = [
        for (final path in batch)
          SessionToolFileTarget(
            path,
            start: selections[path]?.start,
            end: selections[path]?.end,
            revision: selections[path]?.revision,
          ),
      ];
      final grant = await workspace.authorize(
        call,
        'edit',
        batch,
        targets: targets,
      );
      void checkDispatch() {
        grant.checkBeforeDispatch();
        workspace.assertCurrentScope(call, 'edit', batch, targets: targets);
        for (final entry in selections.entries) {
          final selected = entry.value;
          final editor = selectionEditors[entry.key];
          if (editor == null ||
              !identical(workspace.editorFor?.call(selected.path), editor) ||
              editor.revision != selected.revision ||
              editor.dirty) {
            throw const AppError(AppErrorCode.aiContextChanged);
          }
        }
      }

      checkDispatch();
      final states = <String, _Bytes?>{};
      final prepared =
          <
            ({
              String source,
              String target,
              _Bytes? beforeSource,
              _Bytes? beforeTarget,
              _Bytes? after,
              String status,
              bool caseAlias,
            })
          >[];
      String stateKey(String path) =>
          Platform.isWindows ? path.toLowerCase() : path;
      Future<_Bytes?> current(String path) async {
        final key = stateKey(path);
        if (states.containsKey(key)) return states[key];
        final bytes = await _current(path);
        states[key] = bytes;
        return bytes;
      }

      for (final item in hunks) {
        final source = item.source;
        final selected = selections[source];
        final selectionEditor = selectionEditors[source];
        final target = item.destination ?? source;
        final move = target != source;
        final before = await current(source);
        final atTarget = move ? await current(target) : before;
        final caseAlias =
            move &&
            source.toLowerCase() == target.toLowerCase() &&
            before != null &&
            atTarget != null &&
            await workspace.documents.sameFileCaseAlias(
              workspace.relative(source),
              workspace.relative(target),
            );
        if (caseAlias && !Platform.isWindows) {
          throw const FormatException(
            'This host cannot journal the original spelling on that filesystem.',
          );
        }
        if (move && !caseAlias && p.equals(source, target)) {
          throw const FormatException(
            'Cannot verify this case-sensitive alias on the selected workspace.',
          );
        }
        final hunk = item.hunk;
        _Bytes? result;
        final status = switch (hunk.kind) {
          OpenCodePatchKind.add => 'A',
          OpenCodePatchKind.delete => 'D',
          OpenCodePatchKind.update => 'M',
        };
        switch (hunk.kind) {
          case OpenCodePatchKind.add:
            result = utf8.encode(hunk.added);
          case OpenCodePatchKind.delete:
            if (before == null) {
              throw FormatException(
                'Failed to delete $source: file does not exist',
              );
            }
          case OpenCodePatchKind.update:
            if (before == null) {
              throw FormatException(
                'Failed to read file to update $source: file does not exist',
              );
            }
            final whole = _decode(before);
            if (selected == null) {
              final output = deriveOpenCodePatch(source, hunk.chunks, whole);
              result = _encode(output, preserveBom: _bom(before));
            } else {
              // A selected patch never reads or modifies beyond its approved
              // range. Preserve exact bytes outside that editor slice.
              final original = await _current(source);
              if (original == null ||
                  !listEquals(selectionEditor!.baselineBytes, original) ||
                  selectionEditor.text != _decode(original)) {
                throw const AppError(AppErrorCode.fileChangedExternally);
              }
              final end =
                  selected.end + whole.length - selectionEditor.text.length;
              if (end < selected.start || end > whole.length) {
                throw const AppError(AppErrorCode.fileChangedExternally);
              }
              final piece = whole.substring(selected.start, end);
              final output = deriveOpenCodePatch(source, hunk.chunks, piece);
              result = _encode(
                whole.replaceRange(selected.start, end, output),
                preserveBom: _bom(before),
              );
            }
        }
        final previousStep = selected == null
            ? -1
            : prepared.lastIndexWhere((step) => p.equals(step.source, source));
        final original = previousStep < 0
            ? null
            : prepared.removeAt(previousStep);
        prepared.add((
          source: source,
          target: target,
          beforeSource: original?.beforeSource ?? before,
          beforeTarget: original?.beforeTarget ?? atTarget,
          after: result,
          status: status,
          caseAlias: caseAlias,
        ));
        if (move && !caseAlias) states[stateKey(source)] = null;
        states[stateKey(target)] = result;
      }
      final completed = <String>[];
      final landed = <Map<String, String>>[];
      for (final step in prepared) {
        try {
          await _apply(
            call,
            step.caseAlias ? step.source : step.target,
            step.caseAlias ? step.beforeSource : step.beforeTarget,
            step.after,
            checkDispatch,
            onLanded: step.after == null
                ? () => onPathChange?.call(
                    call,
                    workspace.relative(step.source),
                    null,
                  )
                : null,
          );
          landed.add({
            'path': workspace.relative(
              step.caseAlias ? step.source : step.target,
            ),
            'effect': step.after == null ? 'delete' : 'write',
          });
          call.progress({'applied': List.of(landed)});
          if (step.caseAlias) {
            if (p.basename(step.source) != p.basename(step.target)) {
              await _recase(
                call,
                step.source,
                step.target,
                step.after!,
                checkDispatch,
              );
              landed.add({
                'path': workspace.relative(step.target),
                'effect': 'rename',
              });
              call.progress({'applied': List.of(landed)});
            }
          } else if (step.source != step.target) {
            try {
              await _apply(
                call,
                step.source,
                step.beforeSource,
                null,
                checkDispatch,
                onLanded: () => onPathChange?.call(
                  call,
                  workspace.relative(step.source),
                  workspace.relative(step.target),
                ),
              );
              landed.add({
                'path': workspace.relative(step.source),
                'effect': 'delete',
              });
              call.progress({'applied': List.of(landed)});
            } on FileSystemException {
              throw FormatException(
                'Wrote ${step.target} but failed to remove ${step.source}',
              );
            } on AppError {
              throw FormatException(
                'Wrote ${step.target} but failed to remove ${step.source}',
              );
            }
          }
        } on FormatException catch (error) {
          throw FormatException(
            '${error.message}${completed.isEmpty ? '' : '. Completed before failure: ${completed.join(', ')}'}',
          );
        } on FileSystemException {
          throw FormatException(
            "Failed to ${step.after == null ? 'delete' : 'write'} ${step.target}${completed.isEmpty ? '' : '. Completed before failure: ${completed.join(', ')}'}",
          );
        } on AppError catch (error) {
          throw FormatException(
            'Unable to apply patch at ${step.target} (${error.code.name})${completed.isEmpty ? '' : '. Completed before failure: ${completed.join(', ')}'}',
          );
        }
        completed.add(workspace.relative(step.target));
      }
      return SessionLocalToolResult(
        output: (value: const <String, Object?>{}),
        metadata: {
          'applied': landed,
          'files': [
            for (final step in prepared)
              openCodeFileDiff(
                workspace.relative(step.target),
                step.beforeSource == null || step.status == 'A'
                    ? ''
                    : _decode(step.beforeSource!, lenient: true),
                step.after == null ? '' : _decode(step.after!, lenient: true),
                status: switch (step.status) {
                  'A' => 'added',
                  'D' => 'deleted',
                  _ => 'modified',
                },
              ),
          ],
        },
        content: [
          {
            'type': 'text',
            'text': [
              'Success. Updated the following files:',
              for (final step in prepared)
                '${step.status} ${workspace.relative(step.target)}',
            ].join('\n'),
          },
        ],
      );
    }, cancellation: call.cancellation);
  });
}
