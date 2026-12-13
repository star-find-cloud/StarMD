import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:starmd/ui/chatgpt_sign_in_dialog.dart';
import 'package:starmd/ui/models_page.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;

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
  int requests = 0;
  List<CatalogModel>? entries;
  @override
  Future<List<CatalogModel>> fetch(ModelConfig model, String key) async {
    requests++;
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

class _MemoryPreferences extends PreferencesStore {
  _MemoryPreferences() : super(File('unused'));
  Preferences _current = Preferences();
  @override
  Future<Preferences> load() async => _current;
  @override
  Future<void> save(Preferences value) async => _current = value;
}

class _UnavailableCredentialStore extends MemoryCredentialStore {
  bool unavailable = false;

  @override
  Future<Uint8List?> read(String reference) async {
    if (unavailable) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    return super.read(reference);
  }
}

class _MemorySubscription extends ChatGptSession {
  final saved = <ChatGptRegistration, ChatGptTokens>{};
  ChatGptTokens? active;
  @override
  ChatGptRegistration? get registration => active?.registration;
  @override
  Future<void> activate(
    ChatGptTokens value, {
    bool remember = false,
    bool clearRemembered = false,
  }) async {
    if (remember) {
      saved[value.registration] = value;
    } else if (clearRemembered) {
      saved.remove(value.registration);
    }
    active = value;
  }

  @override
  Future<bool> hasSavedSession(ChatGptRegistration identity) async =>
      saved.containsKey(identity);

  @override
  Future<bool> restore(ChatGptRegistration identity) async {
    final found = saved[identity];
    if (found == null) return false;
    active = found;
    return true;
  }

  @override
  Future<String> accessToken(ChatGptRegistration identity) async =>
      active!.accessToken;

  @override
  Future<void> deactivate() async => active = null;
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

  test('remembered ChatGPT subscription auto-restores offline on startup including legacy records, and unchecking remember clears it', () async {
    final temp = await Directory.systemTemp.createTemp('starmd-oauth-remember');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/prefs.json');
    final locks = Directory('${temp.path}/locks');
    final secrets = MemoryCredentialStore();
    final login = _Login();
    final catalog = _Catalog();

    ChatGptSession newSession() => ChatGptSession(
      store: secrets,
      lockDirectory: locks,
      revoke: (_) async => true,
    );

    final initial = ModelRegistry(
      PreferencesStore(file),
      login: login,
      catalogClient: catalog,
      subscription: newSession(),
    );
    addTearDown(initial.dispose);
    await initial.load();
    await initial.signInChatGpt(remember: true, openBrowser: (_) async {});
    final first = initial.availableModels.single;
    await initial.signInChatGpt(remember: true, openBrowser: (_) async {});
    final second = initial.availableModels.single;
    await initial.setDefault(second.id);
    expect(catalog.requests, 2);

    // Restart without any network calls during load().
    final startupCatalog = _Catalog();
    final restarted = ModelRegistry(
      PreferencesStore(file),
      login: login,
      catalogClient: startupCatalog,
      subscription: newSession(),
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(startupCatalog.requests, 0);
    expect(restarted.selected!.id, second.id);
    expect(restarted.isAuthorized(restarted.selected!), isTrue);
    expect(restarted.hasSavedCredential(restarted.selected!), isTrue);
    expect(restarted.canLoadSavedCredential(restarted.selected!), isFalse);
    expect(
      restarted.resolve(restarted.selected!)?.model,
      'visible-${second.registration!.clientId}',
    );
    expect(restarted.availableModels.map((m) => m.id), [second.id]);
    final inactiveFirst = restarted.value.models.firstWhere(
      (m) => m.id == first.id,
    );
    expect(restarted.isAuthorized(inactiveFirst), isFalse);
    expect(restarted.hasSavedCredential(inactiveFirst), isTrue);
    expect(restarted.canLoadSavedCredential(inactiveFirst), isTrue);

    final raw = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final records = (raw['models'] as List).cast<Map<String, dynamic>>();
    records
        .singleWhere((model) => model['id'] == second.id)
        .remove('chatGptRemembered');
    await file.writeAsString(jsonEncode(raw));
    final mixed = ModelRegistry(
      PreferencesStore(file),
      catalogClient: startupCatalog,
      subscription: newSession(),
    );
    addTearDown(mixed.dispose);
    await mixed.load();
    expect(mixed.isAuthorized(second), isTrue);
    expect(mixed.resolve(second), isNotNull);
    expect(mixed.availableModels.map((model) => model.id), [second.id]);
    expect(mixed.canLoadSavedCredential(first), isTrue);

    // Legacy accounts can be discovered even when another session is active.
    for (final model in records) {
      model.remove('chatGptRemembered');
    }
    await file.writeAsString(jsonEncode(raw));
    final legacy = ModelRegistry(
      PreferencesStore(file),
      login: login,
      catalogClient: startupCatalog,
      subscription: newSession(),
    );
    addTearDown(legacy.dispose);
    await legacy.load();
    expect(startupCatalog.requests, 0);
    expect(legacy.isAuthorized(legacy.selected!), isTrue);
    expect(legacy.hasSavedCredential(legacy.selected!), isTrue);
    expect(legacy.canLoadSavedCredential(first), isTrue);
    await legacy.restoreChatGpt(first);
    expect(legacy.isAuthorized(first), isTrue);
    expect(legacy.isAuthorized(second), isFalse);
    await legacy.restoreChatGpt(second);

    // Re-authorizing the active registration with remember: false clears disk tokens.
    await legacy.signInChatGpt(
      expected: legacy.selected,
      remember: false,
      openBrowser: (_) async {},
    );
    expect(legacy.isAuthorized(legacy.selected!), isTrue);
    expect(legacy.hasSavedCredential(legacy.selected!), isFalse);

    final afterUncheck = ModelRegistry(
      PreferencesStore(file),
      login: login,
      catalogClient: startupCatalog,
      subscription: newSession(),
    );
    addTearDown(afterUncheck.dispose);
    await afterUncheck.load();
    final reloadedSecond = afterUncheck.value.models.firstWhere(
      (m) => m.id == second.id,
    );
    expect(afterUncheck.isAuthorized(reloadedSecond), isFalse);
    expect(afterUncheck.hasSavedCredential(reloadedSecond), isFalse);
  });

  test(
    'legacy subscription remains manually retryable after a vault error',
    () async {
      final temp = await Directory.systemTemp.createTemp('starmd-oauth-retry');
      addTearDown(() => temp.delete(recursive: true));
      final secrets = _UnavailableCredentialStore();
      final locks = Directory('${temp.path}/locks');
      final prefs = _MemoryPreferences();
      final catalog = _Catalog();
      final registry = ModelRegistry(
        prefs,
        login: _Login(),
        catalogClient: catalog,
        subscription: ChatGptSession(store: secrets, lockDirectory: locks),
      );
      addTearDown(registry.dispose);
      await registry.load();
      await registry.signInChatGpt(remember: true, openBrowser: (_) async {});
      final legacy = registry.selected!.withCredential(false);
      await prefs.save(Preferences(models: [legacy], defaultModel: legacy.id));

      secrets.unavailable = true;
      await registry.load();
      expect(catalog.requests, 1);
      expect(registry.isAuthorized(legacy), isFalse);
      expect(registry.hasSavedCredential(legacy), isFalse);
      expect(registry.canLoadSavedCredential(legacy), isTrue);

      secrets.unavailable = false;
      await registry.restoreChatGpt(legacy);
      expect(registry.isAuthorized(legacy), isTrue);
      expect(registry.hasSavedCredential(legacy), isTrue);
      expect(registry.canLoadSavedCredential(legacy), isFalse);
      expect(registry.selected!.chatGptRemembered, isTrue);
      expect(catalog.requests, 2);
    },
  );

  testWidgets(
    'ChatGPT sign-in dialog defaults remember to saved state and shows load button only when unloaded',
    (tester) async {
      final registry = ModelRegistry(
        _MemoryPreferences(),
        login: _Login(),
        catalogClient: _Catalog(),
        subscription: _MemorySubscription(),
      );
      addTearDown(registry.dispose);
      await registry.load();
      await registry.signInChatGpt(remember: true, openBrowser: (_) async {});
      await registry.signInChatGpt(remember: true, openBrowser: (_) async {});
      final inactive = registry.value.models.first;
      final active = registry.value.models.last;

      // Active remembered account: checkbox is true, "Use saved credential" is hidden.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatGptSignInDialog(registry: registry, config: active),
          ),
        ),
      );
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(find.text('Use saved credential'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      // Inactive remembered account: checkbox is true, "Use saved credential" is visible.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatGptSignInDialog(registry: registry, config: inactive),
          ),
        ),
      );
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(find.text('Use saved credential'), findsOneWidget);
    },
  );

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
