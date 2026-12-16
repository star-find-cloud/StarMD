// StarMD local Git tools on the OpenCode v2.5.0 ordinary tool boundary.
// The OpenCode plugin/vcs/git.ts executable backend is not used.
import 'dart:convert';
import 'dart:math' as math;

import '../../core/errors/app_error.dart';
import '../../git/repository_service.dart';
import '../file_tools/opencode_file_workspace.dart';
import '../session/session_runner.dart';
import '../session/session_tool_permission.dart';
import '../session/session_tool_registry.dart';

typedef _Json = Map<String, Object?>;

/// Keep editor coordination in the application rather than a Git-specific
/// chat flow. The host can flush/pause saves and refresh affected documents
/// around the native call; it must not ask for a separate Git confirmation.
typedef OpenCodeCheckout = Future<void> Function(
  Future<void> Function() checkout,
);

final class OpenCodeGitTools {
  OpenCodeGitTools({
    required this.workspace,
    required this.hasUnsavedDocuments,
    required this.coordinateCheckout,
  }) : _repo = RepositoryService(workspace.documents);

  final OpenCodeFileWorkspace workspace;
  final RepositoryService _repo;
  final bool Function() hasUnsavedDocuments;
  final OpenCodeCheckout coordinateCheckout;

  static const _string = {'type': 'string', 'minLength': 1};
  static const _offset = {'type': 'integer', 'minimum': 0};
  static const _maxModelDiff = 50 * 1024;

  List<SessionToolDefinition> get tools => [
    _tool(
      'git_status',
      'List this repository’s staged and unstaged paths.',
      _status,
    ),
    _tool(
      'git_diff',
      'Read an Index or worktree diff. Optionally narrow to one path. '
          'Use nextOffset with the same section and path to continue.',
      _diff,
      properties: {
        'section': {
          'enum': ['index', 'worktree'],
          'type': 'string',
        },
        'path': _string,
        'offset': _offset,
      },
    ),
    _tool(
      'git_stage',
      'Stage the saved content or deletion of one exact file.',
      (call) => _index(call, RepositoryCommand.stage),
      properties: {'path': _string},
      requiredKeys: ['path'],
    ),
    _tool(
      'git_unstage',
      'Unstage one exact file without changing the working copy.',
      (call) => _index(call, RepositoryCommand.unstage),
      properties: {'path': _string},
      requiredKeys: ['path'],
    ),
    _tool(
      'git_commit',
      'Commit the current Index only; does not stage worktree changes. '
          'Uses the configured Git identity unless both name and email are supplied.',
      _commit,
      properties: {'message': _string, 'name': _string, 'email': _string},
      requiredKeys: ['message'],
    ),
    _tool(
      'git_branches',
      'List local branches and existing remote-tracking refs.',
      _branches,
    ),
    _tool(
      'git_switch_branch',
      'Switch to an existing branch using StarMD’s normal save and stash recovery. '
          'For a remote-tracking branch, set tracking and use the exact tracking name.',
      (call) => _switch(call, create: false),
      properties: {
        'branch': _string,
        'tracking': {'type': 'boolean'},
      },
      requiredKeys: ['branch'],
    ),
    _tool(
      'git_create_branch',
      'Create a local branch from the current commit and switch to it.',
      (call) => _switch(call, create: true),
      properties: {'branch': _string},
      requiredKeys: ['branch'],
    ),
  ];

  SessionToolDefinition _tool(
    String name,
    String summary,
    Future<SessionLocalToolResult> Function(SessionToolInvocation) execute, {
    _Json properties = const {},
    List<String> requiredKeys = const [],
  }) => SessionToolDefinition(
    name: name,
    permission: name,
    handlesPermission: true,
    description: summary,
    parameters: {
      'type': 'object',
      'properties': properties,
      'required': requiredKeys,
      'additionalProperties': false,
    },
    outputSchema: const {'type': 'object'},
    execute: (call) async {
      try {
        return await execute(call);
      } on BranchStashRecovery catch (error) {
        // The switch can already have taken effect. The service kept these
        // changes in the stash; do not repeat checkout or try to undo it here.
        return SessionLocalToolResult(
          error: {
            'type': error.code.name,
            'message':
                'Git retained changes in stash ${error.oid}. '
                'Check the current branch and recover the stash before retrying.',
          },
          metadata: {'stashOid': error.oid},
        );
      } catch (error) {
        final failure = workspace.failure(error, _message(error, name));
        if (failure != null) return failure;
        rethrow;
      }
    },
  );

