part of 'remote_repository_service.dart';

enum PushOutcome { upToDate, pushed }

/// Snapshot shown for explicit confirmation, then rechecked before sending.
class PushPlan {
  const PushPlan(
    this.remote,
    this.url,
    this.sourceRef,
    this.targetRef,
    this.commit,
  );
  final String remote, url, sourceRef, targetRef, commit;
  bool matches(PushPlan other) =>
      remote == other.remote &&
      url == other.url &&
      sourceRef == other.sourceRef &&
      targetRef == other.targetRef &&
      commit == other.commit;
}

/// The target branch tip (null for a new branch) and the commits reachable
/// from the selected tip but not the target, descendants before ancestors.
class PushPreview {
  PushPreview({
    required this.plan,
    required this.remoteCommit,
    required List<PushCommit> commits,
  }) : commits = List.unmodifiable(commits);

  final PushPlan plan;
  final String? remoteCommit;
  final List<PushCommit> commits;
}

class PushCommit {
  PushCommit({
    required this.oid,
    required this.title,
    required this.time,
    required Map<String, RepositoryFileChange> files,
  }) : files = Map.unmodifiable(files);

  final String oid, title;

  /// Committer time in the local time zone.
  final DateTime time;
  final Map<String, RepositoryFileChange> files;
}

PushPlan _pushPlan(Repository repo) {
  if (repo.state != GitRepositoryState.none ||
      File('${repo.path}/starmd-pull.json').existsSync()) {
    throw const AppError(AppErrorCode.repositoryBusy);
  }
  if (repo.isBranchUnborn || repo.isHeadDetached) {
    throw const AppError(AppErrorCode.missingUpstream);
  }
  final head = repo.head;
  final oid = head.target;
  try {
    final branch = Branch.lookup(repo: repo, name: head.shorthand);
    final config = repo.config;
    try {
      final target = config['branch.${head.shorthand}.merge'].value;
      if (!target.startsWith('refs/heads/') || !Reference.isValidName(target)) {
        throw const AppError(AppErrorCode.missingUpstream);
      }
      final remote = Remote.lookup(repo: repo, name: branch.upstreamRemote);
      try {
        final address = RemoteAddress.parse(
          remote.pushUrl.isEmpty ? remote.url : remote.pushUrl,
        );
        return PushPlan(remote.name, address.url, head.name, target, oid.sha);
      } finally {
        remote.free();
      }
    } finally {
      config.free();
      branch.free();
    }
  } on AppError {
    rethrow;
  } catch (_) {
    throw const AppError(AppErrorCode.missingUpstream);
  } finally {
    oid.free();
    head.free();
  }
}

Future<PushPlan> _preparePushBackground(String root) => Isolate.run(() {
  final repo = _openRemoteRepository(root);
  try {
    return _pushPlan(repo);
  } finally {
    repo.free();
  }
});

String? _advertisedCommit(
  Remote remote,
  RemoteCallbacks transport,
  String target,
) {
  final refs = remote.ls(callbacks: transport.callbacks);
  try {
    for (final ref in refs) {
      if (ref.name == target) return ref.oid.sha;
    }
    return null;
  } finally {
    for (final ref in refs) {
      ref.oid.free();
      ref.localId?.free();
    }
  }
}

({Remote remote, RemoteCallbacks transport, bool separate}) _openPushTarget(
  Repository repo,
  PushPlan plan,
  RemoteAccess access,
  String? transportUrl, {
  void Function(String, String)? pushUpdateReference,
}) {
  if (!plan.matches(_pushPlan(repo))) {
    throw const AppError(AppErrorCode.pushPlanChanged);
  }
  final address = RemoteAddress.parse(plan.url);
  access.validate(address);
  final transport = RemoteCallbacks(
    transportUrl == null ? address : RemoteAddress.parse(transportUrl),
    transportUrl == null ? access : const RemoteAccess(),
    pushUpdateReference: pushUpdateReference,
  );
  final remote = Remote.lookup(repo: repo, name: plan.remote);
  try {
    final separate = remote.url != plan.url;
    // Override only this instance: listing and verification must both use
    // the push endpoint even when a separate fetch URL is configured.
    remote.url = transportUrl ?? plan.url;
    remote.pushUrl = transportUrl ?? plan.url;
    return (remote: remote, transport: transport, separate: separate);
  } catch (error) {
    remote.free();
    throw _remoteError(error, transport);
  }
}

