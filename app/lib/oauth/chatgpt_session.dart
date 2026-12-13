import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../files/document_store.dart';
import 'chatgpt_types.dart';
import 'chatgpt_http_client.dart';

typedef ChatGptRefresh = Future<ChatGptTokens> Function(ChatGptTokens tokens);
typedef ChatGptRevoke = Future<bool> Function(ChatGptTokens tokens);

const _permission = 'chatgpt.tokens.use.direct';

/// One selection in this process. Remembered profiles coordinate rotations
/// with other StarMD processes using an OS file lock and an atomically published vault record.
class ChatGptSession {
  ChatGptSession({
    this.store = const WindowsCredentialStore(),
    ChatGptRefresh? refresh,
    ChatGptRevoke? revoke,
    this.lockDirectory,
    DateTime Function()? now,
  }) : _refresh = refresh ?? _refreshOfficial,
       _revoke = revoke ?? _revokeOfficial,
       _now = now ?? DateTime.now;

  final SecureCredentialStore store;
  final ChatGptRefresh _refresh;
  final ChatGptRevoke _revoke;
  final DateTime Function() _now;
  final Directory? lockDirectory;
  static final _vaultQueue = WorkspaceQueue();
  final _sessionQueue = WorkspaceQueue();
  ChatGptTokens? _tokens;
  bool _remembered = false;
  int _generation = 0;
  _PendingSignOut? _pendingSignOut;

  ChatGptRegistration? get registration => _tokens?.registration;
  String? get idTokenHint => _tokens?.idToken;

  String _reference(ChatGptRegistration identity) =>
      'v1.chatgpt.${sha256.convert(utf8.encode(jsonEncode(identity.toJson())))}';

  Future<Directory> _defaultLockDirectory() async {
    if (Platform.isAndroid) {
      return Directory(
        await WindowsCredentialStore.androidOAuthLockDirectory(),
      );
    }
    final base = Platform.environment['LOCALAPPDATA'];
    if (base == null || base.isEmpty) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    return Directory('$base/StarMD/oauth-locks');
  }

  Future<T> _locked<T>(
    ChatGptRegistration identity,
    Future<T> Function(String) action,
  ) => _vaultQueue.run(() async {
    final reference = _reference(identity);
    final directory = lockDirectory ?? await _defaultLockDirectory();
    RandomAccessFile? lock;
    try {
      await directory.create(recursive: true);
      lock = await File('${directory.path}/$reference.lock')
          .open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      return await action(reference);
    } on FileSystemException {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    } finally {
      await lock?.close();
    }
  });

  void _check(int generation) {
    if (_generation != generation) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
  }

  void _validate(ChatGptTokens value) {
    if (value.registration.issuer != 'https://auth.openai.com' ||
        value.registration.subject.isEmpty ||
        value.registration.clientId.isEmpty ||
        value.registration.clientId == 'dynamic_agent_client' ||
        value.registration.hostId.isEmpty ||
        value.accessToken.isEmpty ||
        !value.scopes.contains(_permission)) {
      throw const AppError(AppErrorCode.modelAuthenticationFailed);
    }
  }

  static const _fields = ['access', 'refresh', 'id'];

  static Uint8List _encodeRecord(Map<String, dynamic> json) =>
      utf8.encode(jsonEncode(json));

