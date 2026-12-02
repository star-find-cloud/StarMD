import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_login.dart';
import 'package:starmd/oauth/chatgpt_session.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/ui/models_page.dart';

class _Login extends ChatGptLogin {
  int registrations = 0;
  @override
  Future<ChatGptTokens> signIn({
    required String hostId,
    ChatGptRegistration? registration,
    String? idTokenHint,
    required Future<void> Function(Uri) openBrowser,
  }) async {
    final identity =
        registration ??
        ChatGptRegistration(
          issuer: 'https://auth.openai.com',
          subject: 'same-subject',
          clientId: 'test-client-${++registrations}',
          hostId: hostId,
        );
    return ChatGptTokens(
      registration: identity,
      accessToken: 'synthetic-access-${identity.clientId}',
      refreshToken: 'synthetic-refresh',
      idToken: 'synthetic-id',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      scopes: {'chatgpt.tokens.use.direct'},
    );
  }
}

class _Catalog extends ModelCatalogClient {
  List<CatalogModel>? entries;
  @override
  Future<List<CatalogModel>> fetch(ModelConfig model, String key) async {
    expect(key, 'synthetic-access-${model.registration!.clientId}');
    return entries ??
        [
          CatalogModel(
            'visible-${model.registration!.clientId}',
            'Visible model',
          ),
        ];
  }
}

void main() {
  test(
    'subscription effort follows the refreshed catalog for the chosen model',
    () async {
      final temp = await Directory.systemTemp.createTemp('starmd-oauth-effort');
      addTearDown(() => temp.delete(recursive: true));
      final catalog = _Catalog()
        ..entries = const [
          CatalogModel(
            'first',
            'First',
            levels: ['low', 'ultra'],
            defaultLevel: 'low',
          ),
          CatalogModel('gpt-6-luna', 'Second'),
        ];
      final models = ModelRegistry(
        PreferencesStore(File('${temp.path}/prefs.json')),
        login: _Login(),
        catalogClient: catalog,
      );
      addTearDown(models.dispose);
      await models.load();
      await models.signInChatGpt(remember: false, openBrowser: (_) async {});
      final first = models.availableModels.first;
      final second = models.availableModels.last;
      expect(models.metadata(second).levels, isEmpty);
      expect(models.supportsEffort(second, 'future-effort'), isTrue);
      await models.rememberEffort(first, 'ultra');
      catalog.entries = const [
        CatalogModel('first', 'First', levels: ['low']),
      ];
      await models.refreshCatalog(first);
      expect(
        models.supportsEffort(first, models.value.efforts[first.fingerprint]),
        isFalse,
      );
      await expectLater(
        models.rememberEffort(first, 'ultra'),
        throwsA(isA<AppError>()),
      );
      expect(models.supportsEffort(first, null), isTrue);
      expect(models.supportsEffort(first, 'low'), isTrue);
    },
  );

  test('registrations stay separate across switching and restart; API key preset remains available', () async {
    final temp = await Directory.systemTemp.createTemp('starmd-oauth-registry');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/prefs.json');
    final registry = ModelRegistry(
      PreferencesStore(file),
      login: _Login(),
      catalogClient: _Catalog(),
      subscription: ChatGptSession(revoke: (_) async => true),
    );
    addTearDown(registry.dispose);
    await registry.load();
    Future<void> connect() =>
        registry.signInChatGpt(remember: false, openBrowser: (_) async {});
    await connect();
    final first = registry.availableModels.single;
    final epoch = registry.authorizationEpoch(first.id);
    await connect();
    final second = registry.availableModels.single;
    expect(second.registration!.hostId, first.registration!.hostId);
    expect(second.registration!.clientId, isNot(first.registration!.clientId));
    expect(registry.authorizationEpoch(first.id), isNot(epoch));
    expect(registry.resolve(first), isNull);
    expect(registry.isAuthorized(first), isFalse);
    expect(registry.isAuthorized(second), isTrue);
    await registry.addPreset(ModelProvider.openai);
    expect(
      registry.value.models.where((m) => !m.chatGptSubscription),
      hasLength(1),
    );
    expect(await registry.signOutChatGpt(second), isTrue);
    expect(registry.resolve(second), isNull);
    expect(await file.readAsString(), isNot(contains('synthetic-')));
    final restarted = ModelRegistry(PreferencesStore(file));
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.value.chatGptHostId, first.registration!.hostId);
    expect(
      restarted.value.models.map((m) => m.registration),
      containsAll([first.registration, second.registration]),
    );
    expect(restarted.isAuthorized(second), isFalse);
  });

  testWidgets(
    'model settings offers separate ChatGPT browser and API key entry points',
    (tester) async {
      final registry = ModelRegistry(PreferencesStore(File('unused')));
      addTearDown(registry.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ModelsPage(registry: registry)),
        ),
      );
      expect(find.text('Continue with ChatGPT'), findsNothing);
      await tester.tap(find.text('Connect provider'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('ChatGPT API'), findsOneWidget);
      expect(find.text('ChatGPT subscription'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('ChatGPT subscription'), findsNothing);
    },
    skip: !Platform.isWindows,
  );
}
