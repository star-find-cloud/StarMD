part of 'repository_service.dart';

/// [name] is the local checkout destination, including for a remote row.
typedef RepositoryBranch = ({
  String name,
  String? remoteBranch,
  String? remote,
  String? upstream,
  bool current,
  bool createLocal,
});

class BranchCatalog implements RepositoryHead {
  const BranchCatalog(this.branch, this.headOid, this.branches);
  @override
  final String branch;
  @override
  final String? headOid;
  final List<RepositoryBranch> branches;
}

enum RepositoryBranchPlanMode {
  unchanged,
  switchLocal,
  createLocal,
  trackRemote,
}

/// A branch operation's native identities and affected paths, not an approval.
/// Only the repository worker can create it. The caller authorizes the paths
/// and the worker verifies the plan again before any branch or stash write.
final class RepositoryBranchPlan implements RepositoryHead {
  RepositoryBranchPlan._({
    required this.branch,
    required this.headOid,
    required this.targetBranch,
    required this.targetOid,
    required this.mode,
    required this.affectedPaths,
    required this._root,
    required this._selected,
    required this._newName,
  });

  @override
  final String branch;
  @override
  final String? headOid;
  final String targetBranch;
  final String? targetOid;
  final RepositoryBranchPlanMode mode;

  /// Sorted, exact worktree-relative Git paths. Contents are never included.
  final List<String> affectedPaths;
  final String _root;
  final RepositoryBranch? _selected;
  final String? _newName;
}

extension RepositoryBranches on RepositoryService {
  Future<List<RepositoryBranch>> listBranches() =>
      _withBranches(_branchChoices);

  Future<BranchCatalog> branchCatalog({
    bool agent = false,
    void Function()? beforeDispatch,
  }) => _withBranches(
    (repo) {
      final head = repo.isBranchUnborn ? null : repo.head;
      final oid = head?.target;
      try {
        return BranchCatalog(
          _branch(repo, head),
          oid?.sha,
          List.unmodifiable(_branchChoices(repo)),
        );
      } finally {
        oid?.free();
        head?.free();
      }
    },
    agent: agent,
    beforeDispatch: beforeDispatch,
  );

  Future<RepositoryBranchPlan> planBranchSwitch({
    required RepositoryHead from,
    RepositoryBranch? target,
    String? newName,
    bool agent = false,
    void Function()? beforeDispatch,
  }) {
    if ((target == null) == (newName == null)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) {
        final choices = _checkBranchSource(repo, branch, headOid, target);
        if (newName != null) _checkNewBranch(newName, headOid, choices);
        return _branchPlan(repo, branch, headOid, target, newName);
      },
      agent: agent,
      beforeDispatch: beforeDispatch,
    );
  }

  Future<void> switchBranch(
    RepositoryBranch target,
    RepositoryHead from, {
    RepositoryBranchPlan? expectedPlan,
    bool agent = false,
    void Function()? beforeDispatch,
  }) {
    if (agent && expectedPlan == null) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) => _switchBranch(
        repo,
        branch,
        headOid,
        selected: target,
        expectedPlan: expectedPlan,
      ),
      agent: agent,
      beforeDispatch: beforeDispatch,
    );
  }

  /// Creates a local branch at the reviewed HEAD and checks it out.
  Future<void> createAndSwitchBranch(
    String name,
    RepositoryHead from, {
    RepositoryBranchPlan? expectedPlan,
    bool agent = false,
    void Function()? beforeDispatch,
  }) {
    if (agent && expectedPlan == null) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) => _switchBranch(
        repo,
        branch,
        headOid,
        newName: name,
        expectedPlan: expectedPlan,
      ),
      agent: agent,
      beforeDispatch: beforeDispatch,
    );
  }

  Future<T> _withBranches<T>(
    T Function(Repository) operation, {
    bool agent = false,
    void Function()? beforeDispatch,
  }) => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    final root = agent ? store.root.absolute.path : store.root.path;
    beforeDispatch?.call();
    return _branchWorker(root, operation, agent: agent);
  });
}

