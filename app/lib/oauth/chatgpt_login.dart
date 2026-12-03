import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import 'chatgpt_identity.dart';
import 'chatgpt_http_client.dart';
import 'chatgpt_types.dart';

const _issuer = 'https://auth.openai.com';
const _resource = 'https://api.openai.com/v1';
const _dynamicId = 'dynamic_agent_client';
const _callbackInvalid = AppError(AppErrorCode.chatGptCallbackInvalid);
const _exchangeFailed = AppError(AppErrorCode.chatGptExchangeFailed);

/// A test transport receives only the fixed issuer URLs used by this flow.
typedef ChatGptLoginRequest = Future<Map<String, dynamic>> Function(
  Uri uri,
  Map<String, String>? form,
);

class ChatGptLogin {
  ChatGptLogin({this.timeout = const Duration(minutes: 5), this._request});
  final Duration timeout;
  final ChatGptLoginRequest? _request;
  _Attempt? _pending;

  void cancel() =>
      _pending?.stop(const AppError(AppErrorCode.operationCancelled));

  Future<ChatGptTokens> signIn({
    required String hostId,
    ChatGptRegistration? registration,
    String? idTokenHint,
    required Future<void> Function(Uri) openBrowser,
  }) async {
    if (_pending != null) throw const AppError(AppErrorCode.repositoryBusy);
    if (hostId.isEmpty ||
        (registration != null &&
            (registration.hostId != hostId ||
                registration.issuer != _issuer ||
                registration.clientId.isEmpty ||
                registration.clientId == _dynamicId))) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    final attempt = _Attempt();
    _pending = attempt;
    final timer = Timer(
      timeout,
      () => attempt.stop(const AppError(AppErrorCode.modelTimeout)),
    );
    try {
      return await Future.any([
        attempt.cancelled.future.then<ChatGptTokens>((error) => throw error),
        _authorize(attempt, hostId, registration, idTokenHint, openBrowser),
      ]);
    } on AppError {
      rethrow;
    } catch (_) {
      throw const AppError(AppErrorCode.chatGptSignInFailed);
    } finally {
      timer.cancel();
      attempt.close();
      _pending = null;
    }
  }

