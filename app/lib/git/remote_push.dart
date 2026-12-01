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

PushPlan _pushPlan(Repository repo, String root) {
  if (repo.state != GitRepositoryState.none ||
      File('$root/.git/starmd-pull.json').existsSync()) {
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
    return _pushPlan(repo, root);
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

Future<PushOutcome> _pushBackground(
  String root,
  PushPlan plan,
  RemoteAccess access,
  String? transportUrl,
) => Isolate.run(() {
  final repo = _openRemoteRepository(root);
  try {
    if (!plan.matches(_pushPlan(repo, root))) {
      throw const AppError(AppErrorCode.pushPlanChanged);
    }
    final address = RemoteAddress.parse(plan.url);
    access.validate(address);
    var rejected = false;
    var pushStarted = false;
    final transport = RemoteCallbacks(
      transportUrl == null ? address : RemoteAddress.parse(transportUrl),
      transportUrl == null ? access : const RemoteAccess(),
      pushUpdateReference: (_, message) {
        if (message.isNotEmpty) rejected = true;
      },
    );
    final remote = Remote.lookup(repo: repo, name: plan.remote);
    try {
      // Instance-only URLs: listing and verification must use the confirmed
      // push endpoint even when a separate fetch URL is configured.
      remote.url = transportUrl ?? plan.url;
      remote.pushUrl = transportUrl ?? plan.url;
      if (_advertisedCommit(remote, transport, plan.targetRef) == plan.commit) {
        return PushOutcome.upToDate;
      }
      if (!plan.matches(_pushPlan(repo, root))) {
        throw const AppError(AppErrorCode.pushPlanChanged);
      }
      // No '+' and no wildcard: only the confirmed commit and destination ref.
      pushStarted = true;
      remote.push(
        refspecs: ['${plan.commit}:${plan.targetRef}'],
        callbacks: transport.callbacks,
      );
      if (rejected) throw const AppError(AppErrorCode.pushRejected);
      if (_advertisedCommit(remote, transport, plan.targetRef) != plan.commit) {
        throw const AppError(AppErrorCode.pushVerificationFailed);
      }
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
      remote.free();
    }
  } finally {
    repo.free();
  }
});
