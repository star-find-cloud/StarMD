import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart' show using;
import 'package:git2dart/git2dart.dart';
// The vendored public Remote API only opens named, repository-backed remotes.
// ignore: implementation_imports
import 'package:git2dart/src/bindings/remote.dart' as native_remote;
import 'package:git2dart_binaries/git2dart_binaries.dart'
    show LibGit2Error, git_direction, git_transaction, libgit2Runtime;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'remote_access.dart';
import 'remote_cancellation.dart';
import 'http_transport.dart';
import 'branch_stash.dart';
import 'repository_service.dart' show RepositoryFileChange, commitFileChanges;
import 'push_count.dart';

part 'remote_push.dart';
part 'remote_settings.dart';

enum PullOutcome { upToDate, localAhead, fastForwarded }

class RemoteRepositoryService {
  const RemoteRepositoryService(this.store, {this.httpClientFactory});
  final DocumentStore store;
  final HttpClient Function()? httpClientFactory;

  static Future<T> _http<T>(
    RemoteAddress address,
    RemoteAccess access,
    Future<T> Function(String? url) operation, {
    String? cancelPath,
    HttpClient Function()? httpClientFactory,
  }) async {
    final bridge = await GitHttpTransport.open(
      address,
      access,
      clientFactory: httpClientFactory,
      cancelPath: cancelPath,
    );
    try {
      try {
        return await operation(bridge?.localUrl);
      } catch (error) {
        if (error is AppError &&
            error.code == AppErrorCode.pushVerificationFailed) {
          rethrow;
        }
        if (bridge?.failure != null) throw bridge!.failure!;
        rethrow;
      }
    } finally {
      await bridge?.close();
    }
  }

  /// Lists advertised references without cloning or updating any repository.
  static Future<void> testConnection(String url, RemoteAccess access) async {
    final address = RemoteAddress.parse(url);
    access.validate(address);
    await PlatformSpecific.initialize();
    await _http(
      address,
      access,
      (bridge) => _testConnectionBackground(address, access, bridge),
    );
  }

  Future<GitRemoteSettings> settings() => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _settingsBackground(store.root.path);
  });

  /// Switches the current branch's upstream and updates the selected remote.
  /// Omit [pushUrl] to preserve its override, pass '' to use [url] for both.
  Future<void> saveSettings(
    GitRemoteSettings expected, {
    required String name,
    required String url,
    String? pushUrl,
  }) => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _saveSettingsBackground(
      store.root.path,
      expected,
      name,
      url,
      pushUrl,
    );
  });

  /// Target must be an empty application-managed directory, never a user's tree.
  Future<void> clone(
    String url,
    RemoteAccess access, {
    RemoteCancellation? cancellation,
  }) => store.queue.run(() async {
    await store.resolveDirectory('');
    checkRemoteCancellation(cancellation?.path);
    final address = RemoteAddress.parse(url);
    access.validate(address);
    if (await store.root.list().isEmpty == false) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    await PlatformSpecific.initialize();
    await _http(
      address,
      access,
      (transportUrl) => _cloneBackground(
        store.root.path,
        address,
        access,
        cancellation?.path,
        transportUrl,
      ),
      cancelPath: cancellation?.path,
      httpClientFactory: httpClientFactory,
    );
  });
  Future<String> upstreamUrl() => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _urlBackground(store.root.path);
  });

  /// Caller must keep edit buffers stable and back them up before updating.
  Future<PullOutcome> pull(
    RemoteAccess access, {
    RemoteCancellation? cancellation,
    GitRemoteSettings? expected,
  }) => store.queue.run(() async {
    await store.resolveDirectory('');
    checkRemoteCancellation(cancellation?.path);
    await PlatformSpecific.initialize();
    final snapshot = await _settingsBackground(store.root.path);
    expected?._check(snapshot);
    final selected = snapshot.remotes
        .where((r) => r.name == snapshot.current)
        .firstOrNull;
    if (selected == null || snapshot._merge == null) {
      throw const AppError(AppErrorCode.missingUpstream);
    }
    final address = RemoteAddress.parse(selected.url);
    return _http(
      address,
      access,
      (transportUrl) => _pullBackground(
        store.root.path,
        access,
        cancellation?.path,
        address.url,
        transportUrl,
        snapshot,
      ),
      cancelPath: cancellation?.path,
      httpClientFactory: httpClientFactory,
    );
  });

  Future<PushPlan> preparePush() => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _preparePushBackground(store.root.path);
  });

  /// Reads the actual destination and committed trees without fetching or
  /// modifying the index, worktree or references.
  Future<PushPreview> previewPush(PushPlan plan, RemoteAccess access) =>
      _atPushTarget(plan, access, _previewPushBackground);

  /// Pushes only [plan]'s commit. A reviewed preview also pins the remote
  /// branch tip (including an absent branch) observed before confirmation.
  Future<PushOutcome> push(
    PushPlan plan,
    RemoteAccess access, {
    PushPreview? reviewed,
  }) async {
    if (reviewed != null && !reviewed.plan.matches(plan)) {
      throw const AppError(AppErrorCode.pushPlanChanged);
    }
    return _atPushTarget(
      plan,
      access,
      (root, plan, access, url) => _pushBackground(
        root,
        plan,
        access,
        url,
        verifyRemote: reviewed != null,
        expectedRemote: reviewed?.remoteCommit,
      ),
    );
  }

  Future<T> _atPushTarget<T>(
    PushPlan plan,
    RemoteAccess access,
    Future<T> Function(String, PushPlan, RemoteAccess, String?) operation,
  ) => store.queue.run(() async {
    await store.resolveDirectory('');
    await PlatformSpecific.initialize();
    return _http(
      RemoteAddress.parse(plan.url),
      access,
      (url) => operation(store.root.path, plan, access, url),
      httpClientFactory: httpClientFactory,
    );
  });
}

