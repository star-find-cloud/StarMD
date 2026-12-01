import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/errors/app_error.dart';
import 'remote_access.dart';
import 'remote_cancellation.dart';

/// A per-operation loopback bridge keeps HTTP authorization in Dart's request
/// boundary. Native Git receives no HTTP secret and cannot follow an upstream
/// redirect. Pack bodies stream unchanged; no user content is logged or saved.
class GitHttpTransport {
  GitHttpTransport._(
    this.address,
    this.access,
    this._server,
    this._client,
    this._capability,
    this.cancelPath,
  );
  final RemoteAddress address;
  final RemoteAccess access;
  final HttpServer _server;
  final HttpClient _client;
  final String _capability;
  final String? cancelPath;
  AppError? failure;
  String get localUrl =>
      'http://127.0.0.1:${_server.port}/$_capability/repository.git';

  static Future<GitHttpTransport?> open(
    RemoteAddress address,
    RemoteAccess access, {
    HttpClient Function()? clientFactory,
    String? cancelPath,
  }) async {
    access.validate(address);
    if (address.protocol == RemoteProtocol.ssh) return null;
    final client = (clientFactory ?? HttpClient.new)()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final random = Random.secure();
      final capability = List.generate(
        24,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final bridge = GitHttpTransport._(
        address,
        access,
        server,
        client,
        capability,
        cancelPath,
      );
      server.listen(
        bridge._handle,
        onError: (Object _) {
          bridge.failure ??= const AppError(AppErrorCode.remoteFailed);
        },
      );
      return bridge;
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  Future<void> _handle(HttpRequest incoming) async {
    HttpClientRequest? outgoing;
    try {
      checkRemoteCancellation(cancelPath);
      final prefix = '/$_capability/repository.git/';
      final path = incoming.uri.path;
      final suffix = path.startsWith(prefix)
          ? path.substring(prefix.length)
          : '';
      final query = incoming.uri.query;
      final valid =
          (incoming.method == 'GET' &&
              suffix == 'info/refs' &&
              [
                'service=git-upload-pack',
                'service=git-receive-pack',
              ].contains(query)) ||
          (incoming.method == 'POST' &&
              ['git-upload-pack', 'git-receive-pack'].contains(suffix) &&
              query.isEmpty);
      if (!valid) {
        incoming.response.statusCode = HttpStatus.notFound;
        await incoming.response.close();
        return;
      }
      final base = Uri.parse(address.url);
      final destination = base.replace(
        path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$suffix',
        query: query.isEmpty ? null : query,
      );
      outgoing = await _client.openUrl(incoming.method, destination);
      outgoing.followRedirects = false;
      for (final header in ['content-type', 'accept', 'git-protocol']) {
        final value = incoming.headers.value(header);
        if (value != null) outgoing.headers.set(header, value);
      }
      if (access.password.isNotEmpty) {
        // address.validate already rejects plaintext HTTP credentials.
        outgoing.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64.encode(utf8.encode('${access.username}:${access.password}'))}',
        );
      }
      await outgoing.addStream(incoming.timeout(const Duration(seconds: 30)));
      final response = await outgoing.close().timeout(
        const Duration(seconds: 30),
      );
      checkRemoteCancellation(cancelPath);
      if (response.isRedirect ||
          [301, 302, 303, 307, 308].contains(response.statusCode)) {
        throw const AppError(AppErrorCode.remoteRedirectRejected);
      }
      if (response.statusCode == HttpStatus.unauthorized) {
        throw const AppError(AppErrorCode.remoteAuthenticationFailed);
      }
      if (response.statusCode != HttpStatus.ok) {
        throw const AppError(AppErrorCode.remoteFailed);
      }
      incoming.response.statusCode = response.statusCode;
      if (response.headers.contentType != null) {
        incoming.response.headers.contentType = response.headers.contentType;
      }
      await incoming.response.addStream(
        response.timeout(const Duration(seconds: 30)).map((bytes) {
          checkRemoteCancellation(cancelPath);
          return bytes;
        }),
      );
      await incoming.response.close();
    } catch (error) {
      outgoing?.abort();
      failure ??= error is AppError
          ? error
          : error is HandshakeException
          ? const AppError(AppErrorCode.serverVerificationFailed)
          : const AppError(AppErrorCode.remoteFailed);
      try {
        incoming.response.statusCode = HttpStatus.badGateway;
        await incoming.response.close();
      } catch (_) {
        /* Connection already closed. */
      }
    }
  }

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }
}
