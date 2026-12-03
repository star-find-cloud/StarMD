import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/oauth/chatgpt_http_client.dart';
import 'package:starmd/oauth/chatgpt_login.dart';
import 'package:starmd/oauth/chatgpt_types.dart';

// Disposable synthetic signing key. This fixture has no service/account access.
const _n =
    'q+UaVqv6hqMHHiq5GQ0DP5/33XJH1ikO9DO6o1g4V9vsgWhHXfOrpnXXNbkiAlrLW/AKzPV6QX52GLbJuq3WZ1n6X4mpWKGSKpCpA2WHJ9YQmwO5siD2fBrRlL0hlaIDDx7m6qA88nANOR0j+x+LDK0APqSUwDCDc7aHUYF7HN5PjMIdSveh0YqlpS/cGElLrCVDQKZipIqpMElqeC43B5HAYypBTs6Ho/macc1G68ScBRGsocXZ9SQNUhUgtAk2GFzRcVaRL3m5l6b4Tm+DxLUsw2i9A7ozAGwEGUQ0MRqtu3FQP81I6C646eD+GSJIGaT/GX2c62DqMJZAEHoMbQ==';
const _d =
    'lrvPLeOfS4MYUcbLC4GSsK9ZTnHRNqZIe7IE3woUVk7/BLdppaRwiAbb0jtm7EOsAhHrlrFIJLh9XMyk9zNLSNPpLu/rdVIxd2vlGZplO3SGmThaFS68ljV6RQDYu3sXTaIege5Do6DIp6W7EJInf9UQ2t29pw6jpsuPu9RcHgIPL5a8OdulZx73GtFvRcxefGEj7Z+th0sjr2PSDp06Jvg6hiZ7NQ/NQE7Vws3wnGzRCOYKZBECk3GlsDIrDRrkAYuEnijBGJBT9Kfss4tgiBjaURWGyU8YwbI+KwL6QbPV/Qrpdkz4u0n15//lMvTDwWReb+K0RjNUGTBynd3rLQ==';
const _host = 'urn:uuid:synthetic';
const _issuer = 'https://auth.openai.com';
String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
BigInt _integer(String key) =>
    BigInt.parse(_hex(base64.decode(key)), radix: 16);
