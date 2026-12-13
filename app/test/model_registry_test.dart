import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;

class _UnavailableSecrets extends MemoryCredentialStore {
  @override
  Future<void> write(String reference, Uint8List bytes) async {
    throw const AppError(AppErrorCode.credentialStorageUnavailable);
  }
}

class _DelayedVerification extends ModelHttpTransport {
  final reply = Completer<ModelIdentity>();
  int requests = 0;
  @override
  Future<ModelIdentity> verify(ModelConfig model, String key) {
    requests++;
    return reply.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File file;
  late MemoryCredentialStore secrets;
  late ModelRegistry registry;
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd_models_');
    file = File('${root.path}/private/preferences.json');
    secrets = MemoryCredentialStore();
    registry = ModelRegistry(
      PreferencesStore(file),
      vault: CredentialVault(secrets),
    );
    await registry.load();
  });
  tearDown(() async {
    registry.dispose();
    await root.delete(recursive: true);
  });

  test(
    'duplicate verification and reauthorization discard the stale result',
    () async {
      final transport = _DelayedVerification();
      final models = ModelRegistry(
        PreferencesStore(file),
        transport: transport,
      );
      addTearDown(models.dispose);
      await models.load();
      await models.addPreset(ModelProvider.glm);
      final model = models.selected!;
      await models.authorize(model, 'fixture', remember: false);
      final pending = models.verify(model);
      await models.verify(model);
      expect(transport.requests, 1);
      expect(models.verification(model)!.pending, true);
      await models.authorize(model, 'fixture', remember: false);
      transport.reply.complete((model: model.model, fingerprint: 'stale'));
      await pending;
      expect(models.connection(model), ModelConnection.needsVerification);
      expect(models.verification(model), isNull);
    },
  );

  test(
    'custom levels persist only for the selected configuration and API model',
    () async {
      await registry.addPreset(ModelProvider.openai);
      final config = registry.selected!;
      await registry.rememberEffort(config, 'future-level');
      final restored = ModelRegistry(PreferencesStore(file));
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.value.efforts[config.fingerprint], 'future-level');
      await registry.addPreset(ModelProvider.grok);
      expect(
        registry.value.efforts[registry.value.models.last.fingerprint],
        isNull,
      );
      await registry.rememberEffort(config, null);
      expect(registry.value.efforts, isEmpty);
    },
  );

  test('provider presets are idempotent and default/language/layout survive reload', () async {
    expect(await file.exists(), false);
    for (final provider in ModelProvider.values.where(
      (p) => p != ModelProvider.custom,
    )) {
      final id = await registry.addPreset(provider);
      expect(await registry.addPreset(provider), id);
    }
    expect(registry.value.models.length, 8);
    expect(registry.value.foldersFirst, isFalse);
    await registry.setDisplay(foldersFirst: true);
    await registry.setDefault(registry.value.models.last.id);
    await registry.setDisplay(language: 'zh', cards: false);
    final restored = ModelRegistry(PreferencesStore(file));
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.selected!.provider, ModelProvider.hunyuan);
    expect(restored.value.language, 'zh');
    expect(restored.value.cards, false);
    expect(restored.value.foldersFirst, isTrue);
    expect(
      restored.value.models.every(
        (m) => restored.connection(m) == ModelConnection.needsAuthorization,
      ),
      true,
    );
    await registry.remove(registry.selected!.id);
    expect(registry.selected!.provider, ModelProvider.openai);
  });

  test('authorization, verification, invalidation and stored references are distinct', () async {
    await registry.addPreset(ModelProvider.deepseek);
    var config = registry.selected!;
    await registry.authorize(config, 'synthetic-session-key', remember: false);
    final temporaryIdentity = registry.historyIdentityFor(config);
    expect(temporaryIdentity, isNotNull);
    expect(registry.connection(config), ModelConnection.needsVerification);
    expect(secrets.values, isEmpty);
    registry.recordResult(config, 'wrong-key', success: true);
    expect(registry.connection(config), ModelConnection.needsVerification);
    registry.recordResult(config, 'synthetic-session-key', success: true);
    expect(registry.connection(config), ModelConnection.ready);
    await registry.authorize(config, 'synthetic-saved-key', remember: true);
    final savedIdentity = registry.historyIdentityFor(config);
    expect(savedIdentity, isNot(temporaryIdentity));
    expect(registry.connection(config), ModelConnection.needsVerification);
    expect(await file.readAsString(), isNot(contains('synthetic-')));
    final restored = ModelRegistry(
      PreferencesStore(file),
      vault: CredentialVault(secrets),
    );
    addTearDown(restored.dispose);
    await restored.load();
    config = restored.selected!;
    expect(config.credentialReference, config.scope.reference);
    expect(restored.isAuthorized(config), isTrue);
    expect(restored.hasSavedCredential(config), isTrue);
    expect(restored.canLoadSavedCredential(config), isFalse);
    expect(restored.historyIdentityFor(config), savedIdentity);
    expect(restored.keyFor(config), 'synthetic-saved-key');
    expect(restored.connection(config), ModelConnection.needsVerification);
    final changed = ModelConfig(
      id: config.id,
      provider: config.provider,
      name: config.name,
      model: config.model,
      endpoint: '${config.endpoint}other',
      protocol: config.protocol,
    );
    await restored.put(changed);
    expect(restored.keyFor(changed), isNull);
    expect(secrets.values, isEmpty);
    expect(restored.selected!.credentialReference, isNull);
    await expectLater(
      restored.authorize(config, 'old-key', remember: false),
      throwsA(failure(AppErrorCode.credentialScopeChanged)),
    );
    restored.recordResult(config, 'synthetic-saved-key', success: true);
    expect(restored.connection(changed), ModelConnection.needsAuthorization);
  });

  test(
    'model edits reset verification but preserve exact endpoint authorization',
    () async {
      await registry.addPreset(ModelProvider.gemini);
      final config = registry.selected!;
      await registry.authorize(config, 'synthetic', remember: true);
      registry.recordResult(config, 'synthetic', success: true);
      final edit = ModelConfig(
        id: config.id,
        provider: config.provider,
        name: 'Edited',
        model: 'another-model',
        endpoint: config.endpoint,
        protocol: config.protocol,
      );
      await registry.put(edit);
      expect(registry.keyFor(edit), 'synthetic');
      expect(registry.connection(edit), ModelConnection.needsVerification);
      expect(registry.selected!.credentialReference, edit.scope.reference);
      await registry.forgetCredential(edit);
      expect(registry.keyFor(edit), isNull);
      expect(secrets.values, isEmpty);
      await expectLater(
        registry.loadCredential(edit),
        throwsA(failure(AppErrorCode.credentialMissing)),
      );
    },
  );

  test(
    'unknown schema, enum and invalid default preserve original bytes',
    () async {
      await registry.addPreset(ModelProvider.openai);
      final good =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      for (final mutation in <void Function(Map<String, dynamic>)>[
        (m) => m['version'] = 99,
        (m) => (m['models'] as List).first['protocol'] = 'future_protocol',
        (m) => m['default'] = 'missing',
      ]) {
        final data = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
        mutation(data);
        final raw = jsonEncode(data);
        await file.writeAsString(raw);
        await expectLater(
          PreferencesStore(file).load(),
          throwsA(failure(AppErrorCode.preferencesIncompatible)),
        );
        await expectLater(
          registry.setDisplay(cards: false),
          throwsA(failure(AppErrorCode.preferencesIncompatible)),
        );
        expect(await file.readAsString(), raw);
      }
    },
  );

  test('competing writer and failed replacement do not change in-memory preferences', () async {
    final other = PreferencesStore(file);
    await other.load();
    await registry.setDisplay(language: 'zh');
    await expectLater(
      other.save(Preferences(language: 'en')),
      throwsA(failure(AppErrorCode.preferencesChanged)),
    );
    await file.delete();
    await Directory(file.path).create();
    await expectLater(
      registry.setDisplay(cards: false),
      throwsA(isA<AppError>()),
    );
    expect(registry.value.cards, true);
    expect(registry.value.language, 'zh');
  });

  test('endpoint validation excludes secrets and non-HTTPS addresses', () {
    for (final endpoint in [
      'http://example.invalid/v1',
      'https://a:b@example.invalid/v1',
      'https://example.invalid/v1?key=secret',
      'https://example.invalid/#fragment',
    ]) {
      expect(
        () => ModelConfig.normalizeEndpoint(endpoint),
        throwsA(failure(AppErrorCode.invalidModelEndpoint)),
      );
    }
    expect(
      ModelConfig.normalizeEndpoint('https://EXAMPLE.invalid/'),
      'https://example.invalid/',
    );
    expect(
      ModelConfig.normalizeEndpoint('https://example.invalid/v1/'),
      'https://example.invalid/v1',
    );
  });

  test('failed secure storage can retry session only without claiming verification', () async {
    final r = ModelRegistry(
      PreferencesStore(file),
      vault: CredentialVault(_UnavailableSecrets()),
    );
    addTearDown(r.dispose);
    await r.load();
    await r.addPreset(ModelProvider.deepseek);
    final config = r.selected!;
    final before = await file.readAsString();
    await expectLater(
      r.authorize(config, 'synthetic', remember: true),
      throwsA(failure(AppErrorCode.credentialStorageUnavailable)),
    );
    expect(r.keyFor(config), isNull);
    expect(await file.readAsString(), before);
    await r.authorize(config, 'synthetic', remember: false);
    expect(r.connection(config), ModelConnection.needsVerification);
    expect(await file.readAsString(), before);
  });

  test('corrupt saved model credential never activates a session', () async {
    await registry.addPreset(ModelProvider.deepseek);
    final config = registry.selected!;
    secrets.values[config.scope.reference] = Uint8List.fromList(
      utf8.encode('{invalid'),
    );
    await expectLater(
      registry.loadCredential(config),
      throwsA(failure(AppErrorCode.credentialInvalid)),
    );
    expect(registry.keyFor(config), isNull);
    expect(registry.connection(config), ModelConnection.needsAuthorization);
    await registry.forgetCredential(config);
    expect(secrets.values, isEmpty);
  });

  test(
    'API keys remain discoverable after a competing preferences write',
    () async {
      await registry.addPreset(ModelProvider.deepseek);
      await registry.addPreset(ModelProvider.gemini);
      final first = registry.value.models.first;
      final second = registry.value.models.last;

      final competing = ModelRegistry(PreferencesStore(file));
      addTearDown(competing.dispose);
      await competing.load();
      await competing.setDisplay(language: 'zh');
      for (final config in [first, second]) {
        await expectLater(
          registry.authorize(config, 'synthetic-interrupted', remember: true),
          throwsA(failure(AppErrorCode.preferencesChanged)),
        );
      }

      final restarted = ModelRegistry(
        PreferencesStore(file),
        vault: CredentialVault(secrets),
      );
      addTearDown(restarted.dispose);
      await restarted.load();
      expect(restarted.value.language, 'zh');
      for (final config in restarted.value.models) {
        expect(config.credentialReference, isNull);
        expect(restarted.isAuthorized(config), isFalse);
        expect(restarted.canLoadSavedCredential(config), isTrue);
      }

      await restarted.loadCredential(first);
      expect(restarted.keyFor(first), 'synthetic-interrupted');
      expect(restarted.selected!.credentialReference, first.scope.reference);
      await restarted.forgetCredential(second);
      expect(await restarted.vault.read(second.scope), isNull);
      expect(restarted.hasSavedCredential(second), isFalse);
    },
  );

  test('unchecking remember on reauthorization clears local saved credential across reload', () async {
    await registry.addPreset(ModelProvider.deepseek);
    var config = registry.selected!;
    await registry.authorize(config, 'synthetic-remembered', remember: true);
    expect(secrets.values, hasLength(1));
    expect(registry.hasSavedCredential(config), isTrue);

    config = registry.selected!;
    await registry.authorize(config, 'synthetic-session', remember: false);
    expect(secrets.values, isEmpty);
    expect(registry.selected!.credentialReference, isNull);
    expect(registry.hasSavedCredential(registry.selected!), isFalse);
    expect(registry.keyFor(registry.selected!), 'synthetic-session');

    final restarted = ModelRegistry(
      PreferencesStore(file),
      vault: CredentialVault(secrets),
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.isAuthorized(restarted.selected!), isFalse);
    expect(restarted.hasSavedCredential(restarted.selected!), isFalse);
    expect(
      restarted.connection(restarted.selected!),
      ModelConnection.needsAuthorization,
    );
  });

  test('corrupt or missing saved credential during startup load preserves preferences and other models', () async {
    await registry.setDisplay(language: 'zh', dark: true);
    await registry.addPreset(ModelProvider.deepseek);
    await registry.addPreset(ModelProvider.gemini);
    final broken = registry.value.models.first;
    final healthy = registry.value.models.last;
    await registry.authorize(broken, 'synthetic-broken', remember: true);
    await registry.authorize(healthy, 'synthetic-healthy', remember: true);
    secrets.values[broken.scope.reference] = Uint8List.fromList(
      utf8.encode('{damaged'),
    );

    final restarted = ModelRegistry(
      PreferencesStore(file),
      vault: CredentialVault(secrets),
    );
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.value.language, 'zh');
    expect(restarted.value.dark, isTrue);
    expect(restarted.isAuthorized(broken), isFalse);
    expect(restarted.hasSavedCredential(broken), isTrue);
    expect(restarted.canLoadSavedCredential(broken), isTrue);
    expect(secrets.values.containsKey(broken.scope.reference), isTrue);
    expect(restarted.isAuthorized(healthy), isTrue);
    expect(restarted.keyFor(healthy), 'synthetic-healthy');
    expect(restarted.canLoadSavedCredential(healthy), isFalse);
  });
}
