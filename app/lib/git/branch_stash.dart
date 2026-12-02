import 'dart:io';

import 'package:git2dart/git2dart.dart';

import '../core/errors/app_error.dart';

class BranchStashRecovery extends AppError {
  const BranchStashRecovery(this.oid) : super(AppErrorCode.branchStashRetained);
  final String oid;
}

/// Runs a worktree change with the user's staged, unstaged and untracked
/// content stored in Git. A failed write may only replay onto a known baseline.
void withStashedChanges(
  Repository repo, {
  required String description,
  required void Function() verifyOriginal,
  required void Function() verifyDestination,
  required void Function() change,
}) {
  if (repo.status.isEmpty) {
    change();
    return;
  }
  final signature = Signature.create(name: 'StarMD', email: 'starmd@localhost');
  late final String stash;
  try {
    final oid = Stash.create(
      repo: repo,
      stasher: signature,
      message: description,
      flags: {GitStash.includeUntracked},
    );
    try {
      stash = oid.sha;
    } finally {
      oid.free();
    }
  } finally {
    signature.free();
  }
  try {
    change();
  } catch (_) {
    try {
      _restoreBranchStash(repo, stash, verifyOriginal);
    } catch (_) {
      throw BranchStashRecovery(stash);
    }
    rethrow;
  }
  _restoreBranchStash(repo, stash, verifyDestination);
}

void _restoreBranchStash(
  Repository repo,
  String oid,
  void Function() verifyHead,
) {
  int findEntry() {
    final entries = Stash.list(repo);
    try {
      return entries.firstWhere((entry) => entry.oid.sha == oid).index;
    } finally {
      for (final entry in entries) {
        entry.oid.free();
      }
    }
  }

  try {
    verifyHead();
    if (repo.status.isNotEmpty) throw BranchStashRecovery(oid);
    // libgit2 can report success for an untracked file colliding with a
    // tracked destination. Check the stash's untracked tree before applying.
    for (final path in _untrackedStashPaths(repo, oid)) {
      var parent = repo.workdir;
      final parts = path.split('/');
      for (var i = 0; i < parts.length; i++) {
        parent = '$parent/${parts[i]}';
        final type = FileSystemEntity.typeSync(parent, followLinks: false);
        if (type == FileSystemEntityType.notFound) break;
        if (i == parts.length - 1 || type != FileSystemEntityType.directory) {
          throw BranchStashRecovery(oid);
        }
      }
    }
    Stash.apply(
      repo: repo,
      index: findEntry(),
      reinstateIndex: true,
      strategy: {GitCheckout.safe, GitCheckout.dontOverwriteIgnored},
    );
    final index = repo.index;
    try {
      if (index.hasConflicts) throw BranchStashRecovery(oid);
    } finally {
      index.free();
    }
    verifyHead();
    Stash.drop(repo: repo, index: findEntry());
  } catch (_) {
    throw BranchStashRecovery(oid);
  }
}

List<String> _untrackedStashPaths(Repository repo, String oid) {
  final id = Oid.fromSHA(repo, oid);
  Commit? stash;
  List<Oid> parents = [];
  Commit? untracked;
  Tree? tree;
  Diff? diff;
  try {
    stash = Commit.lookup(repo: repo, oid: id);
    parents = stash.parents;
    if (parents.length < 3) return [];
    untracked = Commit.lookup(repo: repo, oid: parents[2]);
    tree = untracked.tree;
    diff = Diff.treeToTree(repo: repo, oldTree: null, newTree: tree);
    return [for (final delta in diff.deltas) delta.newFile.path];
  } finally {
    diff?.free();
    tree?.free();
    untracked?.free();
    for (final parent in parents) {
      parent.free();
    }
    stash?.free();
    id.free();
  }
}
