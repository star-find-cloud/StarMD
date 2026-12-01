import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' show LibGit2Error;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'remote_access.dart';

enum PullOutcome { upToDate, localAhead, fastForwarded }

class RemoteRepositoryService {
  const RemoteRepositoryService(this.store);
  final DocumentStore store;

  /// Target must be an empty application-managed directory, never a user's tree.
  Future<void> clone(String url, RemoteAccess access) =>
      store.queue.run(() async {
        final address = RemoteAddress.parse(url);
        access.validate(address);
        if (await store.root.list().isEmpty == false) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        await PlatformSpecific.initialize();
        await _cloneBackground(store.root.path, address, access);
      });
  Future<String> upstreamUrl() => store.queue.run(() async {
    await PlatformSpecific.initialize();
    return _urlBackground(store.root.path);
  });

  /// Caller must hold all document buffers stable and resolve unsaved drafts.
  Future<PullOutcome> pull(RemoteAccess access) => store.queue.run(() async {
    await PlatformSpecific.initialize();
    return _pullBackground(store.root.path, access);
  });
}

Future<void> _cloneBackground(
  String root,
  RemoteAddress address,
  RemoteAccess access,
) => Isolate.run(() {
  final transport = RemoteCallbacks(address, access);
  try {
    Repository.clone(
      url: address.url,
      localPath: root,
      callbacks: transport.callbacks,
    ).free();
  } catch (error) {
    throw AppError(
      transport.verificationRejected
          ? AppErrorCode.serverVerificationFailed
          : AppErrorCode.remoteFailed,
      nativeErrorClass: error is LibGit2Error ? error.errorClass.value : null,
    );
  }
});

String _upstreamUrl(Repository repo) {
  if (repo.isBranchUnborn || repo.isHeadDetached) {
    throw const AppError(AppErrorCode.missingUpstream);
  }
  final ref = repo.head;
  try {
    final branch = Branch.lookup(repo: repo, name: ref.shorthand);
    try {
      final remote = Remote.lookup(repo: repo, name: branch.upstreamRemote);
      try {
        return remote.url;
      } finally {
        remote.free();
      }
    } finally {
      branch.free();
    }
  } on AppError {
    rethrow;
  } catch (_) {
    throw const AppError(AppErrorCode.missingUpstream);
  } finally {
    ref.free();
  }
}

Future<String> _urlBackground(String root) => Isolate.run(() {
  final repo = Repository.open(root);
  try {
    return _upstreamUrl(repo);
  } finally {
    repo.free();
  }
});

