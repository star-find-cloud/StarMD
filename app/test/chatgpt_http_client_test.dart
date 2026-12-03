import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/oauth/chatgpt_http_client.dart';

void main() {
  final auth = Uri.https('auth.openai.com', '/.well-known/jwks.json');
  final api = Uri.https('api.openai.com', '/v1/models');
  test(
    'OAuth form uses an exact byte length and preserves escaped values',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      const form = {'code': '一次 + &=', 'grant_type': 'authorization_code'};
      try {
        final received = server.first.then((request) async {
          final length = request.contentLength;
          final body = await utf8.decoder.bind(request).join();
          await request.response.close();
          return (length, body);
        });
        final request = await client.postUrl(
          Uri.http('127.0.0.1:${server.port}', '/'),
        );
        writeChatGptForm(request, form);
        await (await request.close()).drain<void>();
        final (length, body) = await received;
        expect(length, utf8.encode(body).length);
        expect(Uri.splitQueryString(body), form);
      } finally {
        client.close(force: true);
        await server.close(force: true);
      }
    },
  );
  test('manual HTTPS proxy only applies to official subscription origins', () {
    final route = chatGptWindowsProxyResolver(
      'http=a:100;https=127.0.0.1:81',
      '<local>',
      {},
    )!;
    expect(route(auth), 'PROXY 127.0.0.1:81');
    expect(route(api), 'PROXY 127.0.0.1:81');
    expect(route(Uri.https('example.com', '/')), 'DIRECT');
    expect(route(Uri.parse('https://api.openai.com:444/v1')), 'DIRECT');
    expect(route(Uri.http('api.openai.com', '/')), 'DIRECT');
  });
  test('SDK overrides and Windows exclusions are honored', () {
    expect(
      chatGptWindowsProxyResolver('proxy', '*.openai.com', {})!(api),
      'DIRECT',
    );
    expect(
      chatGptWindowsProxyResolver('proxy', '<local>;auth.openai.com:443', {})!(
        api,
      ),
      'PROXY proxy:80',
    );
    expect(
      chatGptWindowsProxyResolver('proxy', '', {
        'NO_PROXY': 'auth.openai.com',
      })!(auth),
      'DIRECT',
    );
    expect(
      chatGptWindowsProxyResolver('proxy', '', {'HTTPS_PROXY': 'p:99'})!(auth),
      'PROXY p:99',
    );
  });
  test('unsupported proxy syntax never becomes a CONNECT destination', () {
    for (final value in [
      'socks=p:1',
      'http=p:2',
      'https://p:32',
      'user:pw@server',
      'proxy:99999',
      'proxy:0',
      'proxy/path',
    ]) {
      expect(chatGptWindowsProxyResolver(value, '', {}), isNull, reason: value);
    }
  });
  test(
    'configured client retrieves published issuer keys without credentials',
    () async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        await configureChatGptHttpClient(client, auth);
        final request = await client.getUrl(auth);
        request.followRedirects = false;
        final response = await request.close();
        expect(response.statusCode, 200);
        final reply =
            jsonDecode(await utf8.decoder.bind(response).join()) as Map;
        expect(
          reply['keys'],
          isA<List>().having((keys) => keys.isNotEmpty, 'has keys', true),
        );
      } finally {
        client.close(force: true);
      }
    },
    skip: Platform.environment['STARMD_PROBE_PUBLIC_JWKS'] != '1',
  );
}
