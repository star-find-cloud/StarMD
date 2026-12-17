import 'dart:convert';

import 'package:git2dart/git2dart.dart';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';

enum RemoteProtocol { http, https, ssh }

/// A validated remote address. HTTP userinfo/query strings are never persisted.
class RemoteAddress {
  const RemoteAddress._(this.url, this.host, this.protocol, this.sshUser);
  final String url;
  final String host;
  final RemoteProtocol protocol;
  final String? sshUser;
  factory RemoteAddress.parse(String input) {
    final url = input.trim();
    if (url.isEmpty || RegExp(r'[\s\x00-\x1f]').hasMatch(url)) {
      throw const AppError(AppErrorCode.invalidRemoteUrl);
    }
    final scp = RegExp(r'^([\w.-]+)@([\w.-]+):([^?\#]+)$').firstMatch(url);
    if (scp != null) {
      return RemoteAddress._(
        url,
        scp[2]!.toLowerCase(),
        RemoteProtocol.ssh,
        scp[1],
      );
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.pathSegments.every((segment) => segment.isEmpty) ||
        (uri.hasPort && (uri.port == 0 || uri.port > 65535)) ||
        uri.hasQuery ||
        uri.hasFragment ||
        !['http', 'https', 'ssh'].contains(uri.scheme) ||
        (uri.scheme != 'ssh' && uri.userInfo.isNotEmpty) ||
        uri.userInfo.contains(':')) {
      throw const AppError(AppErrorCode.invalidRemoteUrl);
    }
    return RemoteAddress._(url, uri.host.toLowerCase(), switch (uri.scheme) {
      'http' => RemoteProtocol.http,
      'https' => RemoteProtocol.https,
      _ => RemoteProtocol.ssh,
    }, uri.userInfo.isEmpty ? null : uri.userInfo);
  }
}

/// Operation-scoped credentials only. Never serialize or log this object.
class RemoteAccess {
  const RemoteAccess({
    this.username = '',
    this.password = '',
    this.publicKey = '',
    this.privateKey = '',
    this.passphrase = '',
    this.hostFingerprint = '',
    this.scope,
  });
  final String username;
  final String password;
  final String publicKey;
  final String privateKey;
  final String passphrase;
  final String hostFingerprint;
  final CredentialScope? scope;
  void validate(RemoteAddress address) {
    scope?.authorize(
      CredentialPurpose.git,
      address.url,
      username.isEmpty ? address.sshUser ?? '' : username,
    );
    if (address.protocol == RemoteProtocol.http &&
        (username.isNotEmpty || password.isNotEmpty)) {
      throw const AppError(AppErrorCode.insecureCredentials);
    }
    if (address.protocol == RemoteProtocol.ssh &&
        ((username.isEmpty && address.sshUser == null) ||
            (username.isNotEmpty &&
                address.sshUser != null &&
                username != address.sshUser) ||
            publicKey.isEmpty ||
            privateKey.isEmpty ||
            !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(hostFingerprint))) {
      throw const AppError(AppErrorCode.invalidInput);
    }
  }

  /// Only pass this payload to CredentialVault, never ordinary configuration.
  Map<String, String> get protectedValues => {
    'password': password,
    'publicKey': publicKey,
    'privateKey': privateKey,
    'passphrase': passphrase,
    'hostFingerprint': hostFingerprint,
  };
}

/// Lives entirely within one worker; default TLS validation stays mandatory.
class RemoteCallbacks {
  RemoteCallbacks(
    this.address,
    this.access, {
    this.shouldCancel,
    this.pushUpdateReference,
  });
  final RemoteAddress address;
  final RemoteAccess access;
  final bool Function()? shouldCancel;
  final void Function(String, String)? pushUpdateReference;
  bool verificationRejected = false;
  bool destinationRejected = false;
  bool acceptsHostKey(String host, List<int>? sha256) =>
      host.toLowerCase() == address.host.toLowerCase() &&
      sha256 != null &&
      'SHA256:${base64.encode(sha256).replaceAll('=', '')}' ==
          access.hostFingerprint;
  Callbacks get callbacks => Callbacks(
    allowRedirects: false,
    shouldCancel: shouldCancel,
    pushUpdateReference: pushUpdateReference,
    credentialDestination: (url) {
      try {
        final expected = CredentialScope.canonicalEndpoint(address.url);
        final accepted = CredentialScope.canonicalEndpoint(url) == expected;
        if (!accepted) destinationRejected = true;
        return accepted;
      } catch (_) {
        destinationRejected = true;
        return false;
      }
    },
    credentials: address.protocol == RemoteProtocol.ssh
        ? KeypairFromMemory(
            username: access.username.isEmpty
                ? address.sshUser!
                : access.username,
            pubKey: access.publicKey,
            privateKey: access.privateKey,
            passPhrase: access.passphrase,
          )
        : access.password.isEmpty
        ? null
        : UserPass(username: access.username, password: access.password),
    certificateCheck: (certificate, host, {required valid}) {
      final accepted = address.protocol == RemoteProtocol.ssh
          ? certificate.type == GitCertificateType.hostkeyLibssh2 &&
                acceptsHostKey(host, certificate.hostkey?.sha256)
          : certificate.type == GitCertificateType.x509 &&
                valid &&
                host.toLowerCase() == address.host.toLowerCase();
      if (!accepted) verificationRejected = true;
      return accepted;
    },
  );
}