  static Map<String, dynamic> _decodeRecord(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, dynamic>) throw const FormatException();
    return json;
  }

  // Version 1 stores the entire session at the root. Version 2 publishes
  // metadata at the same key only after all three Windows blobs are ready.
  static int? _slot(Map<String, dynamic> record) {
    if (record['version'] == 1) return null;
    final slot = record['slot'];
    if (record['version'] == 2 && slot is int && (slot == 0 || slot == 1)) {
      return slot;
    }
    throw const FormatException();
  }

  Future<void> _deleteSlot(String key, int slot) async {
    for (final field in _fields) {
      await store.delete('$key.$slot.$field');
    }
  }

  Future<void> _delete(String key) async {
    await store.delete(key);
    if (Platform.isWindows) {
      // Both slots are addressable even after an interrupted write or delete.
      await _deleteSlot(key, 0);
      await _deleteSlot(key, 1);
    }
  }

  Future<void> _discardSlot(String key, int slot) async {
    try {
      await _deleteSlot(key, slot);
    } on AppError {
      // Inactive blobs cannot be restored. A later write reuses the slot,
      // and explicit deletion retries both slots.
    }
  }

  Future<void> _write(String key, ChatGptTokens value) async {
    final metadata = {
      'registration': value.registration.toJson(),
      'expiresAt': value.expiresAt.toUtc().toIso8601String(),
      'scopes': value.scopes.toList(),
    };
    final tokens = {
      'access': value.accessToken,
      'refresh': value.refreshToken,
      'id': value.idToken,
    };
    if (!Platform.isWindows) {
      final bytes = _encodeRecord({'version': 1, ...metadata, ...tokens});
      if (bytes.length > (Platform.isAndroid ? 256 * 1024 : 2560)) {
        throw const AppError(AppErrorCode.credentialTooLarge);
      }
      await store.write(key, bytes);
      return;
    }

    final previous = await store.read(key);
    int? active;
    try {
      if (previous != null) active = _slot(_decodeRecord(previous));
    } on FormatException {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
    final next = active == 0 ? 1 : 0;
    final manifest = _encodeRecord({'version': 2, 'slot': next, ...metadata});
    final parts = tokens.map(
      (field, token) => MapEntry(field, utf8.encode(token)),
    );
    if (manifest.length > 2560 ||
        parts.values.any((part) => part.length > 2560)) {
      throw const AppError(AppErrorCode.credentialTooLarge);
    }
    try {
      for (final part in parts.entries) {
        await store.write('$key.$next.${part.key}', part.value);
      }
      await store.write(key, manifest);
    } on AppError {
      await _discardSlot(key, next);
      rethrow;
    }
    if (active != null) await _discardSlot(key, active);
  }

  Future<ChatGptTokens?> _read(
    String key,
    ChatGptRegistration registration,
  ) async {
    final bytes = await store.read(key);
    if (bytes == null) return null;
    try {
      final json = _decodeRecord(bytes);
      final slot = _slot(json);
      if (ChatGptRegistration.fromJson(
            json['registration'] as Map<String, dynamic>,
          ) !=
          registration) {
        throw const FormatException();
      }
      if (slot != null) {
        if (!Platform.isWindows) throw const FormatException();
        for (final field in _fields) {
          final part = await store.read('$key.$slot.$field');
          if (part == null) throw const FormatException();
          json[field] = utf8.decode(part);
        }
      }
      final value = ChatGptTokens(
        registration: registration,
        accessToken: json['access'] as String,
        refreshToken: json['refresh'] as String,
        idToken: json['id'] as String,
        expiresAt: DateTime.parse(json['expiresAt'] as String),
        scopes: (json['scopes'] as List).cast<String>().toSet(),
      );
      _validate(value);
      return value;
    } on AppError catch (error) {
      if (error.code == AppErrorCode.credentialStorageUnavailable) rethrow;
      throw const AppError(AppErrorCode.credentialInvalid);
    } catch (_) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
  }

  Future<void> activate(
    ChatGptTokens value, {
    bool remember = false,
    bool clearRemembered = false,
  }) {
    _validate(value);
    final generation = ++_generation;
    final clear =
        clearRemembered || (_remembered && value.registration == registration);
    return _sessionQueue.run(() async {
      _check(generation);
      if (remember || clear) {
        await _locked(value.registration, (key) async {
          _check(generation);
          if (remember) {
            await _write(key, value);
          } else {
            await _delete(key);
          }
        });
      }
      _check(generation);
      _tokens = value;
      _remembered = remember;
    });
  }

  /// Checks for a published local record without changing the active session.
  Future<bool> hasSavedSession(ChatGptRegistration identity) =>
      _locked(identity, (key) async => await store.read(key) != null);

  Future<bool> restore(ChatGptRegistration identity) {
    final generation = ++_generation;
    return _sessionQueue.run(() async {
      _check(generation);
      final value = await _locked(identity, (key) => _read(key, identity));
      _check(generation);
      if (value == null) return false;
      _tokens = value;
      _remembered = true;
      return true;
    });
  }

  Future<void> deactivate() {
    ++_generation;
    _tokens = null;
    _remembered = false;
    return Future.value();
  }

  Future<void> forget(ChatGptRegistration identity) async {
    if (registration == identity) await deactivate();
    await _sessionQueue.run(() => _locked(identity, _delete));
  }

  Future<String> accessToken(ChatGptRegistration identity) {
    final generation = _generation;
    return _sessionQueue.run(() async {
      _check(generation);
      final current = _tokens;
      if (current == null || current.registration != identity) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      Future<String> obtain(String? key) async {
        final previous = key == null ? current : await _read(key, identity);
        _check(generation);
        if (previous == null) {
          await deactivate();
          throw const AppError(AppErrorCode.modelAuthenticationFailed);
        }
        if (previous.expiresAt.isAfter(
          _now().add(const Duration(seconds: 45)),
        )) {
          _tokens = previous;
          return previous.accessToken;
        }
        ChatGptTokens next;
        try {
          next = await _refresh(previous);
          if (next.registration != identity) {
            throw const AppError(AppErrorCode.credentialInvalid);
          }
          _validate(next);
          final pending = _pendingSignOut;
          if (pending != null && pending.generation == generation) {
            pending.tokens = next;
          }
        } on AppError catch (error) {
          if (error.code == AppErrorCode.modelAuthenticationFailed) {
            if (_generation == generation) await deactivate();
            if (key != null) await _delete(key);
          }
          rethrow;
        }
        // The server has consumed the old refresh token even if selection
        // changed while awaiting it. Publish the rotated set under its own key.
        if (key != null) {
          try {
            await _write(key, next);
          } on AppError {
            if (_generation == generation) {
              _tokens = next;
              _remembered = false;
            }
            await _delete(key);
            rethrow;
          }
        }
        _check(generation);
        _tokens = next;
        return next.accessToken;
      }

      return _remembered ? _locked(identity, obtain) : obtain(null);
    });
  }

  /// Immediately stops local usage. False means remote revocation is unconfirmed.
  Future<bool> signOut() {
    final current = _tokens;
    final remembered = _remembered;
    if (current == null) return Future.value(true);
    final pending = _PendingSignOut(_generation, current);
    _pendingSignOut = pending;
    final generation = ++_generation;
    _tokens = null;
    _remembered = false;
    return _sessionQueue.run(() async {
      _pendingSignOut = null;
      Future<bool> end(String? key) async {
        try {
          final latest = key == null
              ? pending.tokens
              : await _read(key, current.registration) ?? pending.tokens;
          return await _revoke(latest);
        } on AppError {
          return false;
        } finally {
          if (key != null) await _delete(key);
          if (generation == _generation) _tokens = null;
        }
      }

      return remembered ? _locked(current.registration, end) : end(null);
    });
  }
}

