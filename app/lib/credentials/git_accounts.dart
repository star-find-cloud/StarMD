import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart' show WorkspaceQueue;
import '../git/remote_access.dart';
import 'credential_vault.dart';

const _invalid = AppError(AppErrorCode.credentialInvalid);
const _changed = AppError(AppErrorCode.credentialScopeChanged);
const _missing = AppError(AppErrorCode.credentialMissing);
const _unavailable = AppError(AppErrorCode.credentialStorageUnavailable);

String _newId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _scheme(RemoteProtocol protocol) => switch (protocol) {
  RemoteProtocol.https => 'https',
  RemoteProtocol.ssh => 'ssh',
  RemoteProtocol.http => throw const AppError(AppErrorCode.insecureCredentials),
};

/// Account metadata never contains key material, including SSH passphrases.
class GitAccount {
  const GitAccount._(
    this.id,
    this.name,
    this.host,
    this.protocol,
    this.user,
    this._secret,
  );
  final String id, name, host, user;
  final RemoteProtocol protocol;
  final _SecretRef _secret;

  bool _matches(RemoteAddress address) =>
      protocol == address.protocol &&
      host == GitAccounts.hostFor(address.url) &&
      (address.sshUser == null || address.sshUser == user);

  static Map<String, Object> _identityOf(
    String id,
    String host,
    RemoteProtocol protocol,
    String user,
    String revision,
  ) => {
    'id': id,
    'host': host,
    'protocol': _scheme(protocol),
    'user': user,
    'revision': revision,
  };
  Map<String, Object> get _identity =>
      _identityOf(id, host, protocol, user, _secret.revision);
  Map<String, Object> get _json => {
    ..._identity,
    'name': name,
    'parts': _secret.parts,
  };

  factory GitAccount._decode(Map<String, dynamic> data) => GitAccount._(
    data['id'] as String,
    data['name'] as String,
    data['host'] as String,
    switch (data['protocol']) {
      'https' => RemoteProtocol.https,
      'ssh' => RemoteProtocol.ssh,
      _ => throw _invalid,
    },
    data['user'] as String,
    _SecretRef.decode(data),
  );
}

/// An exact authorization. A null account means explicit anonymous access.
class GitBinding {
  const GitBinding._(
    this.project,
    this.remote,
    this.url,
    this.accountId,
    this.invalid,
  );
  final String project, remote, url;
  final String? accountId;
  final bool invalid;

  GitBinding _withInvalid(bool value) =>
      GitBinding._(project, remote, url, accountId, value);

  Map<String, Object?> get _json => {
    'project': project,
    'remote': remote,
    'url': url,
    'accountId': accountId,
    'invalid': invalid,
  };
}

/// App-private account catalog. One instance is owned by the workspace manager.
/// Only a confirmed binding, never a host match, enables automatic access.
class GitAccounts extends ChangeNotifier {
  GitAccounts(Directory managed, this._vault)
    : _file = File(p.join(managed.path, 'git_accounts.json'));
  final CredentialVault _vault;
  final File _file;
  final _queue = WorkspaceQueue();
  String? _baseline;
  bool _loaded = false;
  List<GitAccount> _accounts = const [];
  List<GitBinding> _bindings = const [];
  _SecretRef? _pending;
  List<GitAccount> get accounts => _accounts;
  List<GitBinding> get bindings => _bindings;

  /// Service authority including non-default port, without SSH user or path.
  static String hostFor(String url) {
    final address = RemoteAddress.parse(url);
    if (address.protocol == RemoteProtocol.ssh &&
        !address.url.toLowerCase().startsWith('ssh://')) {
      return address.host.toLowerCase();
    }
    return Uri.parse(address.url).authority.split('@').last.toLowerCase();
  }

  List<GitAccount> candidates(String url) {
    final address = RemoteAddress.parse(url);
    return List.unmodifiable(_accounts.where((a) => a._matches(address)));
  }

  GitBinding? binding(String project, String remote, String url) => _bindings
      .where(
        (b) =>
            b.project == project && b.remote == remote && b.url == url.trim(),
      )
      .firstOrNull;

  GitAccount _account(String id) =>
      _accounts.firstWhere((a) => a.id == id, orElse: () => throw _missing);