Future<T> _branchWorker<T>(
  String root,
  T Function(Repository) operation, {
  required bool agent,
}) => Isolate.run(() {
  if (!agent) {
    final type = FileSystemEntity.typeSync('$root/.git', followLinks: false);
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.file) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }
  try {
    final repo = agent ? _openAgentRepository(root) : Repository.open(root);
    try {
      return operation(repo);
    } finally {
      repo.free();
    }
  } on AppError {
    rethrow;
  } catch (_) {
    throw const AppError(AppErrorCode.gitFailed);
  }
});

List<RepositoryBranch> _branchChoices(Repository repo) {
  final local = <String, RepositoryBranch>{};
  final choices = <RepositoryBranch>[];
  final branches = repo.branchesLocal;
  try {
    for (final branch in branches) {
      final upstream = branch.upstreamOrNull;
      try {
        local[branch.name] = (
          name: branch.name,
          remoteBranch: null,
          remote: null,
          upstream: upstream?.name,
          current: branch.isHead,
          createLocal: false,
        );
      } finally {
        upstream?.free();
      }
    }
  } finally {
    for (final branch in branches) {
      branch.free();
    }
  }
  choices.addAll(local.values);
  final remotes = repo.branchesRemote;
  try {
    for (final branch in remotes) {
      final tracking = branch.name;
      final remote = branch.remoteName;
      final prefix = '$remote/';
      if (!tracking.startsWith(prefix)) continue;
      final name = tracking.substring(prefix.length);
      final ref = Reference.lookup(repo: repo, name: 'refs/remotes/$tracking');
      try {
        if (ref.type == ReferenceType.direct) {
          final matches =
              local.values.where((b) => b.upstream == ref.name).toList()
                ..sort((a, b) => a.name.compareTo(b.name));
          final existing =
              matches.where((b) => b.current).firstOrNull ??
              matches.where((b) => b.name == name).firstOrNull ??
              matches.firstOrNull;
          choices.add((
            name:
                existing?.name ??
                _availableBranchName(name, tracking, local.keys),
            remoteBranch: tracking,
            remote: remote,
            upstream: null,
            current: existing?.current ?? false,
            createLocal: existing == null,
          ));
        }
      } finally {
        ref.free();
      }
    }
  } finally {
    for (final branch in remotes) {
      branch.free();
    }
  }
  choices.sort((a, b) {
    if (a.current != b.current) return a.current ? -1 : 1;
    return (a.remoteBranch ?? a.name).compareTo(b.remoteBranch ?? b.name);
  });
  return choices;
}

bool _branchNamesConflict(String a, String b) {
  final left = a.toLowerCase();
  final right = b.toLowerCase();
  return left == right ||
      left.startsWith('$right/') ||
      right.startsWith('$left/');
}

String _availableBranchName(
  String name,
  String tracking,
  Iterable<String> local,
) {
  bool occupied(String candidate) =>
      local.any((branch) => _branchNamesConflict(branch, candidate));

  if (!occupied(name)) return name;
  final base = tracking.replaceAll('/', '-');
  var candidate = base;
  for (var suffix = 2; occupied(candidate); suffix++) {
    candidate = '$base-$suffix';
  }
  return candidate;
}

List<RepositoryBranch> _checkBranchSource(
  Repository repo,
  String expectedBranch,
  String? expectedOid,
  RepositoryBranch? selected,
) {
  if (File('${repo.path}/starmd-pull.json').existsSync()) {
    throw const AppError(AppErrorCode.pullRecoveryRequired);
  }
  final index = repo.index;
  try {
    if (repo.state != GitRepositoryState.none || index.hasConflicts) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
  } finally {
    index.free();
  }
  _checkBranchHead(repo, expectedBranch, expectedOid);
  final choices = _branchChoices(repo);
  if (selected != null && !choices.contains(selected)) {
    throw const AppError(AppErrorCode.branchSelectionChanged);
  }
  return choices;
}

