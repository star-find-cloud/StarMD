import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/oauth/chatgpt_http_client.dart';

/// Live connectivity checks. No account, callback code or bearer token is used.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android retrieves the issuer signing keys via its system route',
    (_) async {
      final uri = Uri.https('auth.openai.com', '/.well-known/jwks.json');
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 12);
      try {
        await configureChatGptHttpClient(client, uri);
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        final response = await request.close().timeout(
          const Duration(seconds: 15),
        );
        expect(response.statusCode, 200);
        final body =
            jsonDecode(await utf8.decoder.bind(response).join()) as Map;
        expect(body['keys'], isNotEmpty);
      } finally {
        client.close(force: true);
      }
    },
  );
  testWidgets('Android token endpoint rejects a synthetic authorization form', (
    _,
  ) async {
    final uri = Uri.https('auth.openai.com', '/api/accounts/oauth/token');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      await configureChatGptHttpClient(client, uri);
      final request = await client.postUrl(uri);
      request.followRedirects = false;
      const form = {
        'grant_type': 'authorization_code',
        'client_id': 'starmd-synthetic-probe',
        'code': 'invalid-synthetic-code',
        'code_verifier':
            'synthetic-verifier-for-network-connectivity-check-only',
        'redirect_uri': 'http://127.0.0.1:1/auth/callback',
        'resource': 'https://api.openai.com/v1',
      };
      writeChatGptForm(request, form);
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      expect(response.statusCode, isIn([400, 401, 422]));
      await response.drain<void>();
    } finally {
      client.close(force: true);
    }
  });
}
