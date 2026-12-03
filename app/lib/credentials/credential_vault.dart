import 'dart:convert';

import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';

/// Explicit wire identifiers keep Git and model secrets in separate namespaces.
enum CredentialPurpose {
  git('git'),
  model('model');

  const CredentialPurpose(this.wire);
  final String wire;
}

class CredentialScope {
  CredentialScope(this.purpose, String endpoint, String account)
    : endpoint = canonicalEndpoint(endpoint),
      account = account.trim() {
    if (this.account.length > 256 ||
        this.endpoint.length > 1024 ||
        RegExp(r'[\x00-\x1f]').hasMatch(this.account)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    if (purpose == CredentialPurpose.model &&
        !this.endpoint.startsWith('https://')) {
      throw const AppError(AppErrorCode.insecureCredentials);
    }
  }
  final CredentialPurpose purpose;
  final String endpoint, account;

  /// Exact path, scheme, port and account are bound, not just the host name.
  String get reference =>
      'v1.${base64Url.encode(utf8.encode(jsonEncode([purpose.wire, endpoint, account]))).replaceAll('=', '')}';

  void authorize(CredentialPurpose use, String destination, String user) {
    if (use != purpose ||
        canonicalEndpoint(destination) != endpoint ||
        user.trim() != account) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
  }

  static String canonicalEndpoint(String input) {
    var value = input.trim();
    final scp = RegExp(r'^([\w.-]+)@([\w.-]+):([^?#]+)$').firstMatch(value);
    if (scp != null) value = 'ssh://${scp[1]}@${scp[2]}/${scp[3]}';
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !['https', 'ssh'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.isEmpty ||
        (uri.scheme != 'ssh' && uri.userInfo.isNotEmpty) ||
        uri.userInfo.contains(':') ||
        RegExp(r'[\s\x00-\x1f]').hasMatch(value)) {
      throw const AppError(AppErrorCode.invalidRemoteUrl);
    }
    return uri.replace(host: uri.host.toLowerCase()).toString();
  }
}

abstract interface class SecureCredentialStore {
  Future<Uint8List?> read(String reference);
  Future<void> write(String reference, Uint8List bytes);
  Future<void> delete(String reference);
}

/// Only this adapter serializes secrets, directly into the OS credential store.
/// No file, app preference, worktree, diagnostic or export receives the payload.
class CredentialVault {
  const CredentialVault([this.store = const WindowsCredentialStore()]);
  final SecureCredentialStore store;

  Future<void> remember(
    CredentialScope scope,
    Map<String, String> values,
  ) async {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({'version': 1, 'scope': scope.reference, 'values': values}),
      ),
    );
    if (bytes.length > 2560) {
      throw const AppError(AppErrorCode.credentialTooLarge);
    }
    await store.write(scope.reference, bytes);
  }

  Future<Map<String, String>?> read(CredentialScope scope) async {
    final bytes = await store.read(scope.reference);
    if (bytes == null) return null;
    try {
      final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (value['version'] != 1 || value['scope'] != scope.reference) {
        throw const FormatException();
      }
      return Map.unmodifiable(Map<String, String>.from(value['values'] as Map));
    } catch (_) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
  }

  Future<void> forget(CredentialScope scope) => store.delete(scope.reference);
}

class WindowsCredentialStore implements SecureCredentialStore {
  const WindowsCredentialStore();
  static const channel = MethodChannel('starmd/credentials');

  static Future<String> androidOAuthLockDirectory() async {
    final path = await _call<String>('oauthLockDirectory', null);
    if (path == null || !path.startsWith('/')) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    return path;
  }

  static Future<T?> _call<T>(
    String method,
    String? reference, [
    Uint8List? value,
  ]) async {
    try {
      return await channel.invokeMethod<T>(method, {
        'key': ?reference,
        'value': ?value,
      });
    } on PlatformException catch (error) {
      throw AppError(
        error.code == 'too_large'
            ? AppErrorCode.credentialTooLarge
            : AppErrorCode.credentialStorageUnavailable,
      );
    } on MissingPluginException {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
  }

  @override
  Future<Uint8List?> read(String reference) =>
      _call<Uint8List>('read', reference);
  @override
  Future<void> write(String reference, Uint8List bytes) async {
    await _call<void>('write', reference, bytes);
  }

  @override
  Future<void> delete(String reference) async {
    await _call<void>('delete', reference);
  }
}