void _checkBranchHead(Repository repo, String branchName, String? oid) {
  final head = repo.isBranchUnborn ? null : repo.head;
  final actualOid = head?.target;
  try {
    if (actualOid?.sha != oid || _branch(repo, head) != branchName) {
      throw const AppError(AppErrorCode.branchSelectionChanged);
    }
  } finally {
    actualOid?.free();
    head?.free();
  }
}

void _checkNewBranch(String name, String? oid, List<RepositoryBranch> choices) {
  if (oid == null) throw const AppError(AppErrorCode.branchNeedsCommit);
  if (name.startsWith('-') ||
      name.toUpperCase() == 'HEAD' ||
      !Reference.isValidName('refs/heads/$name') ||
      !Branch.isNameValid(name)) {
    throw const AppError(AppErrorCode.invalidBranchName);
  }
  if (choices.any(
    (b) => b.remote == null && _branchNamesConflict(b.name, name),
  )) {
    throw const AppError(AppErrorCode.branchNameTaken);
  }
}

RepositoryBranchPlan _branchPlan(
  Repository repo,
  String expectedBranch,
  String? expectedOid,
  RepositoryBranch? selected,
  String? newName,
) {
  final name = newName ?? selected!.name;
  final mode = newName != null
      ? RepositoryBranchPlanMode.createLocal
      : selected!.current
      ? RepositoryBranchPlanMode.unchanged
      : selected.createLocal
      ? RepositoryBranchPlanMode.trackRemote
      : RepositoryBranchPlanMode.switchLocal;
  final String? targetOid;
  if (mode == RepositoryBranchPlanMode.switchLocal ||
      mode == RepositoryBranchPlanMode.trackRemote) {
    final tracking = mode == RepositoryBranchPlanMode.trackRemote;
    final destination = Branch.lookup(
      repo: repo,
      name: tracking ? selected!.remoteBranch! : name,
      type: tracking ? GitBranch.remote : GitBranch.local,
    );
    final oid = destination.target;
    try {
      targetOid = oid.sha;
    } finally {
      oid.free();
      destination.free();
    }
  } else {
    targetOid = expectedOid;
  }
  final paths = <String>{};
  if (mode != RepositoryBranchPlanMode.unchanged) {
    void include(Diff diff) {
      try {
        for (final delta in diff.deltas) {
          if (delta.status == GitDelta.unmodified ||
              delta.status == GitDelta.ignored) {
            continue;
          }
          // A renamed/copied entry has two distinct path identities.
          paths.add(delta.oldFile.path);
          paths.add(delta.newFile.path);
        }
      } finally {
        diff.free();
      }
    }

    final original = expectedOid == null ? null : repo.headCommit;
    final originalTree = original?.tree;
    final index = repo.index;
    try {
      if (targetOid != expectedOid) {
        final oid = Oid.fromSHAParse(targetOid!);
        try {
          final commit = Commit.lookup(repo: repo, oid: oid);
          try {
            final targetTree = commit.tree;
            try {
              include(
                Diff.treeToTree(
                  repo: repo,
                  oldTree: originalTree,
                  newTree: targetTree,
                ),
              );
            } finally {
              targetTree.free();
            }
          } finally {
            commit.free();
          }
        } finally {
          oid.free();
        }
      }
      // Treat staged-only, unstaged-only, and untracked changes equally:
      // withStashedChanges owns all three, even when the target tree is equal.
      include(Diff.treeToIndex(repo: repo, tree: originalTree, index: index));
      include(
        Diff.indexToWorkdir(
          repo: repo,
          index: index,
          flags: const {GitDiff.includeUntracked, GitDiff.recurseUntrackedDirs},
        ),
      );
    } finally {
      index.free();
      originalTree?.free();
      original?.free();
    }
  }
  return RepositoryBranchPlan._(
    branch: expectedBranch,
    headOid: expectedOid,
    targetBranch: name,
    targetOid: targetOid,
    mode: mode,
    affectedPaths: List.unmodifiable(paths.toList()..sort()),
    root: repo.workdir,
    selected: selected,
    newName: newName,
  );
}

