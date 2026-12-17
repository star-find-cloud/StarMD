import 'dart:io';
import 'dart:convert';
import 'dart:isolate';

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;
import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' show LibGit2Error;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'branch_stash.dart';
import 'remote_access.dart';
export 'branch_stash.dart' show BranchStashRecovery;

part 'repository_branches.dart';
part 'git_change_lines.dart';

enum RepositoryCommand { init, status, stage, unstage, commit }

enum FileChangeKind {
  added,
  deleted,
  modified,
  renamed,
  conflicted,
  modeChanged,
}

/// Changes for one side of a repository snapshot, in patch order.
typedef RepositoryFileChange = ({
  FileChangeKind kind,
  bool binary,
  List<RepositoryChangeLine> lines,
  int additions,
  int deletions,
});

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
    required this.stagedChanges,
    required this.worktreeChanges,
    this.headOid,
    this.pathDiff,
    this.stagedIdentity,
    this.ignoreCase = false,
    this.unpushedCount = 0,
  });
  @override
  final String branch;
  final List<String> staged;
  final List<String> unstaged;
  final Map<String, RepositoryFileChange> stagedChanges;
  final Map<String, RepositoryFileChange> worktreeChanges;
  final String stagedDiff;
  final String worktreeDiff;
  final List<String> history;
  @override
  final String? headOid;
  final String? pathDiff;
  final String? stagedIdentity;
  final bool ignoreCase;

  /// Local commits ahead of the last known push target. Zero also hides the
  /// badge when no matching remote-tracking reference is available.
  final int unpushedCount;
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

  /// The trusted caller owns authorization of result paths. [diffPaths]
  /// restricts the text and detail maps, not the two status path lists or the
  /// Index identity used by [expectedIndex].
  Future<RepositorySnapshot> execute(
    RepositoryCommand command, {
    String? path,
    String? name,
    String? email,
    String? message,
    String? originUrl,
    RepositorySnapshot? reviewed,
    void Function()? beforeDispatch,
    bool agent = false,
    bool includeDiffs = true,
    Set<String>? diffPaths,
    RepositorySnapshot? expectedIndex,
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
    // Recheck any live permission after queueing and initialization. Do not
    // turn permission/cancellation into a generic native Git failure.
    beforeDispatch?.call();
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
        agent,
        includeDiffs,
        diffPaths,
        expectedIndex,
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
  bool agent,
  bool includeDiffs,
  Set<String>? diffPaths,
  RepositorySnapshot? expectedIndex,
) => Isolate.run(
  () => _execute(
    root,
    command,
    path,
    name,
    email,
    message,
    reviewed,
    originUrl,
    agent,
    includeDiffs,
    diffPaths,
    expectedIndex,
  ),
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
  bool agent,
  bool includeDiffs,
  Set<String>? diffPaths,
  RepositorySnapshot? expectedIndex,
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
  } else if (agent) {
    repo = _openAgentRepository(root);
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
        _unstageFile(repo, index, path!);
        index.read();
      }
      if (command == RepositoryCommand.commit) {
        final configuredIdentity = agent && name == null && email == null;
        if (message == null ||
            message.trim().isEmpty ||
            message.contains('\u0000') ||
            !configuredIdentity &&
                (name == null ||
                    email == null ||
                    !RepositoryService.validCommit(name, email, message))) {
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
              if (agent && expectedIndex != null) {
                _checkExpectedIndex(repo, parent, diff, expectedIndex);
              }
              if (diff.length == 0) {
                throw const AppError(AppErrorCode.nothingStaged);
              }
            } finally {
              diff.free();
            }
          } finally {
            previousTree?.free();
          }
          final signature = configuredIdentity
              ? _configuredSignature(repo, message)
              : Signature.create(name: name!.trim(), email: email!.trim());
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
      final working = _workingDiff(repo, index, includeContent: includeDiffs);
      try {
        // Read both sides independently. The wrapper's status map collapses
        // renamed paths and can omit the new worktree path.
        final staged = includeDiffs
            ? _fileChanges(cached, paths: diffPaths)
            : const <String, RepositoryFileChange>{};
        final unstaged = includeDiffs
            ? _fileChanges(working, paths: diffPaths)
            : const <String, RepositoryFileChange>{};
        final full = includeDiffs && diffPaths == null;
        final ref = repo.isBranchUnborn ? null : repo.head;
        final headId = head?.oid;
        try {
          return RepositorySnapshot(
            _branch(repo, ref),
            List.unmodifiable(
              (full ? staged.keys.toList() : _changePaths(cached))..sort(),
            ),
            List.unmodifiable(
              (full ? unstaged.keys.toList() : _changePaths(working))..sort(),
            ),
            !includeDiffs
                ? ''
                : full
                ? cached.patch
                : _selectedDiff(cached, diffPaths!),
            !includeDiffs
                ? ''
                : full
                ? working.patch
                : _selectedDiff(working, diffPaths!),
            full ? _history(repo, head) : const [],
            stagedChanges: staged,
            worktreeChanges: unstaged,
            headOid: headId?.sha,
            unpushedCount: agent ? 0 : _unpushedCount(repo, ref, headId),
            stagedIdentity: _stagedIdentity(cached),
            ignoreCase: index.capabilities.contains(
              GitIndexCapability.ignoreCase,
            ),
            pathDiff:
                full && command == RepositoryCommand.status && path != null
                ? _selectedDiff(working, {path})
                : null,
          );
        } finally {
          headId?.free();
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

/// An Agent's selected worktree is not a grant to a linked Git directory or
/// a linked common directory outside it. Inspect the pointer before libgit2
/// can follow it; the independent Git page keeps its existing open behavior.
Repository _openAgentRepository(String root) {
  final marker = p.join(root, '.git');
  final type = FileSystemEntity.typeSync(marker, followLinks: false);
  final String metadata;
  if (type == FileSystemEntityType.directory) {
    metadata = _agentMetadataDirectory(root, marker);
  } else if (type == FileSystemEntityType.file) {
    final contents = File(marker).readAsStringSync().trimRight();
    const prefix = 'gitdir:';
    if (!contents.startsWith(prefix)) {
      throw const AppError(AppErrorCode.gitRepositoryUnavailable);
    }
    metadata = _agentMetadataDirectory(
      root,
      p.join(root, contents.substring(prefix.length).trimLeft()),
    );
  } else {
    throw AppError(
      type == FileSystemEntityType.notFound
          ? AppErrorCode.gitRepositoryUnavailable
          : AppErrorCode.invalidPath,
    );
  }
  final commonMarker = p.join(metadata, 'commondir');
  final commonType = FileSystemEntity.typeSync(
    commonMarker,
    followLinks: false,
  );
  final String common;
  if (commonType == FileSystemEntityType.notFound) {
    common = metadata;
  } else if (commonType == FileSystemEntityType.file) {
    common = _agentMetadataDirectory(
      root,
      p.join(metadata, File(commonMarker).readAsStringSync().trimRight()),
    );
  } else {
    throw const AppError(AppErrorCode.invalidPath);
  }

  final Repository repo;
  try {
    repo = Repository.open(root);
  } on LibGit2Error {
    throw const AppError(AppErrorCode.gitRepositoryUnavailable);
  }
  if (repo.isBare ||
      !p.equals(repo.workdir, root) ||
      !p.equals(repo.path, metadata) ||
      !p.equals(repo.commonDir, common)) {
    repo.free();
    throw const AppError(AppErrorCode.invalidPath);
  }
  return repo;
}

String _agentMetadataDirectory(String root, String input) {
  final rootParts = p.split(p.normalize(root));
  final parts = p.split(input);
  if (parts.length <= rootParts.length) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  for (var i = 0; i < rootParts.length; i++) {
    if (!p.equals(rootParts[i], parts[i])) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }
  // Validate the original path in order: normalizing a/../b would hide
  // whether "a" is a link and let the native open interpret that differently.
  var current = root;
  for (final part in parts.skip(rootParts.length)) {
    if (part == '.') continue;
    if (part == '..') {
      if (p.equals(current, root)) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      current = p.dirname(current);
      continue;
    }
    current = p.join(current, part);
    if (FileSystemEntity.typeSync(current, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(current, Directory(current).resolveSymbolicLinksSync())) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }
  if (p.equals(current, root)) throw const AppError(AppErrorCode.invalidPath);
  return current;
}

Signature _configuredSignature(Repository repo, String message) {
  final Signature signature;
  try {
    signature = repo.defaultSignature;
  } on LibGit2Error {
    throw const AppError(AppErrorCode.invalidInput);
  }
  if (!RepositoryService.validCommit(
    signature.name,
    signature.email,
    message,
  )) {
    signature.free();
    throw const AppError(AppErrorCode.invalidInput);
  }
  return signature;
}

void _checkExpectedIndex(
  Repository repo,
  Commit? head,
  Diff staged,
  RepositorySnapshot expected,
) {
  final ref = head == null ? null : repo.head;
  final oid = head?.oid;
  try {
    if (_branch(repo, ref) != expected.branch ||
        oid?.sha != expected.headOid ||
        _stagedIdentity(staged) != expected.stagedIdentity) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
  } finally {
    oid?.free();
    ref?.free();
  }
}

List<String> _history(Repository repo, Commit? head) {
  final result = <String>[];
  var current = head;
  // Bounded first-parent history; no unbounded native traversal on mobile.
  for (var i = 0; current != null && i < 50; i++) {
    result.add('${current.oid.sha.substring(0, 8)} ${current.message.trim()}');
    final parents = current.parents;
    final Commit? next;
    try {
      next = parents.isEmpty
          ? null
          : Commit.lookup(repo: repo, oid: parents.first);
    } finally {
      for (final oid in parents) {
        oid.free();
      }
      if (current != head) current.free();
    }
    current = next;
  }
  if (current != null && current != head) current.free();
  return List.unmodifiable(result);
}

// A pathspec can also match descendants. Change one literal Index entry
// instead; refuse a file/directory swap that would displace other entries.
void _unstageFile(Repository repo, Index index, String path) {
  final head = repo.isBranchUnborn ? null : repo.headCommit;
  final tree = head?.tree;
  final original = Index.newInMemory();
  try {
    original.capabilities = index.capabilities;
    if (tree != null) original.readTree(tree);
    final ignoreCase = index.capabilities.contains(
      GitIndexCapability.ignoreCase,
    );
    String key(String value) => ignoreCase ? value.toLowerCase() : value;
    final target = key(path);
    if (original.find(path)) {
      if (index.any((entry) {
        try {
          final current = key(entry.path);
          return current.startsWith('$target/') ||
              target.startsWith('$current/');
        } finally {
          entry.free();
        }
      })) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final entry = original[path];
      try {
        index.add(entry);
      } finally {
        entry.free();
      }
    } else if (index.find(path)) {
      index.remove(path);
    } else {
      throw const AppError(AppErrorCode.invalidPath);
    }
    index.write();
  } finally {
    original.free();
    tree?.free();
    head?.free();
  }
}

bool _selectedDelta(DiffDelta delta, Set<String> paths) =>
    paths.contains(delta.oldFile.path) && paths.contains(delta.newFile.path);

String _selectedDiff(Diff diff, Set<String> paths) {
  final patches = StringBuffer();
  final deltas = diff.deltas;
  for (var i = 0; i < deltas.length; i++) {
    if (!_selectedDelta(deltas[i], paths)) continue;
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

int _unpushedCount(Repository repo, Reference? head, Oid? local) {
  if (head == null || !head.isBranch || local == null) return 0;
  Branch? branch;
  Reference? tracking;
  Remote? remote;
  Oid? upstream;
  try {
    branch = Branch.lookup(repo: repo, name: head.shorthand);
    tracking = branch.upstreamOrNull;
    if (tracking == null || !tracking.isRemote) return 0;
    remote = Remote.lookup(repo: repo, name: branch.upstreamRemote);
    // A fetch from a different endpoint tells us nothing about the push tip.
    if (remote.pushUrl.isNotEmpty && remote.pushUrl != remote.url) return 0;
    upstream = tracking.target;
    if (local == upstream) return 0;
    return repo.aheadBehind(local: local, upstream: upstream).first;
  } on LibGit2Error {
    // A stale or unreadable upstream must not turn a local commit into a
    // reported failure. The push page checks the actual destination.
    return 0;
  } finally {
    upstream?.free();
    remote?.free();
    tracking?.free();
    branch?.free();
  }
}

String _branch(Repository repo, Reference? ref) =>
    ref?.shorthand ??
    File('${repo.path}/HEAD')
        .readAsStringSync()
        .trim()
        .replaceFirst('ref: refs/heads/', '');

Diff _workingDiff(Repository repo, Index index, {bool includeContent = true}) =>
    Diff.indexToWorkdir(
      repo: repo,
      index: index,
      flags: {
        GitDiff.includeUntracked,
        if (includeContent) GitDiff.showUntrackedContent,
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

bool _changedDelta(DiffDelta delta) =>
    delta.status != GitDelta.unmodified && delta.status != GitDelta.ignored;

Iterable<String> _deltaPaths(DiffDelta delta) sync* {
  if (delta.status == GitDelta.deleted || delta.status == GitDelta.renamed) {
    yield delta.oldFile.path;
  }
  if (delta.status != GitDelta.deleted) yield delta.newFile.path;
}

List<String> _changePaths(Diff diff) => {
  for (final delta in diff.deltas)
    if (_changedDelta(delta)) ..._deltaPaths(delta),
}.toList();

/// Copies committed changes into plain values inside the Git worker.
/// The caller retains [repo] and [commit]. A merge is compared with its first
/// parent, and a root commit with the empty tree.
Map<String, RepositoryFileChange> commitFileChanges(
  Repository repo,
  Commit commit,
) {
  final parents = commit.parents;
  Commit? parent;
  Tree? before;
  Tree? after;
  Diff? diff;
  try {
    if (parents.isNotEmpty) {
      parent = Commit.lookup(repo: repo, oid: parents.first);
      before = parent.tree;
    }
    after = commit.tree;
    diff = Diff.treeToTree(repo: repo, oldTree: before, newTree: after);
    return _fileChanges(diff);
  } finally {
    diff?.free();
    after?.free();
    before?.free();
    parent?.free();
    for (final oid in parents) {
      oid.free();
    }
  }
}

Map<String, RepositoryFileChange> _fileChanges(
  Diff diff, {
  Set<String>? paths,
}) {
  final changes = <String, RepositoryFileChange>{};
  final deltas = diff.deltas;
  for (var i = 0; i < deltas.length; i++) {
    final delta = deltas[i];
    if (!_changedDelta(delta) ||
        paths != null && !_selectedDelta(delta, paths)) {
      continue;
    }
    final kind = switch (delta.status) {
      GitDelta.added ||
      GitDelta.untracked ||
      GitDelta.copied => FileChangeKind.added,
      GitDelta.deleted => FileChangeKind.deleted,
      GitDelta.renamed => FileChangeKind.renamed,
      GitDelta.conflicted => FileChangeKind.conflicted,
      _ =>
        delta.oldFile.mode != delta.newFile.mode
            ? FileChangeKind.modeChanged
            : FileChangeKind.modified,
    };
    final change = _fileChange(diff, i, kind);
    for (final path in _deltaPaths(delta)) {
      changes[path] = change;
    }
  }
  return Map.unmodifiable(changes);
}

RepositoryFileChange _fileChange(Diff diff, int index, FileChangeKind kind) {
  if (kind == FileChangeKind.conflicted) {
    return (
      kind: kind,
      binary: false,
      lines: const [],
      additions: 0,
      deletions: 0,
    );
  }
  final patch = Patch.fromDiff(diff: diff, index: index);
  try {
    final lines = <RepositoryChangeLine>[];
    var additions = 0;
    var deletions = 0;
    for (final hunk in patch.hunks) {
      final counts = _appendHunkLines(hunk, lines);
      additions += counts.additions;
      deletions += counts.deletions;
    }
    return (
      kind: kind,
      binary: patch.delta.flags.contains(GitDiffFlag.binary),
      lines: List.unmodifiable(lines),
      additions: additions,
      deletions: deletions,
    );
  } finally {
    patch.free();
  }
}
