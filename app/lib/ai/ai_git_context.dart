import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';

import '../core/errors/app_error.dart';
import '../files/document_store.dart';

/// Read-only projection for explicitly authorized complete files. Never export
/// other paths, branch names, commit messages, remotes or Git credentials.
Future<Map<String, Object>> readAiGitContext(
  DocumentStore store,
  List<String> paths,
) => store.queue.run(() async {
  if (paths.isEmpty) throw const AppError(AppErrorCode.invalidInput);
  await store.resolveDirectory('');
  for (final path in paths) {
    await store.resolve(path);
  }
  await PlatformSpecific.initialize();
  final root = store.root.path;
  try {
    return await _background(root, List.of(paths));
  } on AppError {
    rethrow;
  } catch (_) {
    throw const AppError(AppErrorCode.gitFailed);
  }
});

Future<Map<String, Object>> _background(
  String root,
  List<String> paths,
) => Isolate.run(() {
  if (FileSystemEntity.typeSync('$root/.git', followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  final repository = Repository.open(root);
  try {
    final index = repository.index;
    final head = repository.isBranchUnborn ? null : repository.headCommit;
    final tree = head?.tree;
    try {
      final staged = Diff.treeToIndex(
        repo: repository,
        tree: tree,
        index: index,
      );
      final working = Diff.indexToWorkdir(
        repo: repository,
        index: index,
        flags: {
          GitDiff.includeUntracked,
          GitDiff.showUntrackedContent,
          GitDiff.recurseUntrackedDirs,
        },
      );
      try {
        Map<String, Object> project(Diff diff) {
          final changed = <String>{};
          final text = StringBuffer();
          for (var i = 0; i < diff.length; i++) {
            final delta = diff.deltas[i];
            // A rename with an unapproved source/target must not leak either.
            if (!paths.contains(delta.oldFile.path) ||
                !paths.contains(delta.newFile.path)) {
              continue;
            }
            final patch = Patch.fromDiff(diff: diff, index: i);
            try {
              text.write(patch.text);
              changed.add(delta.newFile.path);
            } finally {
              patch.free();
            }
          }
          return {'paths': changed.toList()..sort(), 'diff': text.toString()};
        }

        return {'index': project(staged), 'worktree': project(working)};
      } finally {
        staged.free();
        working.free();
      }
    } finally {
      index.free();
      tree?.free();
      head?.free();
    }
  } finally {
    repository.free();
  }
});