Future<PullOutcome> _pullBackground(
  String root,
  RemoteAccess access,
) => Isolate.run(() {
  final repo = Repository.open(root);
  try {
    final journal = File('$root/.git/starmd-pull.json');
    if (journal.existsSync()) {
      final recovered = _recoverPull(repo, journal);
      if (recovered != null) return recovered;
    }
    if (repo.state != GitRepositoryState.none) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    if (repo.status.isNotEmpty) {
      throw const AppError(AppErrorCode.worktreeNotClean);
    }
    final address = RemoteAddress.parse(_upstreamUrl(repo));
    access.validate(address);
    final head = repo.head;
    final oldId = head.target;
    final branch = Branch.lookup(repo: repo, name: head.shorthand);
    try {
      final remote = Remote.lookup(repo: repo, name: branch.upstreamRemote);
      final transport = RemoteCallbacks(address, access);
      try {
        remote.fetch(callbacks: transport.callbacks);
      } catch (error) {
        throw AppError(
          transport.verificationRejected
              ? AppErrorCode.serverVerificationFailed
              : AppErrorCode.remoteFailed,
          nativeErrorClass: error is LibGit2Error
              ? error.errorClass.value
              : null,
        );
      } finally {
        remote.free();
      }
      final upstream = branch.upstream;
      final newId = upstream.target;
      try {
        final counts = repo.aheadBehind(local: oldId, upstream: newId);
        if (counts[1] == 0) {
          return counts[0] == 0 ? PullOutcome.upToDate : PullOutcome.localAhead;
        }
        if (counts[0] != 0) throw const AppError(AppErrorCode.branchesDiverged);
        // Fetch does not authorize overwriting changes made by an external client.
        final current = repo.head;
        try {
          if (current.name != head.name ||
              current.target.sha != oldId.sha ||
              repo.status.isNotEmpty) {
            throw const AppError(AppErrorCode.worktreeNotClean);
          }
        } finally {
          current.free();
        }
        final target = Commit.lookup(repo: repo, oid: newId);
        try {
          // Retain a recovery record across the two distinct filesystem/ref writes.
          journal.writeAsStringSync(
            jsonEncode({
              'version': 1,
              'reference': head.name,
              'before': oldId.sha,
              'after': newId.sha,
            }),
            flush: true,
          );
          Checkout.commit(
            repo: repo,
            commit: target,
            strategy: {GitCheckout.safe, GitCheckout.recreateMissing},
          );
          Reference.setTarget(
            repo: repo,
            name: head.name,
            target: newId,
            logMessage: 'StarMD fast-forward pull',
          );
          final verified = repo.head;
          try {
            if (verified.target.sha != newId.sha || repo.status.isNotEmpty) {
              throw const AppError(AppErrorCode.pullRecoveryRequired);
            }
          } finally {
            verified.free();
          }
          journal.deleteSync();
          return PullOutcome.fastForwarded;
        } catch (_) {
          throw const AppError(AppErrorCode.pullRecoveryRequired);
        } finally {
          target.free();
        }
      } finally {
        newId.free();
        upstream.free();
      }
    } finally {
      branch.free();
      oldId.free();
      head.free();
    }
  } on AppError {
    rethrow;
  } catch (_) {
    throw const AppError(AppErrorCode.remoteFailed);
  } finally {
    repo.free();
  }
});

PullOutcome? _recoverPull(Repository repo, File journal) {
  try {
    final data = jsonDecode(journal.readAsStringSync()) as Map<String, dynamic>;
    if (data['version'] != 1 ||
        repo.state != GitRepositoryState.none ||
        !RegExp(r'^[0-9a-f]{40,64}$').hasMatch(data['after'] as String)) {
      throw const AppError(AppErrorCode.pullRecoveryRequired);
    }
    final head = repo.head;
    final id = head.target;
    try {
      if (head.name != data['reference']) {
        throw const AppError(AppErrorCode.pullRecoveryRequired);
      }
      if (id.sha == data['after'] && repo.status.isEmpty) {
        journal.deleteSync();
        return PullOutcome.fastForwarded;
      }
      if (id.sha != data['before']) {
        throw const AppError(AppErrorCode.pullRecoveryRequired);
      }
      if (repo.status.isEmpty) {
        journal.deleteSync();
        return null;
      }
      final next = Oid.fromSHA(repo, data['after'] as String);
      final target = Commit.lookup(repo: repo, oid: next);
      final index = repo.index;
      try {
        final indexId = index.writeTree();
        final tree = target.tree;
        final diff = Diff.indexToWorkdir(
          repo: repo,
          index: index,
          flags: {GitDiff.includeUntracked, GitDiff.recurseUntrackedDirs},
        );
        try {
          if (indexId.sha != tree.oid.sha ||
              diff.length != 0 ||
              index.hasConflicts) {
            throw const AppError(AppErrorCode.pullRecoveryRequired);
          }
          Reference.setTarget(
            repo: repo,
            name: head.name,
            target: next,
            logMessage: 'StarMD recover fast-forward pull',
          );
          if (repo.status.isNotEmpty) {
            throw const AppError(AppErrorCode.pullRecoveryRequired);
          }
          journal.deleteSync();
          return PullOutcome.fastForwarded;
        } finally {
          diff.free();
          tree.free();
          indexId.free();
        }
      } finally {
        index.free();
        target.free();
        next.free();
      }
    } finally {
      id.free();
      head.free();
    }
  } catch (_) {
    throw const AppError(AppErrorCode.pullRecoveryRequired);
  }
}