  String _message(Object error, String action) => switch (error) {
    AppError(code: AppErrorCode.invalidInput) when action == 'git_commit' => 'A commit needs a message and a valid Git author. Configure it or provide both name and email.',
    AppError(code: AppErrorCode.nothingStaged) =>
      'No changes are staged. This did not stage or commit anything.',
    AppError(code: AppErrorCode.unsavedDocuments) when action == 'git_stage' =>
      'Save this document before staging. No changes were staged.',
    AppError(code: AppErrorCode.unsavedDocuments) =>
      'Save the open documents before switching branches. No checkout ran.',
    AppError(code: AppErrorCode.branchSelectionChanged) => 'The branch or affected paths changed. Check the branch and worktree before retrying.',
    AppError(code: AppErrorCode.branchNeedsCommit) =>
      'Create the first commit before creating a branch.',
    AppError(code: AppErrorCode.branchNameTaken) =>
      'That branch name is already in use.',
    AppError(code: AppErrorCode.invalidBranchName) =>
      'That is not a valid Git branch name.',
    AppError(code: AppErrorCode.aiContextChanged) =>
      'The Git state changed. Check the current status before retrying.',
    AppError(code: AppErrorCode.repositoryBusy) =>
      'The repository has an active operation or Index conflicts.',
    AppError(code: AppErrorCode.pullRecoveryRequired) =>
      'Complete the existing Git recovery before changing this repository.',
    AppError(code: AppErrorCode.gitRepositoryUnavailable) ||
    AppError(
      code: AppErrorCode.gitWorkingTreeRequired,
    ) => 'The selected workspace is not an available Git working tree.',
    _ => 'Unable to run $action in the selected workspace.',
  };

  String get _root => workspace.root.path;

  Future<void Function()> _authorize(
    SessionToolInvocation call,
    Iterable<String> canonical, {
    String? action,
  }) async {
    final paths = canonical.toSet().toList();
    final permission = action ?? call.call.name;
    final grant = await workspace.authorize(call, permission, paths);
    return () {
      call.cancellation.check();
      grant.checkBeforeDispatch();
      workspace.assertCurrentScope(call, permission, paths);
    };
  }

  bool _visible(SessionToolInvocation call, String action, String relative) {
    try {
      return workspace.visibleFor(call, action, workspace.canonical(relative));
    } on AppError {
      return false;
    }
  }

  void _requireAccess(SessionToolInvocation call, String action, String path) {
    call.cancellation.check();
    if (!workspace.visibleFor(call, action, path)) {
      throw const SessionToolPermissionFailure(
        SessionPermissionFailureKind.blocked,
        'The current access does not allow this Git operation on all affected files.',
      );
    }
  }

  Future<RepositorySnapshot> _snapshot(void Function() check) => _repo.execute(
    RepositoryCommand.status,
    agent: true,
    includeDiffs: false,
    beforeDispatch: check,
  );

  // Resolve affected paths inside the selected workspace before asking the
  // ordinary permission broker once for that action and its concrete batch.
  // This is app metadata preflight, never a diff or model-visible result.
  void _preflight(SessionToolInvocation call) {
    _requireAccess(call, call.call.name, _root);
  }

  Future<SessionLocalToolResult> _status(SessionToolInvocation call) async {
    final status = await _snapshot(() => _preflight(call));
    final staged = [
      for (final path in status.staged)
        if (_visible(call, 'git_status', path)) path,
    ];
    final unstaged = [
      for (final path in status.unstaged)
        if (_visible(call, 'git_status', path)) path,
    ];
    final check = await _authorize(call, [
      _root,
      ...staged.map(workspace.canonical),
      ...unstaged.map(workspace.canonical),
    ]);
    check();
    return _success({
      'branch': status.branch,
      'head': status.headOid,
      'staged': staged,
      'unstaged': unstaged,
    });
  }

