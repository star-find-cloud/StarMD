import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';

/// Run in a Flutter engine with initialized bindings. A supplied, empty
/// [fixtureDirectory] keeps the resulting repositories for external inspection.
Future<String> runNativeGitProbe({
  Directory? fixtureDirectory,
  String Function(String base, String ours, String theirs)? resolveText,
}) async {
  await PlatformSpecific.initialize();
  final dir =
      fixtureDirectory ?? await Directory.systemTemp.createTemp('starmd_git_');
  if (await dir.list().isEmpty == false) {
    throw ArgumentError('Git fixture directory must be empty.');
  }
  try {
    final path = dir.absolute.path;
    return await Isolate.run(() => _exercise(path, resolveText));
  } finally {
    if (fixtureDirectory == null) await dir.delete(recursive: true);
  }
}

void _require(bool ok, String step) {
  if (!ok) throw StateError('Git probe failed: $step');
}

String _exercise(
  String path,
  String Function(String base, String ours, String theirs)? resolveText,
) {
  final originPath = '$path/origin';
  final repo = Repository.init(path: originPath, initialHead: 'main');
  final file = File('$originPath/notes.md');
  final index = repo.index;
  final author = Signature.create(
    name: 'Probe',
    email: 'probe@example.invalid',
  );
  final commits = <Commit>[];
  void stage() {
    index.add('notes.md');
    index.write();
  }

  Commit commitIndex(String message, List<Commit> parents) {
    final treeId = index.writeTree();
    try {
      final tree = Tree.lookup(repo: repo, oid: treeId);
      try {
        final id = Commit.create(
          repo: repo,
          updateRef: 'HEAD',
          author: author,
          committer: author,
          message: message,
          tree: tree,
          parents: parents,
        );
        try {
          final commit = Commit.lookup(repo: repo, oid: id);
          commits.add(commit);
          return commit;
        } finally {
          id.free();
        }
      } finally {
        tree.free();
      }
    } finally {
      treeId.free();
    }
  }

  void checkout(String branch) {
    final ref = 'refs/heads/$branch';
    Checkout.reference(repo: repo, name: ref);
    repo.setHead(ref);
    index.read();
  }

  try {
    file.writeAsStringSync('base');
    stage();
    final base = commitIndex('base', []);
    Branch.create(repo: repo, name: 'topic', target: base).free();
    file.writeAsStringSync('ours');
    stage();
    file.writeAsStringSync('uncommitted');
    final status = repo.status['notes.md']!;
    _require(
      status.contains(GitStatus.indexModified) &&
          status.contains(GitStatus.wtModified),
      'staged and unstaged edits',
    );
    final ours = commitIndex('ours', [base]);
    _require(
      repo.status['notes.md']!.contains(GitStatus.wtModified),
      'commit only the index',
    );
    file.writeAsStringSync('ours');
    checkout('topic');
    file.writeAsStringSync('theirs');
    stage();
    final theirs = commitIndex('theirs', [base]);
    checkout('main');

    final head = AnnotatedCommit.lookup(repo: repo, oid: theirs.oid);
    try {
      Merge.commit(repo: repo, commit: head);
    } finally {
      head.free();
    }
    index.read();
    _require(
      repo.state == GitRepositoryState.merge && index.hasConflicts,
      'unmerged index',
    );
    _require(repo.mergeHeadOids.single == theirs.oid.sha, 'MERGE_HEAD');
    final conflict = index.conflict('notes.md');
    final versions = [conflict.ancestor!, conflict.our!, conflict.their!];
    final texts = <String>[];
    try {
      const expected = ['base', 'ours', 'theirs'];
      for (int i = 0; i < versions.length; i++) {
        final entry = versions[i];
        final id = entry.oid;
        final blob = Blob.lookup(repo: repo, oid: id);
        try {
          final text = utf8.decode(blob.contentBytes);
          _require(
            entry.path == 'notes.md' &&
                entry.stage == i + 1 &&
                entry.mode.value == 33188 &&
                text == expected[i],
            'stage ${i + 1} path, mode and blob',
          );
          texts.add(text);
        } finally {
          blob.free();
          id.free();
        }
      }
      final merged = Merge.fileFromIndex(
        repo: repo,
        ancestor: versions[0],
        ours: versions[1],
        theirs: versions[2],
      );
      _require(
        merged.contains('ours') && merged.contains('theirs'),
        'libgit2 merge-file',
      );
    } finally {
      for (final entry in versions) {
        entry.free();
      }
    }

    final result = resolveText?.call(texts[0], texts[1], texts[2]) ?? 'both';
    file.writeAsStringSync(result);
    stage();
    index.read();
    _require(!index.hasConflicts, 'stage resolution');
    final merge = commitIndex('merge', [ours, theirs]);
    final parents = merge.parents;
    try {
      _require(
        parents.length == 2 &&
            parents[0].sha == ours.oid.sha &&
            parents[1].sha == theirs.oid.sha,
        'merge parents',
      );
    } finally {
      for (final parent in parents) {
        parent.free();
      }
    }
    repo.stateCleanup();
    _require(
      repo.state == GitRepositoryState.none && repo.status.isEmpty,
      'clean origin',
    );
    final clone = Repository.clone(url: originPath, localPath: '$path/clone');
    try {
      final ref = clone.head;
      try {
        _require(
          ref.target.sha == merge.oid.sha &&
              clone.status.isEmpty &&
              File('$path/clone/notes.md').readAsStringSync() == result,
          'clone',
        );
      } finally {
        ref.free();
      }
    } finally {
      clone.free();
    }
    return 'libgit2 ${Libgit2.version} merge ${merge.oid.sha}';
  } finally {
    for (final commit in commits.reversed) {
      commit.free();
    }
    author.free();
    index.free();
    repo.free();
    Libgit2.shutdown();
  }
}
