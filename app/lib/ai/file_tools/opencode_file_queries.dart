// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/plugin/{read,grep,glob}.ts.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../session/session_runner.dart';
import '../session/session_store.dart';
import '../session/session_tool_permission.dart';
import '../session/session_tool_registry.dart';
import 'opencode_file_instructions.dart';
import 'opencode_file_read.dart';
import 'opencode_file_read_names.dart';
import 'opencode_file_search.dart';
import 'opencode_file_workspace.dart';

List<SessionToolDefinition> openCodeFileQueries(
  OpenCodeFileWorkspace workspace, {
  required OpenCodeSessionStore sessions,
}) {
  final instructions = OpenCodeFileInstructions(workspace, sessions);
  return [
    SessionToolDefinition(
      name: 'read',
      permission: 'read',
      handlesPermission: true,
      description: openCodeReadDescription,
      parameters: openCodeReadInput,
      outputSchema: openCodeReadOutput,
      execute: (call) =>
          _query(workspace, call, () => _read(workspace, call, instructions)),
    ),
    SessionToolDefinition(
      name: 'glob',
      permission: 'glob',
      handlesPermission: true,
      description: openCodeGlobDescription,
      parameters: openCodeGlobInput,
      outputSchema: openCodeGlobOutput,
      execute: (call) =>
          _query(workspace, call, () => _search(workspace, call, grep: false)),
    ),
    SessionToolDefinition(
      name: 'grep',
      permission: 'grep',
      handlesPermission: true,
      description: openCodeGrepDescription,
      parameters: openCodeGrepInput,
      outputSchema: openCodeGrepOutput,
      execute: (call) =>
          _query(workspace, call, () => _search(workspace, call, grep: true)),
    ),
  ];
}

Future<SessionLocalToolResult> _query(
  OpenCodeFileWorkspace workspace,
  SessionToolInvocation call,
  Future<SessionLocalToolResult> Function() perform,
) async {
  try {
    return await perform();
  } catch (error) {
    final result = workspace.failure(
      error,
      'Unable to ${call.call.name} in the selected workspace.',
    );
    if (result != null) return result;
    rethrow;
  }
}

