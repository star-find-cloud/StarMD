part of 'repository_service.dart';

typedef RepositoryBranch = ({String name, String? remoteBranch, bool current});

extension RepositoryBranches on RepositoryService {
  Future<List<RepositoryBranch>> listBranches() =>
      _withBranches(_branchChoices);

  Future<void> switchBranch(RepositoryBranch target, RepositorySnapshot from) {
    final branch = from.branch;
    final headOid = from.headOid;
    return _withBranches(
      (repo) => _switchBranch(repo, target, branch, headOid),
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
      if (FileSystemEntity.typeSync('$root/.git', followLinks: false) !=
          FileSystemEntityType.directory) {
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
  final local = <String>{};
  final choices = <RepositoryBranch>[];
  final branches = repo.branchesLocal;
  try {
    for (final branch in branches) {
      local.add(branch.name);
      choices.add((
        name: branch.name,
        remoteBranch: null,
        current: branch.isHead,
      ));
    }
  } finally {
    for (final branch in branches) {
      branch.free();
    }
  }
  final remotes = repo.branchesRemote;
  try {
    for (final branch in remotes) {
      final tracking = branch.name;
      final prefix = '${branch.remoteName}/';
      if (!tracking.startsWith(prefix)) continue;
      final name = tracking.substring(prefix.length);
      if (local.contains(name)) continue;
      final ref = Reference.lookup(repo: repo, name: 'refs/remotes/$tracking');
      try {
        if (ref.type == ReferenceType.direct) {
          choices.add((name: name, remoteBranch: tracking, current: false));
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

void _switchBranch(
  Repository repo,
  RepositoryBranch target,
  String expectedBranch,
  String? expectedOid,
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
  void checkHead(String branchName, String? oid) {
    final head = repo.isBranchUnborn ? null : repo.head;
    try {
      if (head?.target.sha != oid ||
          _branch(repo.workdir, head) != branchName) {
        throw const AppError(AppErrorCode.branchSelectionChanged);
      }
    } finally {
      head?.free();
    }
  }

  void checkOriginal() => checkHead(expectedBranch, expectedOid);
  checkOriginal();
  if (!_branchChoices(repo).contains(target)) {
    throw const AppError(AppErrorCode.branchSelectionChanged);
  }
  if (target.current) return;
  final tracking = target.remoteBranch;
  Branch? created;

  try {
    if (tracking != null) {
      final remote = Branch.lookup(
        repo: repo,
        name: tracking,
        type: GitBranch.remote,
      );
      try {
        final commit = Commit.lookup(repo: repo, oid: remote.target);
        try {
          created = Branch.create(
            repo: repo,
            name: target.name,
            target: commit,
          );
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
      description: 'StarMD: $expectedBranch -> ${target.name}',
      verifyOriginal: checkOriginal,
      verifyDestination: () => checkHead(target.name, destinationOid),
      change: () {
        Checkout.switchBranch(
          repo: repo,
          name: target.name,
          validate: (branch) {
            checkOriginal();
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
      final fresh = Branch.lookup(repo: repo, name: target.name);
      try {
        if (fresh.target.sha == created.target.sha) {
          Branch.delete(repo: repo, name: target.name);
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
