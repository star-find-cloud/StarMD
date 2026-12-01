import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import '../git/repository_service.dart';
import 'merge_session.dart';

part 'merge_drafts.dart';

class MergeStage {
  const MergeStage(this.path, this.oid, this.mode, this.stage, this.text);
  final String path, oid;
  final int mode, stage;
  final String? text; // null means unsupported encoding, NOT an absent stage.
  List<Object?> toJson() => [path, oid, mode, stage, text];
  factory MergeStage.fromJson(List<dynamic> v) => MergeStage(
    v[0] as String,
    v[1] as String,
    v[2] as int,
    v[3] as int,
    v[4] as String?,
  );
}

class MergeFileSnapshot {
  MergeFileSnapshot(
    this.root,
    this.branch,
    this.head,
    this.theirs,
    this.path,
    List<MergeStage?> stages,
    this.disk,
    this.supported,
  ) : stages = List.unmodifiable(stages);
  final String root, branch, head, theirs, path;
  final List<MergeStage?> stages;

  /// Exact current worktree bytes as base64; null means the path is absent.
  final String? disk;
  final bool supported;
  String get fingerprint => jsonEncode([
    root,
    branch,
    head,
    theirs,
    path,
    for (final s in stages) s == null ? null : [s.path, s.oid, s.mode, s.stage],
  ]);
  Map<String, Object?> toJson() => {
    'root': root,
    'branch': branch,
    'head': head,
    'theirs': theirs,
    'path': path,
    'stages': [for (final s in stages) s?.toJson()],
    'disk': disk,
    'supported': supported,
  };
  factory MergeFileSnapshot.fromJson(Map<String, dynamic> v) =>
      MergeFileSnapshot(
        v['root'] as String,
        v['branch'] as String,
        v['head'] as String,
        v['theirs'] as String,
        v['path'] as String,
        (v['stages'] as List)
            .map((s) => s == null ? null : MergeStage.fromJson(s as List))
            .toList(),
        v['disk'] as String?,
        v['supported'] as bool,
      );
}

class MergeDocument {
  MergeDocument(
    this.snapshot,
    this.session, {
    this.prepared = false,
    this.applied = false,
  });
  final MergeFileSnapshot snapshot;
  final MergeSession session;
  bool prepared, applied;
  Map<String, Object?> toJson() => {
    'snapshot': snapshot.toJson(),
    'session': session.toJson(),
    'prepared': prepared,
    'applied': applied,
  };
  factory MergeDocument.fromJson(Map<String, dynamic> v) => MergeDocument(
    MergeFileSnapshot.fromJson(v['snapshot'] as Map<String, dynamic>),
    MergeSession.fromJson(v['session'] as Map<String, dynamic>),
    prepared: v['prepared'] as bool,
    applied: v['applied'] as bool,
  );
}

class MergePlan {
  const MergePlan(this.branch, this.head, this.theirs, this.target);
  final String branch, head, theirs, target;
  bool matches(MergePlan other) =>
      branch == other.branch &&
      head == other.head &&
      theirs == other.theirs &&
      target == other.target;
}

class MergeCommitPlan {
  const MergeCommitPlan(this.branch, this.head, this.theirs, this.tree);
  final String branch, head, theirs, tree;
  bool matches(MergeCommitPlan other) =>
      branch == other.branch &&
      head == other.head &&
      theirs == other.theirs &&
      tree == other.tree;
}