  Future<SessionLocalToolResult> _diff(SessionToolInvocation call) async {
    final input = call.call.recordInput;
    final section = input['section'] as String?;
    final offset = input['offset'] as int? ?? 0;
    if (section == null && input.containsKey('offset')) {
      return workspace.failureResult(
        'Choose index or worktree when passing a diff offset.',
      );
    }
    final raw = input['path'] as String?;
    final requested = raw == null ? null : workspace.canonical(raw);
    final before = await _snapshot(
      () => _requireAccess(call, 'git_diff', requested ?? _root),
    );
    final changed = {
      if (section != 'worktree') ...before.staged,
      if (section != 'index') ...before.unstaged,
    };
    final selected = requested == null
        ? null
        : _nativePath(before, workspace.relative(requested), changed);
    final paths = selected == null
        ? {
            for (final path in changed)
              if (_visible(call, 'git_diff', path) &&
                  _visible(call, 'read', path))
                path,
          }
        : {if (changed.contains(selected)) selected};
    final absolute = paths.map(workspace.canonical).toList();
    final checkDiff = await _authorize(call, [
      if (requested == null) _root else requested,
      ...absolute,
    ]);
    final checkRead = absolute.isEmpty
        ? null
        : await _authorize(call, [?requested, ...absolute], action: 'read');
    void beforeDiff() {
      checkDiff();
      checkRead?.call();
    }

    final status = await _repo.execute(
      RepositoryCommand.status,
      agent: true,
      diffPaths: paths,
      beforeDispatch: beforeDiff,
    );
    beforeDiff();
    final result = <String, Object?>{};
    if (section != 'worktree') {
      result['index'] = _patchPage(
        status.stagedDiff,
        offset,
        section == null ? _maxModelDiff ~/ 2 : _maxModelDiff,
      );
    }
    if (section != 'index') {
      result['worktree'] = _patchPage(
        status.worktreeDiff,
        offset,
        section == null ? _maxModelDiff ~/ 2 : _maxModelDiff,
      );
    }
    return _success(result);
  }

  Future<SessionLocalToolResult> _index(
    SessionToolInvocation call,
    RepositoryCommand command,
  ) async {
    final path = workspace.canonical(call.call.recordInput['path'] as String);
    final before = await _snapshot(
      () => _requireAccess(call, call.call.name, path),
    );
    final relative = _nativePath(before, workspace.relative(path));
    final actual = workspace.canonical(relative);
    final check = await _authorize(call, [path, actual]);
    final stage = command == RepositoryCommand.stage;
    void beforeIndex() {
      check();
      if (stage) {
        _requireAccess(call, 'read', actual);
        if (workspace.editorFor?.call(actual)?.dirty == true ||
            workspace.editorFor?.call(path)?.dirty == true) {
          throw const AppError(AppErrorCode.unsavedDocuments);
        }
      }
    }

    final status = await _repo.execute(
      command,
      agent: true,
      includeDiffs: false,
      path: relative,
      beforeDispatch: beforeIndex,
    );
    return _success({
      'path': relative,
      'staged': _containsPath(status.staged, relative, status.ignoreCase),
      'unstaged': _containsPath(status.unstaged, relative, status.ignoreCase),
    });
  }

  // Prefer Git's spelling. Do not treat distinct case-colliding paths as
  // aliases, and never fold the set used by the native diff authorization.
  String _nativePath(
    RepositorySnapshot status,
    String requested, [
    Set<String>? candidates,
  ]) {
    if (!status.ignoreCase) return requested;
    final changed = candidates ?? {...status.staged, ...status.unstaged};
    if (changed.contains(requested)) return requested;
    final aliases = changed.where(
      (path) => path.toLowerCase() == requested.toLowerCase(),
    );
    if (aliases.length > 1) throw const AppError(AppErrorCode.invalidPath);
    return aliases.firstOrNull ?? requested;
  }

  bool _containsPath(List<String> paths, String path, bool ignoreCase) =>
      paths.contains(path) ||
      ignoreCase &&
          paths.any((other) => other.toLowerCase() == path.toLowerCase());

