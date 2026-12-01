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
  static bool validCommit(String name, String email, String message) =>
      name.trim().isNotEmpty &&
      !RegExp(r'[<>\r\n\x00]').hasMatch(name) &&
      RegExp(r'^[^\s@<>]+@[^\s@<>]+$').hasMatch(email.trim()) &&
      message.trim().isNotEmpty &&
      !message.contains('\u0000');
  Future<RepositorySnapshot> execute(
    RepositoryCommand command, {
    String? path,
    String? name,
    String? email,
    String? message,
  }) => store.queue.run(() async {
    await store.resolveDirectory('');
    if ((command == RepositoryCommand.stage ||
            command == RepositoryCommand.unstage) &&
        path == null) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (path != null) await store.validateRepositoryPath(path);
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
  final metadataType = FileSystemEntity.typeSync(
    '$root/.git',
    followLinks: false,
  );
  if (metadataType == FileSystemEntityType.link) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  final repo =
      command == RepositoryCommand.init &&
          metadataType == FileSystemEntityType.notFound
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
            email == null ||
            message == null ||
            !RepositoryService.validCommit(name, email, message)) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        final parent = repo.isBranchUnborn ? null : repo.headCommit;
        try {
          final previousTree = parent?.tree;
          try {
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
            }
          } finally {
            previousTree?.free();
          }
          final signature = Signature.create(
            name: name.trim(),
            email: email.trim(),
          );
          try {
            final treeId = index.writeTree();
            try {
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
              }
            } finally {
              treeId.free();
            }
          } finally {
            signature.free();
          }
        } finally {
          parent?.free();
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
        // Read both sides independently. The wrapper's status map collapses
        // renamed paths and can omit the new worktree path.
        final staged = _changedPaths(cached);
        final unstaged = _changedPaths(working);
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

List<String> _changedPaths(Diff diff) {
  final paths = <String>{};
  for (final delta in diff.deltas) {
    if (delta.status == GitDelta.unmodified ||
        delta.status == GitDelta.ignored) {
      continue;
    }
    if (delta.status == GitDelta.deleted || delta.status == GitDelta.renamed) {
      paths.add(delta.oldFile.path);
    }
    if (delta.status != GitDelta.deleted) paths.add(delta.newFile.path);
  }
  return paths.toList()..sort();
}
