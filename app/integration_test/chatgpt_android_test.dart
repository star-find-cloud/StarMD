import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_session.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/ui/models_page.dart';

import '../test/chatgpt_login_test.dart' show checkChatGptPlatformSignature;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('remember and restore a large Android subscription record', (
    tester,
  ) async {
    final identity = ChatGptRegistration(
      issuer: 'https://auth.openai.com',
      subject: 'synthetic',
      clientId: 'integration-test',
      hostId: 'android-test-${DateTime.now().microsecondsSinceEpoch}',
    );
    final session = ChatGptSession();
    final restored = ChatGptSession();
    final token = 'a' * 6000;
    try {
      await session.activate(
        ChatGptTokens(
          registration: identity,
          accessToken: token,
          refreshToken: 'r' * 1000,
          idToken: 'i' * 4000,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          scopes: {'chatgpt.tokens.use.direct'},
        ),
        remember: true,
      );
      expect(await restored.restore(identity), isTrue);
      expect(await restored.accessToken(identity), token);
    } finally {
      await restored.forget(identity);
    }
    expect(await ChatGptSession().restore(identity), isFalse);
  });
  testWidgets('Android quick connect offers the ChatGPT subscription form', (
    tester,
  ) async {
    final registry = ModelRegistry(PreferencesStore(File('unused')));
    addTearDown(registry.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelsPage(registry: registry)),
      ),
    );
    const strings = Strings(false);
    await tester.tap(find.text(strings.get('connect')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text(strings.get('chatGptApi')), findsOneWidget);
    await tester.tap(find.text(strings.get('chatGptSubscription')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text(strings.get('chatGptOpenBrowser')), findsOneWidget);
  });
  testWidgets(
    'Android verifies signed ChatGPT callbacks and rejects tampering',
    (tester) async {
      await checkChatGptPlatformSignature();
    },
  );
}
