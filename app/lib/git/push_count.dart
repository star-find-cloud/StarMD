import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' show LibGit2Error;
import 'package:path/path.dart' as p;

/// An optional cache inside the repository's own .git directory. It never
/// updates real references. A changed tracker supersedes a previous preview.
class _Target {
  _Target(this.file, this.endpoint, this.tracking, this.separate);
  final File? file;
  final String endpoint;
  final String? tracking;
  final bool separate;

  static String _digest(List<String> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();

  static _Target? read(
    Repository repo, {
    String? remoteName,
    String? url,
    String? targetRef,
  }) {
    if (repo.isBranchUnborn || repo.isHeadDetached) return null;
    final head = repo.head;
    Branch? branch;
    Remote? remote;
    Reference? tracking;
    Oid? oid;
    try {
      branch = Branch.lookup(repo: repo, name: head.shorthand);
      final name = branch.upstreamRemote;
      final target = branch.upstreamMerge;
      if (!target.startsWith('refs/heads/') || name == '.') return null;
      remote = Remote.lookup(repo: repo, name: name);
      final fetch = remote.url;
      final push = remote.pushUrl.isEmpty ? fetch : remote.pushUrl;
      if (remoteName != null &&
          (name != remoteName || target != targetRef || url != push)) {
        return null;
      }
      tracking = branch.upstreamOrNull;
      if (tracking != null && tracking.isRemote) oid = tracking.target;
      final git = p.join(repo.workdir, '.git');
      final privateDir =
          p.equals(repo.path, git) &&
          FileSystemEntity.typeSync(git, followLinks: false) ==
              FileSystemEntityType.directory;
      final key = _digest([name, target]);
      return _Target(
        privateDir ? File(p.join(git, 'starmd-push-$key.json')) : null,
        _digest([fetch, push]),
        oid?.sha,
        fetch != push,
      );
    } finally {
      oid?.free();
      tracking?.free();
      remote?.free();
      branch?.free();
      head.free();
    }
  }

  void save({String? tip, bool known = true}) {
    final dest = file;
    if (dest == null) return;
    final kind = FileSystemEntity.typeSync(dest.path, followLinks: false);
    if (kind != FileSystemEntityType.notFound &&
        kind != FileSystemEntityType.file) {
      return;
    }
    // Never truncate an existing path (it might be a link or hard link).
    final temp = File(
      '${dest.path}.$pid.${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      temp.createSync(exclusive: true);
      temp.writeAsStringSync(
        jsonEncode({
          'version': 1,
          'endpoint': endpoint,
          'tracking': tracking,
          if (known) 'tip': tip,
        }),
      );
      temp.renameSync(dest.path);
    } on FileSystemException {
      // Optional metadata cannot turn a completed Git operation into a failure.
    }
  }

  int? count(Repository repo, Oid local) {
    final path = file?.path;
    final kind = path == null
        ? FileSystemEntityType.notFound
        : FileSystemEntity.typeSync(path, followLinks: false);
    String? tip;
    if (kind == FileSystemEntityType.file) {
      final cached = jsonDecode(file!.readAsStringSync());
      if (cached is! Map || cached['version'] != 1) return null;
      if (cached['endpoint'] != endpoint) {
        save(known: false);
        return null;
      }
      if (cached['tracking'] == tracking) {
        if (!cached.containsKey('tip')) return null;
        if (cached['tip'] == null) return _allCommits(repo, local);
        if (cached['tip'] is! String) return null;
        tip = cached['tip'] as String;
      }
    } else if (kind != FileSystemEntityType.notFound) {
      return null;
    }
    if (tip == null) {
      if (separate || tracking == null) return null;
      tip = tracking!;
      // Pin the endpoint on first observation: set-url does not clear refs.
      save(tip: tip);
    }
    if (!RegExp(r'^(?:[0-9a-f]{40}|[0-9a-f]{64})$').hasMatch(tip)) return null;
    if (tip == local.sha) return 0;
    final upstream = Oid.fromSHA(repo, tip);
    try {
      return repo.aheadBehind(local: local, upstream: upstream).first;
    } finally {
      upstream.free();
    }
  }
}

int _allCommits(Repository repo, Oid local) {
  final walker = RevWalk(repo);
  try {
    walker.push(local);
    var count = 0;
    while (true) {
      final next = walker.walk(limit: 1);
      if (next.isEmpty) return count;
      next.single.free();
      count++;
    }
  } finally {
    walker.free();
  }
}

/// Local-only snapshot. No tracker or reliable advertised tip means unknown.
int? unpushedCount(Repository repo, Oid? local) {
  if (local == null) return null;
  try {
    return _Target.read(repo)?.count(repo, local);
  } on LibGit2Error {
    return null;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Only successful advertisement or verified push results advance the cache.
void recordPushTip(
  Repository repo,
  String name,
  String url,
  String ref,
  String? tip,
) {
  try {
    _Target.read(
      repo,
      remoteName: name,
      url: url,
      targetRef: ref,
    )?.save(tip: tip);
  } on LibGit2Error {
    // The upstream was changed or removed by another client.
  }
}

void invalidatePushCount(Repository repo, {bool fetched = false}) {
  try {
    final target = _Target.read(repo);
    if (target == null || (fetched && target.separate)) return;
    target.save(
      known: fetched && target.tracking != null,
      tip: target.tracking,
    );
  } on LibGit2Error {
    // Local Git operations do not depend on a valid tracking ref.
  }
}
