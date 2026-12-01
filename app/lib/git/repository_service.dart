import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';

import '../core/errors/app_error.dart';
import '../files/document_store.dart';

enum RepositoryCommand { init, status, stage, unstage, commit }

class RepositorySnapshot {
  const RepositorySnapshot(
    this.branch,
    this.staged,
    this.unstaged,
    this.stagedDiff,
    this.worktreeDiff,
    this.history,
  );
  final String branch;
  final List<String> staged;
  final List<String> unstaged;
  final String stagedDiff;
  final String worktreeDiff;
  final List<String> history;
}

class RepositoryService {
  RepositoryService(this.store);
  final DocumentStore store;
  Future<RepositorySnapshot> execute(
    RepositoryCommand command, {
    String? path,
    String? name,
    String? email,
    String? message,
  }) => store.queue.run(() async {
    if (path != null) await store.resolve(path, markdownOnly: false);
    await PlatformSpecific.initialize();
    final root = store.root.path;
    try {
      return await _background(root, command, path, name, email, message);
    } on AppError {
      rethrow;
    } catch (_) {
      throw const AppError(AppErrorCode.gitFailed);
    }
  });
}

// This closure is deliberately outside the service instance and queue scope.
Future<RepositorySnapshot> _background(
  String root,
  RepositoryCommand command,
  String? path,
  String? name,
  String? email,
  String? message,
) => Isolate.run(() => _execute(root, command, path, name, email, message));

RepositorySnapshot _execute(
  String root,
  RepositoryCommand command,
  String? path,
  String? name,
  String? email,
  String? message,
) {
  final repo = command == RepositoryCommand.init
      ? Repository.init(path: root, initialHead: 'main')
      : Repository.open(root);
  try {
    final index = repo.index;
    try {
      if (command != RepositoryCommand.status &&
          File('$root/.git/starmd-pull.json').existsSync()) {
        throw const AppError(AppErrorCode.pullRecoveryRequired);
      }
      if (command != RepositoryCommand.status &&
          command != RepositoryCommand.init &&
          (repo.state != GitRepositoryState.none || index.hasConflicts)) {
        throw const AppError(AppErrorCode.repositoryBusy);
      }
      if (command == RepositoryCommand.stage) {
        if (File('$root/$path').existsSync()) {
          index.add(path!);
        } else {
          index.remove(path!);
        }
        index.write();
        index.read();
      }
      if (command == RepositoryCommand.unstage) {
        if (repo.isBranchUnborn) {
          index.remove(path!);
          index.write();
        } else {
          final head = repo.headCommit;
          try {
            repo.resetDefault(oid: head.oid, pathspec: [path!]);
          } finally {
            head.free();
          }
        }
        index.read();
      }
      if (command == RepositoryCommand.commit) {
        if (name == null ||
            name.trim().isEmpty ||
            email == null ||
            !email.contains('@') ||
            message == null ||
            message.trim().isEmpty) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        final parent = repo.isBranchUnborn ? null : repo.headCommit;
        final previousTree = parent?.tree;
        final diff = Diff.treeToIndex(
          repo: repo,
          tree: previousTree,
          index: index,
        );
        try {
          if (diff.length == 0) {
            throw const AppError(AppErrorCode.nothingStaged);
          }
        } finally {
          diff.free();
          previousTree?.free();
        }
        final signature = Signature.create(
          name: name.trim(),
          email: email.trim(),
        );
        final treeId = index.writeTree();
        final tree = Tree.lookup(repo: repo, oid: treeId);
        try {
          Commit.create(
            repo: repo,
            updateRef: 'HEAD',
            author: signature,
            committer: signature,
            message: message,
            tree: tree,
            parents: [?parent],
          ).free();
        } finally {
          tree.free();
          treeId.free();
          signature.free();
          parent?.free();
        }
      }
      final statuses = repo.status;
      final staged = <String>[];
      final unstaged = <String>[];
      for (final entry in statuses.entries) {
        if (entry.value.any(
          (s) => {
            GitStatus.indexNew,
            GitStatus.indexModified,
            GitStatus.indexDeleted,
            GitStatus.indexRenamed,
            GitStatus.indexTypeChange,
          }.contains(s),
        )) {
          staged.add(entry.key);
        }
        if (entry.value.any(
          (s) => {
            GitStatus.wtNew,
            GitStatus.wtModified,
            GitStatus.wtDeleted,
            GitStatus.wtRenamed,
            GitStatus.wtTypeChange,
            GitStatus.conflicted,
          }.contains(s),
        )) {
          unstaged.add(entry.key);
        }
      }
      final head = repo.isBranchUnborn ? null : repo.headCommit;
      final tree = head?.tree;
      final cached = Diff.treeToIndex(repo: repo, tree: tree, index: index);
      final working = Diff.indexToWorkdir(
        repo: repo,
        index: index,
        flags: {
          GitDiff.includeUntracked,
          GitDiff.showUntrackedContent,
          GitDiff.recurseUntrackedDirs,
        },
      );
      final history = <String>[];
      try {
        var current = head;
        // Bounded first-parent history; no unbounded native traversal on mobile.
        for (var i = 0; current != null && i < 50; i++) {
          history.add(
            '${current.oid.sha.substring(0, 8)} ${current.message.trim()}',
          );
          final parents = current.parents;
          final next = parents.isEmpty
              ? null
              : Commit.lookup(repo: repo, oid: parents.first);
          for (final oid in parents) {
            oid.free();
          }
          if (current != head) current.free();
          current = next;
        }
        if (current != null && current != head) current.free();
        final ref = repo.isBranchUnborn ? null : repo.head;
        try {
          return RepositorySnapshot(
            ref?.shorthand ??
                File('$root/.git/HEAD')
                    .readAsStringSync()
                    .trim()
                    .replaceFirst('ref: refs/heads/', ''),
            List.unmodifiable(staged),
            List.unmodifiable(unstaged),
            cached.patch,
            working.patch,
            List.unmodifiable(history),
          );
        } finally {
          ref?.free();
        }
      } finally {
        cached.free();
        working.free();
        tree?.free();
        head?.free();
      }
    } finally {
      index.free();
    }
  } finally {
    repo.free();
  }
}