/// Native handles stay inside workers. This service and ordinary file/Git
/// commands share the worktree queue; recovery metadata lives outside it.
class MergeRepository {
  MergeRepository(this.store, this.drafts);
  final DocumentStore store;
  final MergeDraftStore drafts;
  Future<T> _run<T>(T Function(Repository) action) => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _mergeWorker(store.root.absolute.path, action);
  });
  Future<bool> inProgress() =>
      _run((repo) => repo.state == GitRepositoryState.merge);
  Future<MergePlan> plan() => _run(_plan);
  Future<void> start(MergePlan expected) => _run((repo) {
    if (!_plan(repo).matches(expected)) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    final oid = Oid.fromSHA(repo, expected.theirs);
    try {
      final annotated = AnnotatedCommit.lookup(repo: repo, oid: oid);
      try {
        Merge.commit(repo: repo, commit: annotated);
      } finally {
        annotated.free();
      }
    } finally {
      oid.free();
    }
    _parents(repo);
  });
  Future<List<MergeFileSnapshot>> files() => _run(_conflicts);

  Future<MergeDocument> open(MergeFileSnapshot snapshot) async {
    if (!snapshot.supported) {
      throw const AppError(AppErrorCode.mergeUnsupported);
    }
    final saved = await drafts.read(store.root.absolute.path, snapshot.path);
    if (saved != null) {
      if (saved.snapshot.fingerprint != snapshot.fingerprint ||
          jsonEncode(saved.snapshot.stages.map((s) => s?.toJson()).toList()) !=
              jsonEncode(snapshot.stages.map((s) => s?.toJson()).toList()) ||
          (snapshot.disk != saved.snapshot.disk &&
              !(saved.prepared &&
                  snapshot.disk == _resultBytes(saved.session.finish())))) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      // Sources and all restored history must still represent these Index blobs.
      _validateSession(saved);
      return saved;
    }
    final doc = MergeDocument(
      snapshot,
      MergeSession.fromTexts(
        base: snapshot.stages[0]?.text,
        ours: snapshot.stages[1]?.text,
        theirs: snapshot.stages[2]?.text,
      ),
    );
    await drafts.put(doc);
    return doc;
  }

  Future<void> backup(MergeDocument doc) async {
    if (doc.prepared || doc.applied) {
      return; // Result is frozen after apply begins.
    }
    await drafts.put(doc);
  }

  /// Caller has reviewed Result. A failed Index update retains the prepared
  /// record; retry permits exactly the original bytes or the intended Result.
  Future<void> apply(MergeDocument doc) => store.queue.run(() async {
    _validateSession(doc);
    if (!p.equals(doc.snapshot.root, store.root.absolute.path)) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    final result = doc.session.finish();
    final intended = _resultBytes(result);
    final file = await store.resolve(doc.snapshot.path, markdownOnly: false);
    await PlatformSpecific.initialize();
    final already = await _checkBackground(
      store.root.absolute.path,
      doc.snapshot,
      intended,
      doc.prepared,
    );
    final disk = await file.exists()
        ? base64Encode(await file.readAsBytes())
        : null;
    if (disk != doc.snapshot.disk && !(doc.prepared && disk == intended)) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    if (already) {
      if (disk != intended) throw const AppError(AppErrorCode.mergeStale);
      doc.applied = true;
      await drafts.put(doc);
      return;
    }
    doc.prepared = true;
    await drafts.put(doc); // Must exist durably before any worktree mutation.
    await _checkBackground(
      store.root.absolute.path,
      doc.snapshot,
      intended,
      false,
    );
    if (disk != intended) {
      Directory? temp;
      try {
        if (result == null) {
          if (await file.exists()) await file.delete();
        } else {
          temp = await file.parent.createTemp('.starmd-merge-');
          final output = File(p.join(temp.path, 'result'));
          await output.writeAsBytes(utf8.encode(result), flush: true);
          // Recheck after preparing temporary bytes, immediately before replace.
          final current = await file.exists()
              ? base64Encode(await file.readAsBytes())
              : null;
          if (current != disk) throw const AppError(AppErrorCode.mergeStale);
          await store.replace(output, file);
        }
      } on FileSystemException {
        throw const AppError(AppErrorCode.storageFailed);
      } finally {
        if (temp != null) {
          final output = File(p.join(temp.path, 'result'));
          if (await output.exists()) await output.delete();
          await temp.delete();
        }
      }
    }
    try {
      await _stageBackground(store.root.absolute.path, doc.snapshot, result);
    } on AppError catch (e) {
      if (e.code == AppErrorCode.mergeStale) rethrow;
      throw const AppError(AppErrorCode.mergeIndexUpdateFailed);
    }
    doc.applied = true;
    await drafts.put(doc);
  });

  Future<MergeCommitPlan> commitPlan() => _run(_commitPlan);
  Future<void> recoverCleanup() async {
    await _run((repo) {
      final state = _parents(repo);
      if (!_committedMerge(repo, state.theirs)) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      final index = repo.index;
      final head = repo.headCommit;
      try {
        if (index.hasConflicts) throw const AppError(AppErrorCode.mergeStale);
        final tree = index.writeTree(), headTree = head.tree;
        try {
          final oid = headTree.oid;
          try {
            if (tree.sha != oid.sha) {
              throw const AppError(AppErrorCode.mergeStale);
            }
          } finally {
            oid.free();
          }
        } finally {
          tree.free();
          headTree.free();
        }
        repo.stateCleanup();
      } finally {
        index.free();
        head.free();
      }
    });
    await drafts.clear(store.root.absolute.path);
  }

  Future<String> commit(
    MergeCommitPlan expected,
    String name,
    String email,
    String message,
  ) async {
    if (!RepositoryService.validCommit(name, email, message)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final id = await store.queue.run(
      () => _commitBackground(
        store.root.absolute.path,
        expected,
        name,
        email,
        message,
      ),
    );
    await drafts.clear(store.root.absolute.path);
    return id;
  }
}