Future<PushPreview> _previewPushBackground(
  String root,
  PushPlan plan,
  RemoteAccess access,
  String? transportUrl,
) => Isolate.run(() {
  final repo = _openRemoteRepository(root);
  try {
    final (:remote, :transport, separate: _) = _openPushTarget(
      repo,
      plan,
      access,
      transportUrl,
    );
    try {
      final target = _advertisedCommit(remote, transport, plan.targetRef);
      final commits = _pendingCommits(repo, plan.commit, target);
      if (!plan.matches(_pushPlan(repo))) {
        throw const AppError(AppErrorCode.pushPlanChanged);
      }
      recordPushTip(repo, plan.remote, plan.url, plan.targetRef, target);
      return PushPreview(plan: plan, remoteCommit: target, commits: commits);
    } on AppError {
      rethrow;
    } catch (error) {
      throw _remoteError(error, transport);
    } finally {
      remote.free();
    }
  } finally {
    repo.free();
  }
});

List<PushCommit> _pendingCommits(Repository repo, String tip, String? target) {
  if (tip == target) return const [];
  final walker = RevWalk(repo);
  final local = Oid.fromSHA(repo, tip);
  final upstream = target == null ? null : Oid.fromSHA(repo, target);
  try {
    walker.sorting({GitSort.topological, GitSort.time});
    walker.push(local);
    if (upstream != null) {
      final head = Commit.lookup(repo: repo, oid: local);
      try {
        if (!head.descendantOf(upstream)) {
          throw const AppError(AppErrorCode.pushNonFastForward);
        }
      } finally {
        head.free();
      }
      walker.hide(upstream);
    }
    final result = <PushCommit>[];
    while (true) {
      final next = walker.walk(limit: 1);
      if (next.isEmpty) return result;
      final commit = next.single;
      final oid = commit.oid;
      try {
        result.add(
          PushCommit(
            oid: oid.sha,
            title: commit.summary,
            time: DateTime.fromMillisecondsSinceEpoch(commit.time * 1000),
            files: commitFileChanges(repo, commit),
          ),
        );
      } finally {
        oid.free();
        commit.free();
      }
    }
  } finally {
    upstream?.free();
    local.free();
    walker.free();
  }
}

Future<PushOutcome> _pushBackground(
  String root,
  PushPlan plan,
  RemoteAccess access,
  String? transportUrl, {
  required bool verifyRemote,
  required String? expectedRemote,
}) => Isolate.run(() {
  final repo = _openRemoteRepository(root);
  try {
    var rejected = false;
    var pushStarted = false;
    var verified = false;
    String? originalTip;
    final (:remote, :transport, :separate) = _openPushTarget(
      repo,
      plan,
      access,
      transportUrl,
      pushUpdateReference: (_, message) {
        if (message.isNotEmpty) rejected = true;
      },
    );
    try {
      final target = _advertisedCommit(remote, transport, plan.targetRef);
      if ((verifyRemote && expectedRemote != target) ||
          !plan.matches(_pushPlan(repo))) {
        throw const AppError(AppErrorCode.pushPlanChanged);
      }
      if (target == plan.commit) {
        recordPushTip(repo, plan.remote, plan.url, plan.targetRef, target);
        return PushOutcome.upToDate;
      }
      originalTip = target;
      // No '+' and no wildcard: only the confirmed commit and destination ref.
      final refspecs = ['${plan.commit}:${plan.targetRef}'];
      if (separate) {
        // A named remote would advance the fetch tracker's ref even though
        // we published to a different repository. No fetch refspec here.
        final url = transportUrl ?? plan.url;
        final publish = native_remote.createAnonymous(
          // ignore: invalid_use_of_internal_member
          repoPointer: repo.pointer,
          url: url,
        );
        try {
          native_remote.setInstancePushUrl(remotePointer: publish, url: url);
          pushStarted = true;
          native_remote.push(
            remotePointer: publish,
            refspecs: refspecs,
            callbacks: transport.callbacks,
          );
        } finally {
          native_remote.free(publish);
        }
      } else {
        pushStarted = true;
        remote.push(refspecs: refspecs, callbacks: transport.callbacks);
      }
      if (rejected) throw const AppError(AppErrorCode.pushRejected);
      if (_advertisedCommit(remote, transport, plan.targetRef) != plan.commit) {
        throw const AppError(AppErrorCode.pushVerificationFailed);
      }
      verified = true;
      recordPushTip(repo, plan.remote, plan.url, plan.targetRef, plan.commit);
      return PushOutcome.pushed;
    } on AppError {
      rethrow;
    } catch (error) {
      final mapped = _remoteError(error, transport);
      if (pushStarted &&
          mapped.code != AppErrorCode.pushNonFastForward &&
          mapped.code != AppErrorCode.remoteAuthenticationFailed) {
        throw const AppError(AppErrorCode.pushVerificationFailed);
      }
      throw mapped;
    } finally {
      // libgit2 may update the tracking ref as soon as receive-pack succeeds.
      // Until readback succeeds keep the last observed tip, even if the local
      // tracker now points to the submitted commit. Never roll back Git refs.
      if (pushStarted && !verified && !separate) {
        recordPushTip(repo, plan.remote, plan.url, plan.targetRef, originalTip);
      }
      remote.free();
    }
  } finally {
    repo.free();
  }
});