String _sign(Map<String, Object?> claims, {bool corrupt = false}) {
  final header = _encode(
    utf8.encode(jsonEncode({'alg': 'RS256', 'kid': 'synthetic'})),
  );
  final data = '$header.${_encode(utf8.encode(jsonEncode(claims)))}';
  // RFC 8017 EMSA-PKCS1-v1_5 fixture generation (verification uses Windows CNG).
  final digest =
      '3031300d060960864801650304020105000420${_hex(sha256.convert(ascii.encode(data)).bytes)}';
  final padded = '0001${'ff' * (256 - 3 - digest.length ~/ 2)}00$digest';
  final number = BigInt.parse(
    padded,
    radix: 16,
  ).modPow(_integer(_d), _integer(_n));
  final hex = number.toRadixString(16).padLeft(512, '0');
  final signature = [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  if (corrupt) signature[5] ^= 1;
  return '$data.${_encode(signature)}';
}

class _Fixture {
  String? error, scope, forcedClient, invalidClaim;
  bool corrupt = false, wrongState = false, invalidGrantOnce = false;
  bool chineseBrowser = false;
  late Uri authorize;
  int exchanges = 0;
  final states = <String>[];

  Future<void> browser(Uri url) async {
    authorize = url;
    final query = url.queryParameters;
    expect(url.origin + url.path, '$_issuer/api/accounts/authorize');
    expect(query['ext_agent_host_id'], _host);
    expect(query['code_challenge_method'], 'S256');
    expect(query['resource'], 'https://api.openai.com/v1');
    expect(
      query.containsKey('agent_name_hint'),
      query['client_id'] == 'dynamic_agent_client',
    );
    expect(states, isNot(contains(query['state'])));
    states.add(query['state']!);
    final redirect = Uri.parse(query['redirect_uri']!);
    expect(redirect.host, '127.0.0.1');
    expect(redirect.path, '/auth/callback');
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(
        redirect.replace(
          queryParameters: {
            'state': wrongState ? 'other' : query['state']!,
            'error': ?error,
            if (error == null) 'code': 'synthetic-code',
            if (query['client_id'] == 'dynamic_agent_client' ||
                forcedClient != null)
              'client_id': forcedClient ?? 'synthetic-client',
          },
        ),
      );
      if (chineseBrowser) {
        request.headers.set('Accept-Language', 'zh-CN, en;q=0.8');
      }
      final response = await request.close();
      expect(response.statusCode, wrongState ? 400 : 200);
      expect(
        await utf8.decoder.bind(response).join(),
        chineseBrowser
            ? 'StarMD 已收到登录回调。请返回 StarMD 查看授权结果。'
            : wrongState
            ? 'Invalid sign-in callback. Return to StarMD.'
            : 'Callback received. Return to StarMD.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> request(
    Uri uri,
    Map<String, String>? form,
  ) async {
    if (form == null) {
      expect(uri.toString(), '$_issuer/.well-known/jwks.json');
      return {
        'keys': [
          {
            'kty': 'RSA',
            'kid': 'synthetic',
            'use': 'sig',
            'alg': 'RS256',
            'n': _encode(base64.decode(_n)),
            'e': 'AQAB',
          },
        ],
      };
    }
    exchanges++;
    final q = authorize.queryParameters;
    expect(uri.toString(), '$_issuer/api/accounts/oauth/token');
    expect(form['redirect_uri'], q['redirect_uri']);
    expect(form['client_id'], 'synthetic-client');
    expect(form['code'], 'synthetic-code');
    expect(
      _encode(sha256.convert(ascii.encode(form['code_verifier']!)).bytes),
      q['code_challenge'],
    );
    if (invalidGrantOnce && exchanges == 1) return {'error': 'invalid_grant'};
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return {
      'scope': scope ?? 'openid chatgpt.tokens.use.direct',
      'id_token': _sign({
        'iss': _issuer,
        'sub': 'account-a',
        'aud': 'synthetic-client',
        'exp': now + 100,
        'iat': now,
        'nonce': q['nonce'],
        ?invalidClaim: invalidClaim == 'exp' ? now - 10 : 'other',
      }, corrupt: corrupt),
      'token_type': 'Bearer',
      'expires_in': 300,
      'access_token': 'synthetic-access',
      'refresh_token': 'synthetic-refresh',
    };
  }

  Future<ChatGptTokens> signIn([ChatGptRegistration? registration]) =>
      ChatGptLogin(request: request).signIn(
        hostId: _host,
        registration: registration,
        idTokenHint: registration == null ? null : 'synthetic-hint',
        openBrowser: browser,
      );
}

Matcher _error(AppErrorCode code) =>
    throwsA(isA<AppError>().having((e) => e.code, 'code', code));

/// Exercises the platform verifier through the real loopback callback.
Future<void> checkChatGptPlatformSignature() async {
  final fixture = _Fixture();
  expect((await fixture.signIn()).registration.subject, 'account-a');
  fixture.corrupt = true;
  await expectLater(
    fixture.signIn(),
    _error(AppErrorCode.chatGptIdentityInvalid),
  );
}

void main() {
  test(
    'loopback PKCE, verified signature, returning account and listener cleanup',
    () async {
      final fixture = _Fixture();
      final tokens = await fixture.signIn();
      expect(tokens.registration.subject, 'account-a');
      expect(tokens.registration.clientId, 'synthetic-client');
      final redirect = Uri.parse(
        fixture.authorize.queryParameters['redirect_uri']!,
      );
      await expectLater(
        Socket.connect(redirect.host, redirect.port),
        throwsA(isA<SocketException>()),
      );
      fixture.chineseBrowser = true;
      expect(
        (await fixture.signIn(tokens.registration)).registration,
        tokens.registration,
      );
      expect(
        fixture.authorize.queryParameters['id_token_hint'],
        'synthetic-hint',
      );
    },
  );
  test(
    'invalid grant retries with the just-issued client and fresh state',
    () async {
      final fixture = _Fixture()..invalidGrantOnce = true;
      await fixture.signIn();
      expect(fixture.exchanges, 2);
      expect(
        fixture.authorize.queryParameters['client_id'],
        'synthetic-client',
      );
    },
  );
  test('denied or mismatched state never reaches token exchange', () async {
    final fixture = _Fixture()..error = 'access_denied';
    await expectLater(
      fixture.signIn(),
      _error(AppErrorCode.operationCancelled),
    );
    fixture.wrongState = true;
    await expectLater(
      fixture.signIn(),
      _error(AppErrorCode.chatGptCallbackInvalid),
    );
    expect(fixture.exchanges, 0);
  });
  test('grant, signature, issuer, nonce, expiry, audience, returning subject and client validated', () async {
    final fixture = _Fixture()..scope = 'openid';
    await expectLater(
      fixture.signIn(),
      _error(AppErrorCode.credentialScopeChanged),
    );
    fixture.scope = null;
    fixture.corrupt = true;
    await expectLater(
      fixture.signIn(),
      _error(AppErrorCode.chatGptIdentityInvalid),
    );
    fixture.corrupt = false;
    for (final claim in ['iss', 'exp', 'nonce', 'aud']) {
      fixture.invalidClaim = claim;
      await expectLater(
        fixture.signIn(),
        _error(AppErrorCode.chatGptIdentityInvalid),
      );
    }
    fixture.invalidClaim = null;
    const other = ChatGptRegistration(
      issuer: _issuer,
      subject: 'other',
      clientId: 'synthetic-client',
      hostId: _host,
    );
    await expectLater(
      fixture.signIn(other),
      _error(AppErrorCode.credentialScopeChanged),
    );
    fixture.forcedClient = 'other-client';
    await expectLater(
      fixture.signIn(other),
      _error(AppErrorCode.chatGptCallbackInvalid),
    );
  });
  test(
    'callback receipt survives detached browser launch and exchange failure',
    () async {
      final fixture = _Fixture();
      late Future<void> browserReceipt;
      final login = ChatGptLogin(
        request: (_, _) async => {'error': 'synthetic-denial'},
      );
      await expectLater(
        login.signIn(
          hostId: _host,
          openBrowser: (url) async {
            browserReceipt = fixture.browser(url);
          },
        ),
        _error(AppErrorCode.chatGptExchangeFailed),
      );
      await browserReceipt;
    },
  );
  test('launch, exchange connectivity and key lookup have separate sanitized errors', () async {
    final fixture = _Fixture();
    await expectLater(
      ChatGptLogin().signIn(
        hostId: _host,
        openBrowser: (_) async {
          throw const ProcessException('synthetic-browser', []);
        },
      ),
      _error(AppErrorCode.chatGptBrowserFailed),
    );
    for (final (exception, code) in [
      (
        const SocketException('synthetic-only'),
        AppErrorCode.chatGptExchangeNetworkFailed,
      ),
      (
        const ChatGptProxyResolutionException(),
        AppErrorCode.chatGptExchangeProxyFailed,
      ),
      (
        const HandshakeException('synthetic-only'),
        AppErrorCode.chatGptExchangeTlsFailed,
      ),
      (
        TimeoutException('synthetic-only'),
        AppErrorCode.chatGptExchangeTimedOut,
      ),
    ]) {
      await expectLater(
        ChatGptLogin(request: (_, _) async => throw exception)
            .signIn(hostId: _host, openBrowser: fixture.browser),
        _error(code),
      );
    }
    await expectLater(
      ChatGptLogin(
        request: (uri, form) async {
          if (form == null) throw const SocketException('synthetic-only');
          return fixture.request(uri, form);
        },
      ).signIn(hostId: _host, openBrowser: fixture.browser),
      _error(AppErrorCode.chatGptKeysFailed),
    );
  });
  test('timeout and cancellation release listener; service reusable', () async {
    final login = ChatGptLogin(timeout: const Duration(milliseconds: 150));
    late Uri url;
    Future<void> browser(Uri u) async {
      url = u;
    }

    await expectLater(
      login.signIn(hostId: _host, openBrowser: browser),
      _error(AppErrorCode.modelTimeout),
    );
    final ready = Completer<void>();
    final pending = login.signIn(
      hostId: _host,
      openBrowser: (u) async {
        url = u;
        ready.complete();
      },
    );
    await ready.future;
    login.cancel();
    await expectLater(pending, _error(AppErrorCode.operationCancelled));
    final redirect = Uri.parse(url.queryParameters['redirect_uri']!);
    await expectLater(
      Socket.connect(redirect.host, redirect.port),
      throwsA(isA<SocketException>()),
    );
  });
}