String? _resultBytes(String? text) =>
    text == null ? null : base64Encode(utf8.encode(text));
void _validateSession(MergeDocument doc) {
  final stages = doc.snapshot.stages;
  if (!doc.snapshot.supported || stages.length != 3) {
    throw const AppError(AppErrorCode.mergeUnsupported);
  }
  // Validate serialized blocks/history against trusted original snapshots. Undo
  // and redo are checked without mutating the user's in-memory session.
  final copy = MergeSession.fromJson(doc.session.toJson());
  void check() {
    for (var side = 0; side < 3; side++) {
      final texts = copy.blocks.map((b) => [b.base, b.ours, b.theirs][side]);
      final text = texts.every((t) => t == null) ? null : texts.nonNulls.join();
      if (text != stages[side]?.text) {
        throw const AppError(AppErrorCode.mergeDraftIncompatible);
      }
    }
  }

  check();
  while (copy.canUndo) {
    copy.undo();
    check();
  }
  while (copy.canRedo) {
    copy.redo();
    check();
  }
}

Future<T> _mergeWorker<T>(String root, T Function(Repository) action) =>
    Isolate.run(() {
      if (FileSystemEntity.typeSync('$root/.git', followLinks: false) ==
          FileSystemEntityType.link) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      Repository? repo;
      try {
        repo = Repository.open(root);
        return action(repo);
      } on AppError {
        rethrow;
      } catch (_) {
        throw const AppError(AppErrorCode.gitFailed);
      } finally {
        repo?.free();
      }
    });

MergePlan _plan(Repository repo) {
  if (repo.state != GitRepositoryState.none ||
      repo.isHeadDetached ||
      repo.isBranchUnborn ||
      File('${repo.path}starmd-pull.json').existsSync()) {
    throw const AppError(AppErrorCode.repositoryBusy);
  }
  if (repo.status.isNotEmpty) {
    throw const AppError(AppErrorCode.worktreeNotClean);
  }
  final head = repo.head;
  try {
    final branch = Branch.lookup(repo: repo, name: head.shorthand);
    try {
      late Reference upstream;
      try {
        upstream = branch.upstream;
      } catch (_) {
        throw const AppError(AppErrorCode.missingUpstream);
      }
      try {
        final ours = head.target, theirs = upstream.target;
        try {
          final counts = repo.aheadBehind(local: ours, upstream: theirs);
          if (counts[0] == 0 || counts[1] == 0) {
            throw const AppError(AppErrorCode.mergeUnsupported);
          }
          return MergePlan(head.name, ours.sha, theirs.sha, upstream.name);
        } finally {
          ours.free();
          theirs.free();
        }
      } finally {
        upstream.free();
      }
    } finally {
      branch.free();
    }
  } finally {
    head.free();
  }
}

({String branch, String head, String theirs}) _parents(Repository repo) {
  if (repo.state != GitRepositoryState.merge ||
      repo.isHeadDetached ||
      repo.isBranchUnborn ||
      repo.mergeHeadOids.length != 1) {
    throw const AppError(AppErrorCode.mergeUnsupported);
  }
  final head = repo.head;
  final oid = head.target;
  try {
    return (
      branch: head.name,
      head: oid.sha,
      theirs: repo.mergeHeadOids.single,
    );
  } finally {
    oid.free();
    head.free();
  }
}