  Future<SessionLocalToolResult> _commit(SessionToolInvocation call) async {
    final input = call.call.recordInput;
    final before = await _snapshot(() => _preflight(call));
    if (before.staged.isEmpty) throw const AppError(AppErrorCode.nothingStaged);
    final paths = before.staged.map(workspace.canonical).toList();
    final check = await _authorize(call, [_root, ...paths]);
    final after = await _repo.execute(
      RepositoryCommand.commit,
      agent: true,
      includeDiffs: false,
      expectedIndex: before,
      beforeDispatch: check,
      name: input['name'] as String?,
      email: input['email'] as String?,
      message: input['message'] as String,
    );
    return _success({
      'branch': after.branch,
      'commit': after.headOid,
      'paths': before.staged,
    });
  }

  Future<SessionLocalToolResult> _branches(SessionToolInvocation call) async {
    final check = await _authorize(call, [_root]);
    final catalog = await _repo.branchCatalog(
      agent: true,
      beforeDispatch: check,
    );
    check();
    return _success({
      'branch': catalog.branch,
      'head': catalog.headOid,
      'branches': [
        for (final branch in catalog.branches)
          {
            'name': branch.name,
            'tracking': branch.remoteBranch,
            'current': branch.current,
            if (branch.upstream != null) 'upstream': branch.upstream,
          },
      ],
    });
  }

  Future<SessionLocalToolResult> _switch(
    SessionToolInvocation call, {
    required bool create,
  }) async {
    final args = call.call.recordInput;
    final name = args['branch'] as String;
    final tracking = args['tracking'] == true;
    void preflight() => _preflight(call);
    final from = await _repo.branchCatalog(
      agent: true,
      beforeDispatch: preflight,
    );
    final target = create
        ? null
        : from.branches
              .where(
                (branch) => tracking
                    ? branch.remoteBranch == name
                    : branch.remoteBranch == null && branch.name == name,
              )
              .firstOrNull;
    if (!create && target == null) {
      return workspace.failureResult(
        'That branch is not available. Use git_branches to list exact branch names.',
      );
    }
    final plan = await _repo.planBranchSwitch(
      from: from,
      target: target,
      newName: create ? name : null,
      agent: true,
      beforeDispatch: preflight,
    );
    final paths = plan.affectedPaths.map(workspace.canonical).toList();
    final check = await _authorize(call, [_root, ...paths]);
    void beforeCheckout() {
      check();
      if (hasUnsavedDocuments()) {
        throw const AppError(AppErrorCode.unsavedDocuments);
      }
    }

    await coordinateCheckout(() async {
      if (create) {
        await _repo.createAndSwitchBranch(
          name,
          from,
          expectedPlan: plan,
          agent: true,
          beforeDispatch: beforeCheckout,
        );
      } else {
        await _repo.switchBranch(
          target!,
          from,
          expectedPlan: plan,
          agent: true,
          beforeDispatch: beforeCheckout,
        );
      }
    });
    // Native checkout pinned the destination ref in its own transaction.
    // A second queued catalog read could describe someone else's later switch.
    return _success({'branch': plan.targetBranch, 'head': plan.targetOid});
  }

  SessionLocalToolResult _success(_Json data) => SessionLocalToolResult(
    output: (value: data),
    content: [
      {'type': 'text', 'text': jsonEncode(data)},
    ],
  );

  _Json _patchPage(String patch, int offset, int budget) {
    var start = math.min(offset, patch.length);
    if (start > 0 && start < patch.length) {
      final unit = patch.codeUnitAt(start);
      if (unit >= 0xdc00 && unit <= 0xdfff) start--;
    }
    var end = start;
    var bytes = 0;
    // JSON encoding can use two characters for a line ending or six for a
    // control. Budget the serialized tool response, not just patch bytes.
    for (final rune in patch.substring(start).runes) {
      final width = switch (rune) {
        8 || 9 || 10 || 12 || 13 || 34 || 92 => 2,
        < 32 => 6,
        <= 0x7f => 1,
        <= 0x7ff => 2,
        <= 0xffff => 3,
        _ => 4,
      };
      if (bytes + width > budget - 128) break;
      bytes += width;
      end += rune <= 0xffff ? 1 : 2;
    }
    return {
      'text': patch.substring(start, end),
      'offset': start,
      if (end < patch.length) 'nextOffset': end,
    };
  }
}
