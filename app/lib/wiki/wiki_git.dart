import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:git2dart/git2dart.dart';

import '../core/errors/app_error.dart';
import 'wiki_store.dart';

class WikiGitState {
  WikiGitState(this.branch, this.head, this.mergeHead, this.entries);
  final String branch, head;
  final String? mergeHead;

  /// stage number -> blob id for the single allowed snapshot path
  final Map<int, String> entries;
  String get refs => jsonEncode([branch, head, mergeHead]);
  String get fingerprint => jsonEncode([
    refs,
    for (final e in entries.entries) [e.key, e.value],
  ]);
  bool get conflicted => entries.containsKey(2) || entries.containsKey(3);
}

WikiGitState _inspect(Repository repo) {
  if (repo.isHeadDetached ||
      !(repo.state == GitRepositoryState.none ||
          repo.state == GitRepositoryState.merge)) {
    throw const AppError(AppErrorCode.mergeUnsupported);
  }
  final branch = repo.isBranchUnborn ? null : repo.head;
  final oid = branch?.target;
  final branchName =
      branch?.name ??
      File('${repo.path}HEAD')
          .readAsStringSync()
          .trim()
          .replaceFirst('ref: ', '');
  final index = repo.index;
  try {
    final heads = repo.state == GitRepositoryState.merge
        ? repo.mergeHeadOids
        : <String>[];
    if (heads.length > 1) throw const AppError(AppErrorCode.mergeUnsupported);
    final stages = <int, String>{};
    if (index.find(wikiSnapshotPath)) {
      // Read actual entries (including high stages); stage zero lookup alone
      // cannot distinguish add/add from modify/delete.
      for (final entry in index) {
        try {
          if (entry.path != wikiSnapshotPath) continue;
          if (entry.mode.value != 33188) {
            throw const AppError(AppErrorCode.mergeUnsupported);
          }
          final id = entry.oid;
          try {
            stages[entry.stage] = id.sha;
          } finally {
            id.free();
          }
        } finally {
          entry.free();
        }
      }
    }
    return WikiGitState(branchName, oid?.sha ?? '', heads.firstOrNull, stages);
  } finally {
    index.free();
    oid?.free();
    branch?.free();
  }
}

Future<T> _git<T>(String root, T Function(Repository) action) async {
  await PlatformSpecific.initialize();
  return Isolate.run(() {
    if (FileSystemEntity.typeSync('$root/.git', followLinks: false) ==
        FileSystemEntityType.link) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final repo = Repository.open(root);
    try {
      return action(repo);
    } finally {
      repo.free();
    }
  });
}

Future<WikiGitState> inspectWikiGit(String root) => _git(root, _inspect);

Future<void> copyWikiStage(
  String root,
  WikiGitState state,
  int stage,
  File target,
) => _git(root, (repo) {
  if (_inspect(repo).fingerprint != state.fingerprint) {
    throw const AppError(AppErrorCode.mergeStale);
  }
  if (stage == 1) {
    final parents = [
      Oid.fromSHA(repo, state.head),
      Oid.fromSHA(repo, state.mergeHead!),
    ];
    try {
      final bases = Merge.baseMany(repo, parents);
      try {
        if (bases.length != 1) {
          throw const AppError(AppErrorCode.wikiBaseUnavailable);
        }
      } finally {
        for (final id in bases) {
          id.free();
        }
      }
    } finally {
      for (final id in parents) {
        id.free();
      }
    }
  }
  final id = Oid.fromSHA(repo, state.entries[stage]!);
  try {
    final blob = Blob.lookup(repo: repo, oid: id);
    try {
      target.writeAsBytesSync(blob.contentBytes, flush: true);
    } finally {
      blob.free();
    }
  } finally {
    id.free();
  }
});

Future<void> stageWiki(String root, String expected, String digest) =>
    _git(root, (repo) {
      if (_inspect(repo).fingerprint != expected) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      final index = repo.index;
      try {
        index.add(wikiSnapshotPath);
        final entry = index[wikiSnapshotPath];
        final id = entry.oid;
        final blob = Blob.lookup(repo: repo, oid: id);
        try {
          if (sha256.convert(blob.contentBytes).toString() != digest) {
            throw const AppError(AppErrorCode.mergeStale);
          }
          index.write();
          final fresh = _inspect(repo);
          if (fresh.conflicted || fresh.entries[0] != id.sha) {
            throw const AppError(AppErrorCode.mergeIndexUpdateFailed);
          }
        } finally {
          blob.free();
          id.free();
          entry.free();
        }
      } finally {
        index.free();
      }
    });
