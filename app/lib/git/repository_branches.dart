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

extension RepositoryBranches on RepositoryService {
  Future<List<RepositoryBranch>> listBranches() =>
      _withBranches(_branchChoices);

  Future<BranchCatalog> branchCatalog() => _withBranches((repo) {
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
  });

  Future<void> switchBranch(RepositoryBranch target, RepositoryHead from) {
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) => _switchBranch(repo, branch, headOid, selected: target),
    );
  }

  /// Creates a local branch at the reviewed HEAD and checks it out.
  Future<void> createAndSwitchBranch(String name, RepositoryHead from) {
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) => _switchBranch(repo, branch, headOid, newName: name),
    );
  }

  Future<T> _withBranches<T>(T Function(Repository) operation) =>
      store.queue.run(() async {
        await store.resolveDirectory('');
        await PlatformSpecific.initialize();
        return _branchWorker(store.root.path, operation);
      });
}

Future<T> _branchWorker<T>(String root, T Function(Repository) operation) =>
    Isolate.run(() {
      final type = FileSystemEntity.typeSync('$root/.git', followLinks: false);
      if (type != FileSystemEntityType.directory &&
          type != FileSystemEntityType.file) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      try {
        final repo = Repository.open(root);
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

void _switchBranch(
  Repository repo,
  String expectedBranch,
  String? expectedOid, {
  RepositoryBranch? selected,
  String? newName,
}) {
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
  void checkHead(String branchName, String? oid) {
    final head = repo.isBranchUnborn ? null : repo.head;
    try {
      if (head?.target.sha != oid || _branch(repo, head) != branchName) {
        throw const AppError(AppErrorCode.branchSelectionChanged);
      }
    } finally {
      head?.free();
    }
  }

  void checkOriginal() => checkHead(expectedBranch, expectedOid);
  checkOriginal();
  final choices = _branchChoices(repo);
  if (selected != null && !choices.contains(selected)) {
    throw const AppError(AppErrorCode.branchSelectionChanged);
  }
  if (selected?.current == true) return;
  final name = newName ?? selected!.name;
  final tracking = selected?.remoteBranch;
  Branch? created;

  try {
    if (newName != null) {
      if (expectedOid == null) {
        throw const AppError(AppErrorCode.branchNeedsCommit);
      }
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
      final oid = Oid.fromSHAParse(expectedOid);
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
      try {
        final commit = Commit.lookup(repo: repo, oid: remote.target);
        try {
          created = Branch.create(repo: repo, name: name, target: commit);
          created.setUpstream(tracking);
        } finally {
          commit.free();
        }
      } finally {
        remote.free();
      }
    }
    late String destinationOid;
    withStashedChanges(
      repo,
      description: 'StarMD: $expectedBranch -> $name',
      verifyOriginal: checkOriginal,
      verifyDestination: () => checkHead(name, destinationOid),
      change: () {
        Checkout.switchBranch(
          repo: repo,
          name: name,
          validate: (branch) {
            checkOriginal();
            if (newName != null && branch.target.sha != expectedOid) {
              throw const AppError(AppErrorCode.branchSelectionChanged);
            }
            if (branch.isCheckedOut) {
              throw const AppError(AppErrorCode.repositoryBusy);
            }
            if (repo.status.isNotEmpty) {
              throw const AppError(AppErrorCode.worktreeNotClean);
            }
            final oid = branch.target;
            try {
              destinationOid = oid.sha;
            } finally {
              oid.free();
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