Future<SessionLocalToolResult> _read(
  OpenCodeFileWorkspace workspace,
  SessionToolInvocation call,
  OpenCodeFileInstructions instructions,
) async {
  final input = call.call.recordInput;
  final given = input['path'] as String;
  final path = workspace.canonical(given);
  final offset = input['offset'] as int?;
  final limit = input['limit'] as int?;
  if (limit != null && limit <= 0) {
    return workspace.failureResult('Limit must be a positive integer');
  }

  final selectionOnly = workspace.selectionOnly(call);
  final selected = selectionOnly ? workspace.selectionFor(call) : null;
  final targets = [
    SessionToolFileTarget(
      path,
      start: selected?.start,
      end: selected?.end,
      revision: selected?.revision,
    ),
  ];
  final grant = await workspace.authorize(call, 'read', [
    path,
  ], targets: targets);
  void check() {
    call.cancellation.check();
    grant.checkBeforeDispatch();
    workspace.assertCurrentScope(call, 'read', [path], targets: targets);
  }

  check();
  if (selectionOnly) {
    final doc = workspace.editorFor?.call(path);
    if (selected == null ||
        doc == null ||
        doc.revision != selected.revision ||
        selected.end > doc.text.length) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    // Read only the attached UTF-16 range from the authorized editor
    // snapshot, never the rest of its file or the live cursor.
    final selection = doc.text.substring(selected.start, selected.end);
    return _editorPage(selection, given, offset, limit, selected: true);
  }
  var resolved = path;
  var display = given;
  var selectedGrant = grant;
  var selectedTargets = targets;
  if (await workspace.inspect(path) == FileSystemEntityType.notFound) {
    final alternatives = await findOpenCodeReadNames(
      workspaceRoot: workspace.root.path,
      missingPath: path,
      canListParent: (parent) => workspace.alreadyAllowed(call, 'read', parent),
      canCorrect: (candidate) => workspace.visibleFor(call, 'read', candidate),
      canSuggest: (candidate) =>
          workspace.alreadyAllowed(call, 'read', candidate),
      inspect: workspace.inspect,
      check: check,
    );
    String displayPath(String candidate) => p.isAbsolute(given)
        ? candidate
        : p.relative(candidate, from: workspace.root.path);
    if (alternatives.corrected case final corrected?) {
      resolved = corrected;
      display = displayPath(resolved);
      selectedTargets = [SessionToolFileTarget(resolved)];
      selectedGrant = await workspace.authorize(call, 'read', [
        resolved,
      ], targets: selectedTargets);
      selectedGrant.checkBeforeDispatch();
      await workspace.inspect(resolved);
    } else {
      check();
      final suggestions = [
        for (final candidate in alternatives.suggestions)
          if (workspace.alreadyAllowed(call, 'read', p.dirname(candidate)) &&
              workspace.alreadyAllowed(call, 'read', candidate))
            displayPath(candidate),
      ];
      final nearest = alternatives.nearestFolder;
      final missing = alternatives.missingFolder;
      final diagnoseFolder =
          nearest != null &&
          missing != null &&
          workspace.alreadyAllowed(call, 'read', nearest);
      if (diagnoseFolder || suggestions.isNotEmpty) {
        return workspace.failureResult(
          [
            'File not found: $given',
            if (diagnoseFolder)
              'The folder ${displayPath(missing)} does not exist. The nearest folder that does is ${displayPath(nearest)}.',
            if (suggestions.isNotEmpty)
              'Did you mean one of these?\n${suggestions.join('\n')}',
          ].join('\n\n'),
        );
      }
    }
  }

  void verifyRead() {
    call.cancellation.check();
    selectedGrant.checkBeforeDispatch();
    workspace.assertCurrentScope(call, 'read', [
      resolved,
    ], targets: selectedTargets);
  }

  // StarMD keeps the live editor as the authority for its unsaved text.
  // This adapts only the byte source; scope and line paging still apply.
  final editor = workspace.editorFor?.call(resolved);
  if (editor?.dirty == true) {
    verifyRead();
    return _editorPage(editor!.text, display, offset, limit);
  }

  final result = await readOpenCodeFile(
    absolutePath: resolved,
    resource: display,
    offset: offset,
    limit: limit,
    canAccess: (candidate) {
      verifyRead();
      return resolved == candidate ||
          workspace.visibleFor(call, 'read', candidate);
    },
    check: verifyRead,
  );
  if (result.error == null) {
    await instructions.discover(
      call,
      resolved,
      directory: switch (result.output?.value) {
        {'type': 'directory'} => true,
        _ => false,
      },
      verifyRead: verifyRead,
    );
  }
  return result;
}

SessionLocalToolResult _editorPage(
  String text,
  String resource,
  int? offset,
  int? limit, {
  bool selected = false,
}) {
  final lines = text.replaceAll('\r\n', '\n').split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  final first = switch (offset ?? 0) {
    < 0 => math.max(0, lines.length + offset!),
    0 => 0,
    final n when n > lines.length => math.max(0, lines.length - 100),
    final n => n - 1,
  };
  final page = <String>[];
  final length = math.min(limit ?? 2000, 2000);
  var bytes = 0;
  var next = first;
  for (; next < lines.length && next < first + length; next++) {
    final line = lines[next];
    if (line.length > 50 * 1024 && page.isEmpty) {
      final end = math.min(line.length, 2000);
      page.add('${line.substring(0, end)}… (line exceeds the 50 KiB page)');
      next++;
      break;
    }
    final size = utf8.encode(line).length + 1;
    if (bytes + size > 50 * 1024) {
      if (page.isEmpty) {
        final end = math.min(line.length, 2000);
        page.add('${line.substring(0, end)}… (line exceeds the 50 KiB page)');
        next++;
      }
      break;
    }
    page.add(line);
    bytes += size;
  }
  final more = next < lines.length;
  return SessionLocalToolResult(
    output: (
      value: <String, Object?>{
        'type': 'text',
        'offset': first + 1,
        'content': page.join('\n'),
        if (more) 'next': next + 1,
      },
    ),
    content: [
      {
        'type': 'text',
        'text': [
          if (selected)
            'Selected text in $resource (line numbers relative to the attached range):'
          else
            'Unsaved editor text in $resource:',
          for (var i = 0; i < page.length; i++) '${first + i + 1}: ${page[i]}',
          if (more) 'Continue with offset=${next + 1}.',
        ].join('\n'),
      },
    ],
  );
}