  static GitAccount? _selection(
    List<GitAccount> accounts,
    RemoteAddress address,
    String? id,
  ) {
    if (id == null) {
      const RemoteAccess().validate(address);
      return null;
    }
    if (address.protocol == RemoteProtocol.http) {
      throw const AppError(AppErrorCode.insecureCredentials);
    }
    final account = accounts.firstWhere(
      (a) => a.id == id,
      orElse: () => throw _missing,
    );
    if (!account._matches(address)) throw _changed;
    CredentialScope(CredentialPurpose.git, address.url, account.user);
    return account;
  }

  Future<void> bind(
    String project,
    String remote,
    String url,
    String? accountId,
  ) => bindAll(project, remote, {url: accountId});

  /// Publish fetch and push authorizations together. Other remotes are untouched.
  Future<void> bindAll(
    String project,
    String remote,
    Map<String, String?> selections, {
    Iterable<String> removeUrls = const [],
  }) {
    final selected = {
      for (final e in selections.entries) e.key.trim(): e.value,
    };
    final remove = removeUrls.map((url) => url.trim()).toSet();
    return _run(() async {
      if (project.isEmpty || remote.isEmpty) {
        throw const AppError(AppErrorCode.invalidInput);
      }
      final next = [..._bindings]
        ..removeWhere(
          (b) =>
              b.project == project &&
              b.remote == remote &&
              remove.contains(b.url),
        );
      for (final entry in selected.entries) {
        final address = RemoteAddress.parse(entry.key);
        _selection(_accounts, address, entry.value);
        next.remove(binding(project, remote, address.url));
        next.add(
          GitBinding._(project, remote, address.url, entry.value, false),
        );
      }
      await _publish(_accounts, next);
    });
  }

  /// An old request or dialog cannot invalidate or unlink a later choice.
  Future<void> markInvalid(GitBinding binding) => _run(() async {
    if (binding.invalid || !_bindings.contains(binding)) return;
    await _publish(_accounts, [
      for (final b in _bindings) b == binding ? b._withInvalid(true) : b,
    ]);
  });

  Future<void> unbind(GitBinding binding) => _run(() async {
    if (!_bindings.contains(binding)) return;
    await _publish(_accounts, [..._bindings]..remove(binding));
  });

  Future<RemoteAccess> access(GitBinding binding) => _run(() {
    if (!_bindings.contains(binding)) throw _changed;
    if (binding.invalid) {
      throw const AppError(AppErrorCode.remoteAuthenticationFailed);
    }
    return _access(binding.url, binding.accountId);
  });

  /// Only for an explicit user selection when testing or cloning. Never binds.
  Future<RemoteAccess> selectedAccess(String url, String? accountId) =>
      _run(() => _access(url, accountId));

  Future<RemoteAccess> _access(String url, String? id) async {
    final address = RemoteAddress.parse(url);
    final account = _selection(_accounts, address, id);
    if (account == null) return const RemoteAccess();
    final values = await account._secret.read(_vault.store, account._identity);
    final scope = CredentialScope(
      CredentialPurpose.git,
      address.url,
      account.user,
    );
    return _restore(scope, values)..validate(address);
  }

  static RemoteAccess _restore(
    CredentialScope scope,
    Map<String, String> values,
  ) => RemoteAccess(
    username: scope.account,
    scope: scope,
    password: values['password'] ?? '',
    publicKey: values['publicKey'] ?? '',
    privateKey: values['privateKey'] ?? '',
    passphrase: values['passphrase'] ?? '',
    hostFingerprint: values['hostFingerprint'] ?? '',
  );

  /// Copy a legacy record only after the user supplies its exact address and
  /// username. The original is preserved and no project is authorized here.
  Future<GitAccount> importLegacy(String url, String user, String name) async {
    final address = RemoteAddress.parse(url);
    final scope = CredentialScope(CredentialPurpose.git, address.url, user);
    final values = await _vault.read(scope);
    if (values == null) throw _missing;
    final old = _restore(scope, values)..validate(address);
    return save(
      name: name,
      host: hostFor(url),
      protocol: address.protocol,
      user: user,
      secret: old,
    );
  }

