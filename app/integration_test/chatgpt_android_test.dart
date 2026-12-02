import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/models_page.dart';

import '../test/chatgpt_login_test.dart' show checkChatGptPlatformSignature;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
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