Repository _openRemoteRepository(String root) {
  if (FileSystemEntity.typeSync('$root/.git', followLinks: false) ==
      FileSystemEntityType.link) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  return Repository.open(root);
}

AppError _remoteError(
  Object error,
  RemoteCallbacks transport, [
  String? cancelPath,
]) {
  final native = error is RemoteOperationError ? error : null;
  return AppError(
    remoteCancelled(cancelPath)
        ? AppErrorCode.operationCancelled
        : transport.destinationRejected
        ? AppErrorCode.credentialScopeChanged
        : transport.verificationRejected
        ? AppErrorCode.serverVerificationFailed
        : native?.code == -16
        ? AppErrorCode.remoteAuthenticationFailed
        : native?.code == -11
        ? AppErrorCode.pushNonFastForward
        : AppErrorCode.remoteFailed,
    nativeErrorClass:
        native?.category ??
        (error is LibGit2Error ? error.errorClass.value : null),
  );
}

Future<void> _cloneBackground(
  String root,
  RemoteAddress address,
  RemoteAccess access,
  String? cancelPath,
  String? transportUrl,
) => Isolate.run(() {
  final transport = RemoteCallbacks(
    transportUrl == null ? address : RemoteAddress.parse(transportUrl),
    transportUrl == null ? access : const RemoteAccess(),
    shouldCancel: () => remoteCancelled(cancelPath),
  );
  try {
    checkRemoteCancellation(cancelPath);
    final repo = Repository.clone(
      url: transportUrl ?? address.url,
      localPath: root,
      callbacks: transport.callbacks,
    );
    try {
      if (transportUrl != null) {
        Remote.setUrl(repo: repo, remote: 'origin', url: address.url);
      }
    } finally {
      repo.free();
    }
    checkRemoteCancellation(cancelPath);
  } catch (error) {
    throw _remoteError(error, transport, cancelPath);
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
  final repo = _openRemoteRepository(root);
  try {
    return _upstreamUrl(repo);
  } finally {
    repo.free();
  }
});

Future<PullOutcome> _pullBackground(
  String root,
  RemoteAccess access,
  String? cancelPath,
  String expectedUrl,
  String? transportUrl,
  GitRemoteSettings expected,
) => Isolate.run(() {
  checkRemoteCancellation(cancelPath);
  final repo = _openRemoteRepository(root);
  try {
    expected._check(_readSettings(repo));
    final journal = File('${repo.path}/starmd-pull.json');
    if (journal.existsSync()) {
      final recovered = _recoverPull(repo, journal);
      if (recovered != null) return recovered;
    }
    if (repo.state != GitRepositoryState.none) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    final address = RemoteAddress.parse(_upstreamUrl(repo));
    if (address.url != expectedUrl) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    access.validate(address);
    final head = repo.head;
    final oldId = head.target;
    final branch = Branch.lookup(repo: repo, name: head.shorthand);
    try {
      final remote = Remote.lookup(repo: repo, name: branch.upstreamRemote);
      final transport = RemoteCallbacks(
        transportUrl == null ? address : RemoteAddress.parse(transportUrl),
        transportUrl == null ? access : const RemoteAccess(),
        shouldCancel: () => remoteCancelled(cancelPath),
      );
      final String? advertised;
      try {
        if (remote.name != expected.current || remote.url != expectedUrl) {
          throw const AppError(AppErrorCode.remoteSettingsChanged);
        }
        if (transportUrl != null) remote.url = transportUrl;
        remote.fetch(callbacks: transport.callbacks);
        checkRemoteCancellation(cancelPath);
        // A normal fetch does not prune a deleted branch. Never apply its
        // stale tracking ref after changing the configured repository.
        advertised = _advertisedCommit(remote, transport, expected._merge!);
        if (advertised == null) {
          throw const AppError(AppErrorCode.missingUpstream);
        }
      } on AppError {
        rethrow;
      } catch (error) {
        throw _remoteError(error, transport, cancelPath);
      } finally {
        remote.free();
      }
      checkRemoteCancellation(cancelPath);
      expected._check(_readSettings(repo));
      final upstream = branch.upstream;
      final newId = upstream.target;
      try {
        if (newId.sha != advertised) {
          throw const AppError(AppErrorCode.remoteSettingsChanged);
        }
        invalidatePushCount(repo, fetched: true);
        final counts = repo.aheadBehind(local: oldId, upstream: newId);
        if (counts[1] == 0) {
          return counts[0] == 0 ? PullOutcome.upToDate : PullOutcome.localAhead;
        }
        if (counts[0] != 0) throw const AppError(AppErrorCode.branchesDiverged);
        // Fetch does not authorize overwriting changes made by an external client.
        void checkHead(Oid expected) {
          final current = repo.head;
          try {
            if (current.name != head.name ||
                current.target.sha != expected.sha ||
                repo.state != GitRepositoryState.none) {
              throw const AppError(AppErrorCode.branchSelectionChanged);
            }
          } finally {
            current.free();
          }
        }

        checkHead(oldId);
        withStashedChanges(
          repo,
          description: 'StarMD: update ${head.shorthand}',
          verifyOriginal: () {
            if (journal.existsSync()) {
              throw const AppError(AppErrorCode.pullRecoveryRequired);
            }
            checkHead(oldId);
          },
          verifyDestination: () => checkHead(newId),
          change: () {
            checkHead(oldId);
            if (repo.status.isNotEmpty) {
              throw const AppError(AppErrorCode.worktreeNotClean);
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
                strategy: {
                  GitCheckout.safe,
                  GitCheckout.recreateMissing,
                  GitCheckout.dontOverwriteIgnored,
                },
              );
              Reference.setTarget(
                repo: repo,
                name: head.name,
                target: newId,
                logMessage: 'StarMD fast-forward pull',
              );
              final verified = repo.head;
              try {
                if (verified.target.sha != newId.sha ||
                    repo.status.isNotEmpty) {
                  throw const AppError(AppErrorCode.pullRecoveryRequired);
                }
              } finally {
                verified.free();
              }
              journal.deleteSync();
            } catch (_) {
              throw const AppError(AppErrorCode.pullRecoveryRequired);
            } finally {
              target.free();
            }
          },
        );
        return PullOutcome.fastForwarded;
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