void _resolvePath(String root, String relative) {
  final parts = relative.split('/');
  if (p.isAbsolute(relative) ||
      relative.contains('\\') ||
      parts.any(
        (s) =>
            s.isEmpty ||
            s == '.' ||
            s == '..' ||
            s.toLowerCase() == '.git' ||
            s.startsWith('.starmd-') ||
            s.endsWith('.') ||
            s.endsWith(' ') ||
            RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(s),
      )) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  var path = root;
  if (!p.equals(
    Directory(root).resolveSymbolicLinksSync(),
    p.normalize(root),
  )) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  for (var i = 0; i < parts.length; i++) {
    path = p.join(path, parts[i]);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.link ||
        (i < parts.length - 1 && type != FileSystemEntityType.directory) ||
        (i == parts.length - 1 &&
            type != FileSystemEntityType.file &&
            type != FileSystemEntityType.notFound)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
  }
}

List<MergeFileSnapshot> _conflicts(Repository repo) {
  final parent = _parents(repo);
  final index = repo.index;
  try {
    final result = <MergeFileSnapshot>[];
    final rename = index.nameEntries.isNotEmpty;
    for (final entry in index.conflicts.entries) {
      final path = entry.key;
      final conflict = entry.value;
      final native = [conflict.ancestor, conflict.our, conflict.their];
      final stages = <MergeStage?>[];
      var supported = !rename;
      try {
        for (final e in native) {
          if (e == null) {
            stages.add(null);
            continue;
          }
          final id = e.oid;
          String? text;
          try {
            if (![33188, 33261].contains(e.mode.value) || e.path != path) {
              supported = false;
            } else {
              final blob = Blob.lookup(repo: repo, oid: id);
              try {
                if (!blob.isBinary) {
                  try {
                    final bytes = blob.contentBytes;
                    text = utf8.decode(bytes);
                    // UTF-8 decoding consumes BOM; merge strings retain it.
                    if (bytes.length >= 3 &&
                        bytes[0] == 239 &&
                        bytes[1] == 187 &&
                        bytes[2] == 191) {
                      text = '\ufeff$text';
                    }
                  } on FormatException {
                    supported = false;
                  }
                } else {
                  supported = false;
                }
              } finally {
                blob.free();
              }
            }
            stages.add(MergeStage(e.path, id.sha, e.mode.value, e.stage, text));
          } finally {
            id.free();
          }
        }
        if (stages.nonNulls.map((e) => e.mode).toSet().length > 1) {
          supported = false;
        }
        String? disk;
        try {
          _resolvePath(repo.workdir, path);
          final file = File(p.join(repo.workdir, path));
          disk = file.existsSync()
              ? base64Encode(file.readAsBytesSync())
              : null;
        } on AppError {
          supported = false;
        }
        result.add(
          MergeFileSnapshot(
            p.normalize(repo.workdir),
            parent.branch,
            parent.head,
            parent.theirs,
            path,
            stages,
            disk,
            supported,
          ),
        );
      } finally {
        for (final e in native) {
          e?.free();
        }
      }
    }
    return result;
  } finally {
    index.free();
  }
}

bool _checkFile(
  Repository repo,
  MergeFileSnapshot snapshot,
  String? intended, {
  bool allowResolved = false,
}) {
  final parents = _parents(repo);
  if (parents.branch != snapshot.branch ||
      parents.head != snapshot.head ||
      parents.theirs != snapshot.theirs) {
    throw const AppError(AppErrorCode.mergeStale);
  }
  final current = _conflicts(repo)
      .where((f) => f.path == snapshot.path)
      .firstOrNull;
  if (current != null) {
    if (current.fingerprint != snapshot.fingerprint ||
        !current.supported ||
        jsonEncode(current.stages.map((s) => s?.toJson()).toList()) !=
            jsonEncode(snapshot.stages.map((s) => s?.toJson()).toList())) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    return false;
  }
  if (!allowResolved) throw const AppError(AppErrorCode.mergeStale);
  final index = repo.index;
  try {
    if (!index.find(snapshot.path)) {
      if (intended == null) return true;
      throw const AppError(AppErrorCode.mergeStale);
    }
    final entry = index[snapshot.path];
    final oid = entry.oid;
    try {
      final blob = Blob.lookup(repo: repo, oid: oid);
      try {
        if (entry.stage != 0 ||
            ![33188, 33261].contains(entry.mode.value) ||
            base64Encode(blob.contentBytes) != intended) {
          throw const AppError(AppErrorCode.mergeStale);
        }
        return true;
      } finally {
        blob.free();
      }
    } finally {
      oid.free();
      entry.free();
    }
  } finally {
    index.free();
  }
}