  /// A new secret replaces the account for all explicitly linked projects.
  /// The service and protocol are immutable. Renaming alone retains the secret.
  Future<GitAccount> save({
    String? id,
    required String name,
    required String host,
    required RemoteProtocol protocol,
    required String user,
    RemoteAccess? secret,
  }) => _run(() async {
    final old = id == null ? null : _account(id);
    final label = name.trim();
    final username = user.trim();
    final service = host.trim().toLowerCase();
    // Validate the service with the same parser as actual remotes. This path
    // is never persisted or authorized. Only _access creates a usable scope.
    final endpoint = '${_scheme(protocol)}://$service/repo.git';
    final uri = Uri.tryParse(endpoint);
    if (label.isEmpty ||
        username.isEmpty ||
        service.isEmpty ||
        uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.path != '/repo.git' ||
        service.contains('@') ||
        service.contains('/') ||
        _accounts.any((a) => a.id != id && a.name == label)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final normalized = hostFor(endpoint);
    if (old != null && (old.host != normalized || old.protocol != protocol)) {
      throw _changed;
    }
    final accountId = id ?? _newId();
    final update = secret != null || old?.user != username;
    final suppliedScope = secret?.scope;
    if (suppliedScope != null) {
      suppliedScope.authorize(
        CredentialPurpose.git,
        suppliedScope.endpoint,
        username,
      );
      final source = RemoteAddress.parse(suppliedScope.endpoint);
      if (source.protocol != protocol || hostFor(source.url) != normalized) {
        throw _changed;
      }
    }
    if (secret == null &&
        (old == null || _bindings.any((b) => b.accountId == id && b.invalid))) {
      throw _missing;
    }
    final values =
        secret?.protectedValues ??
        (update ? await old!._secret.read(_vault.store, old._identity) : null);
    Uint8List? payload;
    var reference = old?._secret;
    if (values != null) {
      final scope = CredentialScope(CredentialPurpose.git, endpoint, username);
      final access = _restore(scope, values)
        ..validate(RemoteAddress.parse(endpoint));
      if (protocol == RemoteProtocol.https && access.password.isEmpty) {
        throw const AppError(AppErrorCode.invalidInput);
      }
      final revision = _newId();
      final identity = GitAccount._identityOf(
        accountId,
        normalized,
        protocol,
        username,
        revision,
      );
      payload = _SecretRef.encode(identity, values);
      reference = _SecretRef(
        revision,
        (payload.length / _SecretRef.limit).ceil(),
      );
    }
    final account = GitAccount._(
      accountId,
      label,
      normalized,
      protocol,
      username,
      reference!,
    );
    final next = [
      for (final a in _accounts) a.id == id ? account : a,
      if (old == null) account,
    ];
    final links = _bindings.map((b) {
      if (!update || b.accountId != accountId) return b;
      _selection(next, RemoteAddress.parse(b.url), accountId);
      return b._withInvalid(false);
    }).toList();
    if (payload != null) {
      // Journal the new, unpublished revision before the first system write.
      await _publish(_accounts, _bindings, pending: reference, notify: false);
      try {
        await reference.write(_vault.store, payload);
        await _publish(next, links, pending: old?._secret);
      } on AppError {
        await _cleanup();
        rethrow;
      }
      await _cleanup();
    } else {
      await _publish(next, links);
    }
    return account;
  });

  Future<void> delete(String id) => _run(() async {
    final account = _account(id);
    await _publish(
      [..._accounts]..remove(account),
      [..._bindings]..removeWhere((b) => b.accountId == id),
      pending: account._secret,
    );
    await _cleanup();
  });

  Future<void> _cleanup() async {
    final pending = _pending;
    if (pending == null) return;
    await pending.delete(_vault.store);
    await _publish(_accounts, _bindings, notify: false);
  }

  Future<void> load() => _run(() async {}, reload: true);

  /// Hold the private catalog lock across OS storage operations. If another
  /// app process revoked a binding, never use a stale in-memory authorization.
  Future<T> _run<T>(Future<T> Function() operation, {bool reload = false}) =>
      _queue.run(() async {
        RandomAccessFile? lock;
        try {
          final dir = _file.parent.absolute;
          await dir.create(recursive: true);
          final lockFile = File('${_file.path}.lock');
          if (!p.equals(await dir.resolveSymbolicLinks(), dir.path) ||
              await FileSystemEntity.isLink(lockFile.path) ||
              await FileSystemEntity.isLink(_file.path)) {
            throw _unavailable;
          }
          lock = await lockFile.open(mode: FileMode.append);
          await lock.lock(FileLock.exclusive);
          final raw = await _file.exists() ? await _file.readAsString() : null;
          if (reload || !_loaded) {
            _decode(raw);
            _baseline = raw;
            _loaded = true;
            if (reload) notifyListeners();
          } else if (_baseline != raw) {
            throw const AppError(AppErrorCode.preferencesChanged);
          }
          await _cleanup();
          return await operation();
        } on FileSystemException {
          throw _unavailable;
        } on FormatException {
          throw _invalid;
        } finally {
          await lock?.close();
        }
      });

  void _decode(String? raw) {
    if (raw == null) {
      _accounts = const [];
      _bindings = const [];
      _pending = null;
      return;
    }
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['version'] != 1) throw _invalid;
      final accounts = [
        for (final a in data['accounts'] as List) GitAccount._decode(a),
      ];
      final links = <GitBinding>[];
      final keys = <(String, String, String)>{};
      for (final b in data['bindings'] as List) {
        final link = GitBinding._(
          b['project'],
          b['remote'],
          b['url'],
          b['accountId'],
          b['invalid'],
        );
        if (!keys.add((link.project, link.remote, link.url))) throw _invalid;
        _selection(accounts, RemoteAddress.parse(link.url), link.accountId);
        links.add(link);
      }
      final pending = data['pending'] == null
          ? null
          : _SecretRef.decode(data['pending']);
      if (accounts.map((a) => a.id).toSet().length != accounts.length ||
          accounts.any((a) => a._secret.revision == pending?.revision)) {
        throw _invalid;
      }
      _pending = pending;
      _accounts = List.unmodifiable(accounts);
      _bindings = List.unmodifiable(links);
    } catch (_) {
      throw _invalid;
    }
  }

  Future<void> _publish(
    List<GitAccount> accounts,
    List<GitBinding> links, {
    _SecretRef? pending,
    bool notify = true,
  }) async {
    final raw = jsonEncode({
      'version': 1,
      'accounts': [for (final a in accounts) a._json],
      'bindings': [for (final b in links) b._json],
      if (pending != null)
        'pending': {'revision': pending.revision, 'parts': pending.parts},
    });
    final output = File('${_file.path}.${_newId()}.tmp');
    try {
      await output.writeAsString(raw, flush: true);
      await output.rename(_file.path);
    } on FileSystemException {
      if (await output.exists()) await output.delete();
      throw _unavailable;
    }
    _baseline = raw;
    _accounts = List.unmodifiable(accounts);
    _bindings = List.unmodifiable(links);
    _pending = pending;
    if (notify) notifyListeners();
  }
}