class _PendingSignOut {
  _PendingSignOut(this.generation, this.tokens);
  final int generation;
  ChatGptTokens tokens;
}

class _OAuthReply {
  const _OAuthReply(this.status, this.body);
  final int status;
  final Map<String, dynamic> body;
}

// All sending destinations are fixed by the protocol. Discovery may supply
// only a same-origin HTTPS revocation endpoint and redirects are never followed.
Future<_OAuthReply> _request(Uri uri, {Map<String, String>? form}) async {
  if (uri.origin != 'https://auth.openai.com' ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const AppError(AppErrorCode.credentialScopeChanged);
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  Future<_OAuthReply> run() async {
    await configureChatGptHttpClient(client, uri);
    final req = await client.openUrl(form == null ? 'GET' : 'POST', uri);
    req.followRedirects = false;
    if (form != null) {
      writeChatGptForm(req, form);
    }
    final response = await req.close();
    if (response.isRedirect) {
      throw const AppError(AppErrorCode.modelRedirectRejected);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 128 * 1024) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      bytes.add(chunk);
    }
    final body = bytes.length == 0
        ? <String, dynamic>{}
        : jsonDecode(utf8.decode(bytes.takeBytes()));
    if (body is! Map<String, dynamic>) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    return _OAuthReply(response.statusCode, body);
  }

  try {
    return await run().timeout(const Duration(seconds: 20));
  } on AppError {
    rethrow;
  } on TimeoutException {
    throw const AppError(AppErrorCode.modelTimeout);
  } catch (_) {
    throw const AppError(AppErrorCode.modelRequestFailed);
  } finally {
    client.close(force: true);
  }
}