  Future<ChatGptTokens> _authorize(
    _Attempt attempt,
    String hostId,
    ChatGptRegistration? registration,
    String? idTokenHint,
    Future<void> Function(Uri) openBrowser,
  ) async {
    var clientId = registration?.clientId ?? _dynamicId;
    // A consumed/expired code gets one fresh interactive attempt, reusing
    // the client issued for this registration and new PKCE/state/nonce.
    for (var round = 0; round < 2; round++) {
      final HttpServer server;
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      } on SocketException {
        throw const AppError(AppErrorCode.chatGptListenerFailed);
      }
      if (attempt.closed) {
        await server.close(force: true);
        throw const AppError(AppErrorCode.operationCancelled);
      }
      attempt.listener = server;
      final redirect = Uri.http('127.0.0.1:${server.port}', '/auth/callback');
      final state = _random(), nonce = _random(), verifier = _random();
      final callback = Completer<Map<String, String>>();
      var callbackClaimed = false;
      server.listen(
        (request) async {
          final response = request.response;
          try {
            response.headers.set('Cache-Control', 'no-store');
            response.headers.set('Referrer-Policy', 'no-referrer');
            response.persistentConnection = false;
            if (request.method != 'GET' ||
                request.uri.path != redirect.path ||
                request.headers.value('host') != redirect.authority ||
                callbackClaimed) {
              response.statusCode = 404;
              await response.close();
              return;
            }
            callbackClaimed = true;
            final fields = request.uri.queryParametersAll;
            final valid =
                fields.values.every((v) => v.length == 1) &&
                fields['state']?.single == state;
            final language = request.headers['accept-language']?.firstOrNull
                ?.split(RegExp('[,;]'))
                .first
                .trim()
                .toLowerCase();
            final strings = Strings(
              language == 'zh' || (language?.startsWith('zh-') ?? false),
            );
            response.headers.contentType = ContentType(
              'text',
              'plain',
              charset: 'utf-8',
            );
            response.statusCode = valid ? 200 : 400;
            response.write(
              strings.get(
                valid ? 'chatGptCallbackReceived' : 'chatGptCallbackRejected',
              ),
            );
            await response.close();
            if (!callback.isCompleted) {
              if (valid) {
                callback.complete(request.uri.queryParameters);
              } else {
                callback.completeError(_callbackInvalid);
              }
            }
          } catch (_) {
            if (!callback.isCompleted) callback.completeError(_callbackInvalid);
          }
        },
        onError: (Object _) {
          if (!callback.isCompleted) {
            callback.completeError(
              const AppError(AppErrorCode.chatGptListenerFailed),
            );
          }
        },
        onDone: () {
          if (!callback.isCompleted) {
            callback.completeError(
              const AppError(AppErrorCode.operationCancelled),
            );
          }
        },
      );
      final url = Uri.parse('$_issuer/api/accounts/authorize').replace(
        queryParameters: {
          'client_id': clientId,
          'ext_agent_host_id': hostId,
          if (clientId == _dynamicId) 'agent_name_hint': 'StarMD',
          if (registration != null &&
              idTokenHint != null &&
              idTokenHint.isNotEmpty)
            'id_token_hint': idTokenHint,
          'response_type': 'code',
          'redirect_uri': redirect.toString(),
          'scope': 'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct',
          'resource': _resource,
          'state': state,
          'nonce': nonce,
          'code_challenge_method': 'S256',
          'code_challenge': base64Url
              .encode(sha256.convert(ascii.encode(verifier)).bytes)
              .replaceAll('=', ''),
        },
      );
      final values =
          (await Future.wait<Object?>([
                callback.future,
                Future.sync(() => openBrowser(url)).catchError((Object _) {
                  throw const AppError(AppErrorCode.chatGptBrowserFailed);
                }),
              ], eagerError: true)).first
              as Map<String, String>;
      await server.close(force: true);
      attempt.listener = null;
      attempt.check();
      if (values.containsKey('error')) {
        if (values['error'] == 'access_denied') {
          throw const AppError(AppErrorCode.operationCancelled);
        }
        throw _callbackInvalid;
      }
      final issued = values['client_id'] ?? clientId;
      if (issued.isEmpty ||
          issued == _dynamicId ||
          (clientId != _dynamicId && issued != clientId) ||
          (values['code'] ?? '').isEmpty) {
        throw _callbackInvalid;
      }
      clientId = issued;
      final send = _request ?? attempt.request;
      final Map<String, dynamic> token;
      try {
        token = await send(Uri.parse('$_issuer/api/accounts/oauth/token'), {
          'grant_type': 'authorization_code',
          'client_id': issued,
          'code': values['code']!,
          'code_verifier': verifier,
          'redirect_uri': redirect.toString(),
          'resource': _resource,
        }).timeout(const Duration(seconds: 30));
      } on ChatGptProxyResolutionException {
        throw const AppError(AppErrorCode.chatGptExchangeProxyFailed);
      } on TlsException {
        throw const AppError(AppErrorCode.chatGptExchangeTlsFailed);
      } on IOException {
        throw const AppError(AppErrorCode.chatGptExchangeNetworkFailed);
      } on TimeoutException {
        throw const AppError(AppErrorCode.chatGptExchangeTimedOut);
      } catch (_) {
        throw _exchangeFailed;
      }
      attempt.check();
      if (token['error'] == 'invalid_grant' && round == 0) continue;
      if (token.containsKey('error')) throw _exchangeFailed;
      final granted = token['scope'];
      final scopes = (granted is String ? granted : '')
          .split(' ')
          .where((s) => s.isNotEmpty)
          .toSet();
      if (!scopes.contains('chatgpt.tokens.use.direct')) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      String field(String name) {
        final value = token[name];
        if (value is! String || value.isEmpty) throw _exchangeFailed;
        return value;
      }

      if (field('token_type').toLowerCase() != 'bearer' ||
          token['expires_in'] is! int ||
          (token['expires_in'] as int) <= 0) {
        throw _exchangeFailed;
      }
      final idToken = field('id_token');
      final accessToken = field('access_token');
      final refreshToken = field('refresh_token');
      final List<dynamic> keys;
      try {
        final jwks = await send(
          Uri.parse('$_issuer/.well-known/jwks.json'),
          null,
        );
        keys = jwks['keys'] as List<dynamic>;
      } catch (_) {
        throw const AppError(AppErrorCode.chatGptKeysFailed);
      }
      attempt.check();
      final now = DateTime.now().toUtc();
      final String subject;
      try {
        subject = await validateChatGptIdentity(
          idToken,
          keys,
          issued,
          nonce,
          now,
        );
      } catch (_) {
        throw const AppError(AppErrorCode.chatGptIdentityInvalid);
      }
      attempt.check();
      if (registration != null && registration.subject != subject) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      return ChatGptTokens(
        registration: ChatGptRegistration(
          issuer: _issuer,
          subject: subject,
          clientId: issued,
          hostId: hostId,
        ),
        accessToken: accessToken,
        refreshToken: refreshToken,
        idToken: idToken,
        expiresAt: now.add(Duration(seconds: token['expires_in'] as int)),
        scopes: scopes,
      );
    }
    throw _exchangeFailed;
  }

  String _random() {
    final random = Random.secure();
    return base64Url
        .encode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }
}

class _Attempt {
  final cancelled = Completer<AppError>();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  HttpServer? listener;
  bool closed = false;

  void stop(AppError error) {
    if (!cancelled.isCompleted) cancelled.complete(error);
    close();
  }

  void close() {
    if (closed) return;
    closed = true;
    client.close(force: true);
    unawaited(listener?.close(force: true));
  }

  void check() {
    if (closed) throw const AppError(AppErrorCode.operationCancelled);
  }

  Future<Map<String, dynamic>> request(
    Uri uri,
    Map<String, String>? form,
  ) async {
    await configureChatGptHttpClient(client, uri);
    check();
    final req = await client.openUrl(form == null ? 'GET' : 'POST', uri);
    req.followRedirects = false;
    if (form != null) {
      writeChatGptForm(req, form);
    }
    final res = await req.close();
    if (res.statusCode != 200 && !(form != null && res.statusCode == 400)) {
      throw const FormatException();
    }
    final bytes = <int>[];
    await for (final chunk in res) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (res.statusCode != 200 && data['error'] != 'invalid_grant') {
      throw const FormatException();
    }
    return data;
  }
}