/// Both native Git credential bridges accept up to 2560 bytes per record.
/// All chunks, including the integrity digest, stay in system storage.
class _SecretRef {
  const _SecretRef(this.revision, this.parts);
  final String revision;
  final int parts;
  static const int limit = 2560;
  String _key(int index) => 'v1.git-account.$revision.$index';

  factory _SecretRef.decode(Map<String, dynamic> data) {
    final revision = data['revision'] as String;
    final parts = data['parts'] as int;
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(revision) || parts < 1) {
      throw _invalid;
    }
    return _SecretRef(revision, parts);
  }

  static Uint8List encode(
    Map<String, Object> identity,
    Map<String, String> values,
  ) {
    final body = utf8.encode(
      jsonEncode({'version': 1, ...identity, 'values': values}),
    );
    return Uint8List.fromList([...sha256.convert(body).bytes, ...body]);
  }

  Future<void> write(SecureCredentialStore store, Uint8List bytes) async {
    for (var i = 0; i < parts; i++) {
      await store.write(
        _key(i),
        bytes.sublist(i * limit, min((i + 1) * limit, bytes.length)),
      );
    }
  }

  Future<Map<String, String>> read(
    SecureCredentialStore store,
    Map<String, Object> identity,
  ) async {
    final buffer = BytesBuilder(copy: false);
    for (var i = 0; i < parts; i++) {
      final chunk = await store.read(_key(i));
      if (chunk == null) throw _missing;
      buffer.add(chunk);
    }
    try {
      final bytes = buffer.takeBytes();
      final body = Uint8List.sublistView(bytes, 32);
      if (!listEquals(bytes.sublist(0, 32), sha256.convert(body).bytes)) {
        throw _invalid;
      }
      final data = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      if (data['version'] != 1 ||
          identity.entries.any((e) => data[e.key] != e.value)) {
        throw _invalid;
      }
      return Map<String, String>.from(data['values'] as Map);
    } catch (_) {
      throw _invalid;
    }
  }

  Future<void> delete(SecureCredentialStore store) async {
    for (var i = 0; i < parts; i++) {
      await store.delete(_key(i));
    }
  }
}