Future<ChatGptTokens> _refreshOfficial(ChatGptTokens value) async {
  if (value.refreshToken.isEmpty) {
    throw const AppError(AppErrorCode.modelAuthenticationFailed);
  }
  final response = await _request(
    Uri.https('auth.openai.com', '/api/accounts/oauth/token'),
    form: {
      'grant_type': 'refresh_token',
      'client_id': value.registration.clientId,
      'refresh_token': value.refreshToken,
      'resource': 'https://api.openai.com/v1',
    },
  );
  final data = response.body;
  if (response.status != 200) {
    final error = data['error'];
    final code = error is Map ? error['code'] : error;
    if ({
      'invalid_grant',
      'invalid_refresh_token',
      'token_expired',
      'refresh_token_expired',
      'refresh_token_invalidated',
      'refresh_token_reused',
    }.contains(code)) {
      throw const AppError(AppErrorCode.modelAuthenticationFailed);
    }
    throw const AppError(AppErrorCode.modelRequestFailed);
  }
  final access = data['access_token'],
      refresh = data['refresh_token'],
      lifetime = data['expires_in'];
  final scope = data['scope'];
  if (data['token_type']?.toString().toLowerCase() != 'bearer' ||
      access is! String ||
      access.isEmpty ||
      refresh is! String ||
      refresh.isEmpty ||
      lifetime is! int ||
      lifetime <= 0 ||
      lifetime > 86400 ||
      (scope != null && scope is! String)) {
    throw const AppError(AppErrorCode.modelResponseInvalid);
  }
  return ChatGptTokens(
    registration: value.registration,
    accessToken: access,
    refreshToken: refresh,
    idToken: value.idToken,
    expiresAt: DateTime.now().toUtc().add(Duration(seconds: lifetime)),
    scopes: scope is String ? scope.split(' ').toSet() : value.scopes,
  );
}

Future<bool> _revokeOfficial(ChatGptTokens value) async {
  if (value.refreshToken.isEmpty) return false;
  final metadata = await _request(
    Uri.https('auth.openai.com', '/.well-known/openid-configuration'),
  );
  final endpoint = metadata.body['revocation_endpoint'];
  if (metadata.status != 200 ||
      metadata.body['issuer'] != 'https://auth.openai.com' ||
      endpoint is! String) {
    return false;
  }
  final uri = Uri.tryParse(endpoint);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.scheme != 'https' ||
      uri.hasQuery) {
    return false;
  }
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      final response = await _request(
        uri,
        form: {
          'token': value.refreshToken,
          'token_type_hint': 'refresh_token',
          'client_id': value.registration.clientId,
        },
      );
      if (response.status == 200) return true;
      if (response.status < 500) return false;
    } on AppError catch (error) {
      if (error.code != AppErrorCode.modelTimeout &&
          error.code != AppErrorCode.modelRequestFailed) {
        rethrow;
      }
    }
    if (attempt == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }
  return false;
}