void _switchBranch(
  Repository repo,
  String expectedBranch,
  String? expectedOid, {
  RepositoryBranch? selected,
  String? newName,
  RepositoryBranchPlan? expectedPlan,
}) {
  void checkOriginal() => _checkBranchHead(repo, expectedBranch, expectedOid);
  final choices = _checkBranchSource(
    repo,
    expectedBranch,
    expectedOid,
    selected,
  );
  if (newName != null) _checkNewBranch(newName, expectedOid, choices);
  if (expectedPlan != null) {
    final actual = _branchPlan(
      repo,
      expectedBranch,
      expectedOid,
      selected,
      newName,
    );
    if (!p.equals(actual._root, expectedPlan._root) ||
        actual.branch != expectedPlan.branch ||
        actual.headOid != expectedPlan.headOid ||
        actual.targetBranch != expectedPlan.targetBranch ||
        actual.targetOid != expectedPlan.targetOid ||
        actual.mode != expectedPlan.mode ||
        actual._selected != expectedPlan._selected ||
        actual._newName != expectedPlan._newName ||
        !expectedPlan.affectedPaths.toSet().containsAll(actual.affectedPaths)) {
      throw const AppError(AppErrorCode.branchSelectionChanged);
    }
  }
  if (selected?.current == true) return;
  final name = newName ?? selected!.name;
  final tracking = selected?.remoteBranch;
  Branch? created;

  try {
    if (newName != null) {
      final oid = Oid.fromSHAParse(expectedOid!);
      try {
        final commit = Commit.lookup(repo: repo, oid: oid);
        try {
          created = Branch.create(repo: repo, name: name, target: commit);
        } finally {
          commit.free();
        }
      } finally {
        oid.free();
      }
    } else if (tracking != null && selected!.createLocal) {
      final remote = Branch.lookup(
        repo: repo,
        name: tracking,
        type: GitBranch.remote,
      );
      final oid = remote.target;
      try {
        if (expectedPlan != null && oid.sha != expectedPlan.targetOid) {
          throw const AppError(AppErrorCode.branchSelectionChanged);
        }
        final commit = Commit.lookup(repo: repo, oid: oid);
        try {
          created = Branch.create(repo: repo, name: name, target: commit);
          created.setUpstream(tracking);
        } finally {
          commit.free();
        }
      } finally {
        oid.free();
        remote.free();
      }
    }
    late String destinationOid;
    withStashedChanges(
      repo,
      description: 'StarMD: $expectedBranch -> $name',
      verifyOriginal: checkOriginal,
      verifyDestination: () => _checkBranchHead(repo, name, destinationOid),
      change: () {
        Checkout.switchBranch(
          repo: repo,
          name: name,
          validate: (branch) {
            checkOriginal();
            final oid = branch.target;
            try {
              destinationOid = oid.sha;
            } finally {
              oid.free();
            }
            if ((newName != null && destinationOid != expectedOid) ||
                (expectedPlan != null &&
                    destinationOid != expectedPlan.targetOid)) {
              throw const AppError(AppErrorCode.branchSelectionChanged);
            }
            if (branch.isCheckedOut) {
              throw const AppError(AppErrorCode.repositoryBusy);
            }
            if (repo.status.isNotEmpty) {
              throw const AppError(AppErrorCode.worktreeNotClean);
            }
          },
        );
      },
    );
  } catch (_) {
    if (created != null && !created.isCheckedOut) {
      final fresh = Branch.lookup(repo: repo, name: name);
      try {
        if (fresh.target.sha == created.target.sha) {
          Branch.delete(repo: repo, name: name);
        }
      } finally {
        fresh.free();
      }
    }
    rethrow;
  } finally {
    created?.free();
  }
}
