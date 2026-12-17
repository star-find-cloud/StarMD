part of 'remote_repository_service.dart';

/// The effective fetch and push endpoints. Invalid saved URLs (including
/// embedded passwords) are never returned to the editor and must be replaced.
class GitRemoteInfo {
  const GitRemoteInfo._(
    this.name,
    this.url,
    this.pushUrl,
    this.separatePushUrl,
  );
  final String name, url, pushUrl;
  final bool separatePushUrl;
}

/// A local snapshot, including the upstream ref and the original configuration
/// identity even when a URL could not be exposed to the UI.
class GitRemoteSettings {
  GitRemoteSettings._(
    this.branch,
    this.current,
    this._merge,
    this._identity,
    List<GitRemoteInfo> remotes,
  ) : remotes = List.unmodifiable(remotes);
  final String branch;
  final String? current;
  final String? _merge;
  final String _identity;
  final List<GitRemoteInfo> remotes;

  bool get hasUpstream => current != null && _merge != null;

  void _check(GitRemoteSettings other) {
    if (_identity != other._identity) {
      throw const AppError(AppErrorCode.remoteSettingsChanged);
    }
  }
}

String _displayUrl(String value) {
  try {
    return RemoteAddress.parse(value).url;
  } on AppError {
    return '';
  }
}

GitRemoteSettings _readSettings(Repository repo) {
  final head = repo.isBranchUnborn ? null : repo.head;
  final config = repo.configSnapshot;
  try {
    final branch =
        head?.shorthand ??
        File('${repo.path}/HEAD')
            .readAsStringSync()
            .trim()
            .replaceFirst('ref: refs/heads/', '');
    final current = config
        .multivar(variable: 'branch.$branch.remote')
        .lastOrNull;
    final merge = config.multivar(variable: 'branch.$branch.merge').lastOrNull;
    final names = repo.remotes..sort();
    final identity = <Object?>[repo.path, branch, current, merge];
    final remotes = <GitRemoteInfo>[];
    for (final name in names) {
      final remote = Remote.lookup(repo: repo, name: name);
      try {
        final url = remote.url;
        final push = remote.pushUrl;
        identity.add([name, url, push]);
        remotes.add(
          GitRemoteInfo._(
            name,
            _displayUrl(url),
            _displayUrl(push.isEmpty ? url : push),
            push.isNotEmpty,
          ),
        );
      } finally {
        remote.free();
      }
    }
    return GitRemoteSettings._(
      branch,
      names.contains(current) ? current : null,
      merge,
      sha256.convert(utf8.encode(jsonEncode(identity))).toString(),
      remotes,
    );
  } finally {
    config.free();
    head?.free();
  }
}

Future<GitRemoteSettings> _settingsBackground(String root) => Isolate.run(() {
  Repository? repo;
  try {
    repo = _openRemoteRepository(root);
    return _readSettings(repo);
  } on LibGit2Error {
    throw const AppError(AppErrorCode.gitFailed);
  } finally {
    repo?.free();
  }
});

Future<void> _saveSettingsBackground(
  String root,
  GitRemoteSettings expected,
  String name,
  String url,
  String? pushUrl,
) => Isolate.run(() {
  final fetch = RemoteAddress.parse(url).url;
  final selected = expected.remotes.where((r) => r.name == name).firstOrNull;
  if (selected == null && (name != 'origin' || expected.remotes.isNotEmpty)) {
    throw const AppError(AppErrorCode.invalidInput);
  }
  final separate =
      pushUrl ?? (selected?.separatePushUrl == true ? selected!.pushUrl : '');
  if (pushUrl == null &&
      selected?.separatePushUrl == true &&
      separate.isEmpty) {
    throw const AppError(AppErrorCode.invalidRemoteUrl);
  }
  final push = separate.isEmpty ? '' : RemoteAddress.parse(separate).url;
  final repo = _openRemoteRepository(root);
  final config = repo.config;
  try {
    if (repo.isHeadDetached) throw const AppError(AppErrorCode.missingUpstream);
    final branch = expected.branch;
    final merge = expected._merge ?? 'refs/heads/$branch';
    if (!merge.startsWith('refs/heads/') || !Reference.isValidName(merge)) {
      throw const AppError(AppErrorCode.missingUpstream);
    }
    // git2dart's lock helper immediately unlocks. Hold libgit2's native
    // transaction until URL, push URL and branch selection are all staged.
    using((arena) {
      final git = libgit2Runtime.bindings;
      final tx = arena<Pointer<git_transaction>>();
      // ignore: invalid_use_of_internal_member
      if (git.git_config_lock(tx, config.pointer) < 0) {
        throw const AppError(AppErrorCode.gitFailed);
      }
      try {
        expected._check(_readSettings(repo));
        if (selected == null) {
          config['remote.origin.fetch'] = '+refs/heads/*:refs/remotes/origin/*';
        }
        if (selected?.url != fetch) config['remote.$name.url'] = fetch;
        if (push.isNotEmpty) {
          config['remote.$name.pushurl'] = push;
        } else if (selected?.separatePushUrl == true) {
          config.delete('remote.$name.pushurl');
        }
        config['branch.$branch.remote'] = name;
        config['branch.$branch.merge'] = merge;
        if (git.git_transaction_commit(tx.value) < 0) {
          throw const AppError(AppErrorCode.gitFailed);
        }
      } finally {
        git.git_transaction_free(tx.value);
      }
    });
    final updated = _readSettings(repo);
    final saved = updated.remotes.where((r) => r.name == name).firstOrNull;
    if (updated.current != name ||
        updated.branch != branch ||
        updated._merge != merge ||
        saved?.url != fetch ||
        saved?.pushUrl != (push.isEmpty ? fetch : push)) {
      throw const AppError(AppErrorCode.remoteSettingsChanged);
    }
    if (expected.current != name ||
        selected?.url != fetch ||
        selected?.pushUrl != saved!.pushUrl) {
      invalidatePushCount(repo);
    }
  } on LibGit2Error {
    throw const AppError(AppErrorCode.gitFailed);
  } finally {
    config.free();
    repo.free();
  }
});

Future<void> _testConnectionBackground(
  RemoteAddress address,
  RemoteAccess access,
  String? bridge,
) => Isolate.run(() {
  final transport = RemoteCallbacks(
    bridge == null ? address : RemoteAddress.parse(bridge),
    bridge == null ? access : const RemoteAccess(),
  );
  try {
    final remote = native_remote.createDetached(url: bridge ?? address.url);
    try {
      native_remote.connect(
        remotePointer: remote,
        direction: git_direction.fromValue(GitDirection.fetch.value),
        callbacks: transport.callbacks,
      );
      try {
        for (final ref in native_remote.lsRemotes(remote)) {
          (ref['oid'] as Oid).free();
          (ref['loid'] as Oid?)?.free();
        }
      } finally {
        native_remote.disconnect(remote);
      }
    } finally {
      native_remote.free(remote);
    }
  } catch (error) {
    throw _remoteError(error, transport);
  }
});