MergeCommitPlan _commitPlan(Repository repo) {
  final parents = _parents(repo);
  if (_committedMerge(repo, parents.theirs)) {
    throw const AppError(AppErrorCode.mergeCleanupRequired);
  }
  final index = repo.index;
  try {
    if (index.hasConflicts) throw const AppError(AppErrorCode.mergeUnresolved);
    final diff = Diff.indexToWorkdir(
      repo: repo,
      index: index,
      flags: {GitDiff.includeUntracked, GitDiff.recurseUntrackedDirs},
    );
    try {
      if (diff.length != 0) throw const AppError(AppErrorCode.worktreeNotClean);
    } finally {
      diff.free();
    }
    final tree = index.writeTree();
    try {
      return MergeCommitPlan(
        parents.branch,
        parents.head,
        parents.theirs,
        tree.sha,
      );
    } finally {
      tree.free();
    }
  } finally {
    index.free();
  }
}

bool _committedMerge(Repository repo, String theirs) {
  final head = repo.headCommit;
  try {
    final parents = head.parents;
    try {
      return parents.length == 2 && parents[1].sha == theirs;
    } finally {
      for (final oid in parents) {
        oid.free();
      }
    }
  } finally {
    head.free();
  }
}

Future<bool> _checkBackground(
  String root,
  MergeFileSnapshot snapshot,
  String? intended,
  bool allowResolved,
) => _mergeWorker(
  root,
  (repo) => _checkFile(repo, snapshot, intended, allowResolved: allowResolved),
);
Future<void> _stageBackground(
  String root,
  MergeFileSnapshot snapshot,
  String? result,
) {
  final intended = _resultBytes(result);
  return _mergeWorker(root, (repo) {
    _checkFile(repo, snapshot, intended);
    _resolvePath(repo.workdir, snapshot.path);
    final disk = File(p.join(repo.workdir, snapshot.path));
    if ((disk.existsSync() ? base64Encode(disk.readAsBytesSync()) : null) !=
        intended) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    final index = repo.index;
    try {
      final conflict = index.conflict(snapshot.path);
      final entries = [conflict.ancestor, conflict.our, conflict.their];
      try {
        if (result == null) {
          conflict.remove();
        } else {
          final entry = (conflict.our ?? conflict.their ?? conflict.ancestor)!;
          entry.stage = 0;
          index.addFromBuffer(entry: entry, buffer: result);
        }
        index.write();
      } finally {
        for (final e in entries) {
          e?.free();
        }
      }
    } finally {
      index.free();
    }
    if (!_checkFile(repo, snapshot, intended, allowResolved: true)) {
      throw const AppError(AppErrorCode.mergeIndexUpdateFailed);
    }
  });
}

Future<String> _commitBackground(
  String root,
  MergeCommitPlan expected,
  String name,
  String email,
  String message,
) => _mergeWorker(root, (repo) {
  if (!_commitPlan(repo).matches(expected)) {
    throw const AppError(AppErrorCode.mergeStale);
  }
  final index = repo.index;
  final signature = Signature.create(name: name.trim(), email: email.trim());
  final parents = <Commit>[];
  try {
    for (final sha in [expected.head, expected.theirs]) {
      final id = Oid.fromSHA(repo, sha);
      try {
        parents.add(Commit.lookup(repo: repo, oid: id));
      } finally {
        id.free();
      }
    }
    final treeId = index.writeTree();
    try {
      final tree = Tree.lookup(repo: repo, oid: treeId);
      try {
        final id = Commit.create(
          repo: repo,
          updateRef: 'HEAD',
          author: signature,
          committer: signature,
          message: message,
          tree: tree,
          parents: parents,
        );
        try {
          final created = Commit.lookup(repo: repo, oid: id);
          try {
            final parents = created.parents;
            try {
              if (parents.length != 2 ||
                  parents[0].sha != expected.head ||
                  parents[1].sha != expected.theirs) {
                throw const AppError(AppErrorCode.mergeCleanupRequired);
              }
            } finally {
              for (final p in parents) {
                p.free();
              }
            }
          } finally {
            created.free();
          }
          try {
            repo.stateCleanup();
          } catch (_) {
            throw const AppError(AppErrorCode.mergeCleanupRequired);
          }
          return id.sha;
        } finally {
          id.free();
        }
      } finally {
        tree.free();
      }
    } finally {
      treeId.free();
    }
  } finally {
    for (final c in parents) {
      c.free();
    }
    signature.free();
    index.free();
  }
});