Future<SessionLocalToolResult> _search(
  OpenCodeFileWorkspace workspace,
  SessionToolInvocation call, {
  required bool grep,
}) async {
  final input = call.call.recordInput;
  final inputPath = input['path'] as String?;
  final given = !grep && (inputPath == 'undefined' || inputPath == 'null')
      ? '.'
      : inputPath ?? '.';
  final root = workspace.canonical(given);
  final pattern = input['pattern'] as String;
  if (grep && pattern.isEmpty) {
    return workspace.failureResult('Pattern must not be empty');
  }
  final action = call.call.name;
  final grant = await workspace.authorize(
    call,
    action,
    [root],
    resources: [pattern],
    save: ['*'],
  );
  void check() {
    call.cancellation.check();
    grant.checkBeforeDispatch();
    workspace.assertCurrentScope(call, action, [root]);
  }

  check();
  final kind = await workspace.inspect(root);
  if (kind == FileSystemEntityType.notFound) {
    return workspace.failureResult('Search path does not exist: $given');
  }
  bool canAccess(String candidate) {
    check();
    return workspace.visible(call, candidate) &&
        (!grep || workspace.visibleFor(call, 'read', candidate));
  }

  Future<bool> canReadAncestorIgnore(String candidate) async {
    bool authorized() =>
        workspace.alreadyAllowed(call, 'read', p.dirname(candidate)) &&
        workspace.alreadyAllowed(call, 'read', candidate);
    check();
    if (!authorized()) return false;
    try {
      if (await workspace.inspect(candidate) != FileSystemEntityType.file) {
        return false;
      }
      check();
      return authorized();
    } on AppError {
      return false;
    }
  }

  Future<bool> canInspectAncestorGitFolder(String directory) async {
    bool authorized() => workspace.alreadyAllowed(call, 'read', directory);
    check();
    if (!authorized()) return false;
    try {
      if (await workspace.inspect(directory) !=
          FileSystemEntityType.directory) {
        return false;
      }
      check();
      return authorized();
    } on AppError {
      return false;
    }
  }

  if (grep) {
    return grepOpenCodeFiles(
      absolutePath: root,
      workspaceRoot: workspace.root.path,
      pattern: pattern,
      include: input['include'] as String?,
      literal: input['literal'] as bool? ?? false,
      caseSensitive: input['caseSensitive'] as bool? ?? true,
      limit: input['limit'] as int?,
      canAccess: canAccess,
      canReadAncestorIgnore: canReadAncestorIgnore,
      canInspectAncestorGitFolder: canInspectAncestorGitFolder,
      check: check,
    );
  }
  return globOpenCodeFiles(
    absolutePath: root,
    workspaceRoot: workspace.root.path,
    pattern: pattern,
    hidden: input['hidden'] as bool? ?? false,
    limit: input['limit'] as int?,
    canAccess: canAccess,
    canReadLocalIgnore: (candidate) {
      check();
      return workspace.visibleFor(call, 'read', candidate);
    },
    canReadAncestorIgnore: canReadAncestorIgnore,
    canInspectAncestorGitFolder: canInspectAncestorGitFolder,
    check: check,
  );
}
