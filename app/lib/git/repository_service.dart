import 'dart:io';
import 'dart:convert';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' show LibGit2Error;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'branch_stash.dart';
import 'remote_access.dart';
export 'branch_stash.dart' show BranchStashRecovery;

part 'repository_branches.dart';

enum RepositoryCommand { init, status, stage, unstage, commit }

abstract interface class RepositoryHead {
  String get branch;
  String? get headOid;
}

class RepositorySnapshot implements RepositoryHead {
  const RepositorySnapshot(
    this.branch,
    this.staged,
    this.unstaged,
    this.stagedDiff,
    this.worktreeDiff,
    this.history, {
    this.headOid,
    this.pathDiff,
    this.stagedIdentity,
  });
  @override
  final String branch;
  final List<String> staged;
  final List<String> unstaged;
  final String stagedDiff;
  final String worktreeDiff;
  final List<String> history;
  @override
  final String? headOid;
  final String? pathDiff;
  final String? stagedIdentity;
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
    String? originUrl,
    RepositorySnapshot? reviewed,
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
      return await _background(
        root,
        command,
        path,
        name,
        email,
        message,
        reviewed,
        originUrl,
      );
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
  RepositorySnapshot? reviewed,
  String? originUrl,
) => Isolate.run(
  () =>
      _execute(root, command, path, name, email, message, reviewed, originUrl),
);

RepositorySnapshot _execute(
  String root,
  RepositoryCommand command,
  String? path,
  String? name,
  String? email,
  String? message,
  RepositorySnapshot? reviewed,
  String? originUrl,
) {
  final metadataType = FileSystemEntity.typeSync(
    '$root/.git',
    followLinks: false,
  );
  if (metadataType == FileSystemEntityType.link) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  final init = command == RepositoryCommand.init;
  final origin = init && originUrl != null && originUrl.trim().isNotEmpty
      ? RemoteAddress.parse(originUrl).url
      : null;
  final create = init && metadataType == FileSystemEntityType.notFound;
  if (origin != null && !create) {
    throw const AppError(AppErrorCode.repositoryBusy);
  }
  final Repository repo;
  if (create) {
    repo = Repository.init(
      path: root,
      initialHead: 'main',
      originUrl: origin,
      flags: const {GitRepositoryInit.noReinit},
    );
  } else {
    try {
      repo = Repository.open(root);
    } on LibGit2Error {
      throw const AppError(AppErrorCode.gitRepositoryUnavailable);
    }
  }
  try {
    if (repo.isBare || !p.equals(repo.workdir, root)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (origin != null) {
      final config = repo.config;
      try {
        config['branch.main.remote'] = 'origin';
        config['branch.main.merge'] = 'refs/heads/main';
      } finally {
        config.free();
      }
    }
    final index = repo.index;
    try {
      if (command != RepositoryCommand.status &&
          File('${repo.path}/starmd-pull.json').existsSync()) {
        throw const AppError(AppErrorCode.pullRecoveryRequired);
      }
      if (command != RepositoryCommand.status &&
          (repo.state != GitRepositoryState.none || index.hasConflicts)) {
        throw const AppError(AppErrorCode.repositoryBusy);
      }
      if (reviewed != null) {
        _checkReviewed(repo, index, command, reviewed);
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
      final working = _workingDiff(repo, index);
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
            _branch(repo, ref),
            List.unmodifiable(staged),
            List.unmodifiable(unstaged),
            cached.patch,
            working.patch,
            List.unmodifiable(history),
            headOid: head?.oid.sha,
            stagedIdentity: _stagedIdentity(cached),
            pathDiff: command == RepositoryCommand.status && path != null
                ? _pathDiff(working, path)
                : null,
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

String _pathDiff(Diff diff, String path) {
  final patches = StringBuffer();
  final deltas = diff.deltas;
  for (var i = 0; i < deltas.length; i++) {
    if (deltas[i].oldFile.path != path || deltas[i].newFile.path != path) {
      continue;
    }
    final patch = Patch.fromDiff(diff: diff, index: i);
    try {
      patches.write(patch.text);
    } finally {
      patch.free();
    }
  }
  return patches.toString();
}

// A patch can omit binary contents. Use staged Git object IDs and modes too.
String _stagedIdentity(Diff diff) =>
    jsonEncode([for (final delta in diff.deltas) _stagedEntry(delta.newFile)]);

List<Object> _stagedEntry(DiffFile file) {
  final oid = file.oid;
  try {
    return [file.path, file.mode.value, oid.sha];
  } finally {
    oid.free();
  }
}

String _branch(Repository repo, Reference? ref) =>
    ref?.shorthand ??
    File('${repo.path}/HEAD')
        .readAsStringSync()
        .trim()
        .replaceFirst('ref: refs/heads/', '');

Diff _workingDiff(Repository repo, Index index) => Diff.indexToWorkdir(
  repo: repo,
  index: index,
  flags: {
    GitDiff.includeUntracked,
    GitDiff.showUntrackedContent,
    GitDiff.recurseUntrackedDirs,
  },
);

void _checkReviewed(
  Repository repo,
  Index index,
  RepositoryCommand command,
  RepositorySnapshot reviewed,
) {
  final head = repo.isBranchUnborn ? null : repo.headCommit;
  final ref = head == null ? null : repo.head;
  final tree = head?.tree;
  try {
    if (_branch(repo, ref) != reviewed.branch ||
        head?.oid.sha != reviewed.headOid) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final cached = Diff.treeToIndex(repo: repo, tree: tree, index: index);
    try {
      if (cached.patch != reviewed.stagedDiff ||
          _stagedIdentity(cached) != reviewed.stagedIdentity) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    } finally {
      cached.free();
    }
    if (command == RepositoryCommand.stage) {
      final working = _workingDiff(repo, index);
      try {
        if (working.patch != reviewed.worktreeDiff) {
          throw const AppError(AppErrorCode.aiContextChanged);
        }
      } finally {
        working.free();
      }
    }
  } finally {
    tree?.free();
    ref?.free();
    head?.free();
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
