import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../ai/model_http_transport.dart';
import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../files/document_store.dart';
import '../oauth/chatgpt_login.dart';
import '../oauth/chatgpt_session.dart';
import '../oauth/chatgpt_types.dart';
import 'model_config.dart';
import 'model_catalog.dart';
import 'preferences_store.dart';

/// Latest explicit verification for this configuration and authorization.
class ModelVerification {
  ModelVerification._(this.previousFingerprint);
  final String? previousFingerprint;
  ModelIdentity? _identity;
  AppErrorCode? _error;
  ModelStreamFormatError? _streamFormat;
  ModelStreamFormatError? get streamFormat => _streamFormat;
  ModelIdentity? get identity => _identity;
  AppErrorCode? get error => _error;
  bool get pending => _identity == null && _error == null;
}

/// Owns preferences and session-only keys. UI owns neither secret persistence
/// nor connection truth. Every mutation is serialized and persisted first.
class ModelRegistry extends ChangeNotifier {
  ModelRegistry(
    this.store, {
    this.vault = const CredentialVault(),
    this.catalogClient,
    this.transport,
    ChatGptLogin? login,
    ChatGptSession? subscription,
  }) : login = login ?? ChatGptLogin(),
       subscription = subscription ?? ChatGptSession();
  final ChatGptLogin login;
  final ChatGptSession subscription;
  int _accountEpoch = 0;
  int _loginAttempt = 0;
  void cancelSignIn() {
    _loginAttempt++;
    login.cancel();
  }

  final _credentialEpochs = <String, int>{};
  final _rememberedSubscriptions = <ChatGptRegistration>{};
  late final _unreadableSubscriptions = <ChatGptRegistration>{};
  final _knownVaultScopes = <String>{};
  int authorizationEpoch(String configId) =>
      _value.models.any((m) => m.id == configId && m.chatGptSubscription)
      ? _accountEpoch
      : (_credentialEpochs[configId] ?? 0);

  Future<String> requestKey(ModelConfig config) async {
    if (config.chatGptSubscription) {
      final registration = _current(config.id).registration;
      if (registration == null || registration != config.registration) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      try {
        return await subscription.accessToken(registration);
      } finally {
        if (subscription.registration == null) {
          _rememberedSubscriptions.remove(registration);
          _invalidateSubscriptionCatalogs();
        }
      }
    }
    return keyFor(config) ??
        (throw const AppError(AppErrorCode.credentialMissing));
  }

  bool isAuthorized(ModelConfig config) => config.chatGptSubscription
      ? config.registration != null &&
            config.registration == subscription.registration
      : keyFor(config) != null;

  bool hasSavedCredential(ModelConfig config) {
    final current =
        _value.models.where((m) => m.id == config.id).firstOrNull ?? config;
    if (current.chatGptSubscription) {
      final registration = current.registration;
      return registration != null &&
          _rememberedSubscriptions.contains(registration);
    }
    return _hasSavedApiKey(current);
  }

  bool _hasSavedApiKey(ModelConfig config) =>
      config.credentialReference != null ||
      _knownVaultScopes.contains(config.scope.reference);

  bool canLoadSavedCredential(ModelConfig config) =>
      !isAuthorized(config) &&
      (hasSavedCredential(config) ||
          _unreadableSubscriptions.contains(config.registration));

  Future<String> _hostId() => _queue.run(() async {
    final existing = value.chatGptHostId;
    if (existing != null) return existing;
    final h = ModelConfig.newId().substring(6);
    final variant = ((int.parse(h[16], radix: 16) & 3) | 8).toRadixString(16);
    final id =
        'urn:uuid:${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}-$variant${h.substring(17, 20)}-${h.substring(20)}';
    await _save(_models(value.models, hostId: id));
    return id;
  });

  Future<void> signInChatGpt({
    ModelConfig? expected,
    required bool remember,
    required Future<void> Function(Uri) openBrowser,
    VoidCallback? onAuthorized,
  }) async {
    final attempt = ++_loginAttempt;
    final hostId = await _hostId();
    if (attempt != _loginAttempt || _disposed) {
      throw const AppError(AppErrorCode.operationCancelled);
    }
    final tokens = await login.signIn(
      hostId: hostId,
      registration: expected?.registration,
      idTokenHint: expected?.registration == subscription.registration
          ? subscription.idTokenHint
          : null,
      openBrowser: openBrowser,
    );
    if (_disposed || attempt != _loginAttempt) {
      throw const AppError(AppErrorCode.operationCancelled);
    }
    onAuthorized?.call();
    final config = await _queue.run(() async {
      if (_disposed || attempt != _loginAttempt) {
        throw const AppError(AppErrorCode.operationCancelled);
      }
      if (expected != null &&
          _current(expected.id).registration != tokens.registration) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      final old = value.models
          .where((m) => m.registration == tokens.registration)
          .firstOrNull;
      final base =
          old ??
          ModelConfig(
            id: ModelConfig.newId(),
            provider: ModelProvider.openai,
            name: 'ChatGPT',
            model: 'pending-catalog',
            endpoint: 'https://api.openai.com/v1',
            protocol: ModelProtocol.responses,
            chatGptSubscription: true,
            registration: tokens.registration,
          );
      final config = base.withCredential(remember);
      await subscription.activate(
        tokens,
        remember: remember,
        clearRemembered: !remember && old != null,
      );
      _unreadableSubscriptions.remove(tokens.registration);
      if (remember) {
        _rememberedSubscriptions.add(tokens.registration);
      } else {
        _rememberedSubscriptions.remove(tokens.registration);
      }
      if (old == null) {
        await _save(_models([...value.models, config]));
      } else if (old.chatGptRemembered != remember) {
        await _save(
          _models([
            for (final item in value.models)
              item.id == config.id ? config : item,
          ]),
        );
      }
      _invalidateSubscriptionCatalogs();
      return config;
    });
    await refreshCatalog(config);
  }

  void _invalidateSubscriptionCatalogs() {
    _accountEpoch++;
    for (final item in value.models.where((m) => m.chatGptSubscription)) {
      _catalogs.remove(item.id);
      _clearVerification(item.id);
    }
    _notify();
  }

  Future<void> restoreChatGpt(ModelConfig expected) async {
    await _queue.run(() async {
      final current = _current(expected.id);
      final registration = current.registration;
      final previous = subscription.registration;
      if (registration == null || expected.registration != registration) {
        throw const AppError(AppErrorCode.credentialMissing);
      }
      final restored = await subscription.restore(registration);
      _unreadableSubscriptions.remove(registration);
      if (!restored) {
        _rememberedSubscriptions.remove(registration);
        _notify();
        throw const AppError(AppErrorCode.credentialMissing);
      }
      _rememberedSubscriptions.add(registration);
      if (!current.chatGptRemembered) {
        try {
          await _save(
            _models([
              for (final item in _value.models)
                item.id == current.id ? item.withCredential(true) : item,
            ]),
          );
        } on AppError {
          // Keep the restored session active even if preferences cannot update.
        }
      }
      if (previous != registration) {
        _invalidateSubscriptionCatalogs();
      } else {
        _catalogs.remove(current.id);
        _clearVerification(current.id);
        _notify();
      }
    });
    await refreshCatalog(expected);
  }

  Future<bool> signOutChatGpt(ModelConfig config) => _queue.run(() async {
    final current = _current(config.id);
    if (!isAuthorized(current)) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    try {
      return await subscription.signOut();
    } finally {
      _rememberedSubscriptions.remove(current.registration);
      _unreadableSubscriptions.remove(current.registration);
      if (current.chatGptRemembered) {
        try {
          await _save(
            _models([
              for (final item in _value.models)
                item.id == current.id ? item.withCredential(false) : item,
            ]),
          );
        } on AppError {
          // Local sign-out already deleted the OS token record.
        }
      }
      _invalidateSubscriptionCatalogs();
    }
  });
  final ModelCatalogClient? catalogClient;
  final ModelHttpTransport? transport;
  final _catalogs = <String, List<CatalogModel>>{};
  List<CatalogModel> catalogFor(ModelConfig config) =>
      _catalogs[config.id] ?? const [];

  bool _usableSubscription(ModelConfig config) =>
      _catalogs.containsKey(config.id)
      ? catalogFor(config).any((e) => e.id == config.model)
      : isAuthorized(config) && config.model != 'pending-catalog';

  List<ModelConfig>? _choices;
  List<ModelConfig> get availableModels =>
      _choices ??= List.unmodifiable(_availableModels());
  Iterable<ModelConfig> _availableModels() sync* {
    for (final config in value.models) {
      if (!config.chatGptSubscription || _usableSubscription(config)) {
        yield config;
      }
      for (final entry in catalogFor(config)) {
        if (entry.id != config.model) {
          yield config.withModel(entry.id, entry.name);
        }
      }
    }
  }

  ModelConfig? resolve(ModelConfig expected) {
    final base = value.models.where((m) => m.id == expected.id).firstOrNull;
    if (base == null ||
        base.endpoint != expected.endpoint ||
        base.provider != expected.provider ||
        base.protocol != expected.protocol ||
        base.registration != expected.registration ||
        base.chatGptSubscription != expected.chatGptSubscription) {
      return null;
    }
    if (base.chatGptSubscription) {
      if (!isAuthorized(base)) return null;
      if (!_catalogs.containsKey(base.id)) {
        return base.model != 'pending-catalog' && base.model == expected.model
            ? base
            : null;
      }
      if (!catalogFor(base).any((e) => e.id == expected.model)) return null;
    }
    if (base.model == expected.model) return base;
    final entry = catalogFor(base)
        .where((e) => e.id == expected.model)
        .firstOrNull;
    return entry == null ? null : base.withModel(entry.id, entry.name);
  }

  static const _deepSeekLevels = ['none', 'low', 'high', 'max'];
  static const _geminiLevels = ['low', 'medium', 'high'];
  static const _geminiExtendedLevels = [..._geminiLevels, 'xhigh'];
  static const _builtInLevels = {
    (ModelProvider.deepseek, 'deepseek-flash'): _deepSeekLevels,
    (ModelProvider.deepseek, 'deepseek-v4-flash'): _deepSeekLevels,
    (ModelProvider.deepseek, 'deepseek-v4-flash-vision-exp'): _deepSeekLevels,
    (ModelProvider.deepseek, 'deepseek-v4-pro'): _deepSeekLevels,
    (ModelProvider.openai, 'gpt-6-luna'): [
      'none',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
    ],
    (ModelProvider.gemini, 'gemini-4-hydrogen'): _geminiExtendedLevels,
    (ModelProvider.gemini, 'gemini-4-neon'): _geminiExtendedLevels,
    (ModelProvider.gemini, 'gemini-4-carbon'): _geminiLevels,
    (ModelProvider.gemini, 'gemini-4-argon'): _geminiLevels,
  };

  @visibleForTesting
  static Iterable<(ModelProvider, String)> get builtInEffortModels =>
      _builtInLevels.keys;

  CatalogModel metadata(ModelConfig config) {
    final entry = catalogFor(config)
        .where((e) => e.id == config.model)
        .firstOrNull;
    if (config.chatGptSubscription) {
      return entry ?? CatalogModel(config.model, config.name);
    }
    if (entry != null && (entry.levels.isNotEmpty || entry.thinking == false)) {
      return entry;
    }
    final eligible = switch (config.provider) {
      ModelProvider.deepseek => config.officialDeepSeekChat,
      ModelProvider.openai => config.protocol == ModelProtocol.responses,
      _ => true,
    };
    return CatalogModel(
      config.model,
      entry?.name ?? config.name,
      levels: eligible
          ? _builtInLevels[(config.provider, config.model)] ?? const []
          : const [],
      defaultLevel: entry?.defaultLevel,
      thinking: entry?.thinking,
      contextTokens: entry?.contextTokens,
    );
  }

  /// Whether an explicit choice can still be sent for this model after refresh.
  bool supportsEffort(ModelConfig model, String? effort) {
    if (effort == null) return true;
    final info = metadata(model);
    return info.thinking != false &&
        (!model.chatGptSubscription ||
            info.levels.isEmpty ||
            info.levels.contains(effort));
  }

  Future<void> rememberEffort(ModelConfig model, String? effort) =>
      _queue.run(() async {
        if (resolve(model) == null) {
          throw const AppError(AppErrorCode.preferencesChanged);
        }
        if (effort != null &&
            (!ModelConfig.validEffort(effort) ||
                !supportsEffort(model, effort))) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        if (_value.efforts[model.fingerprint] == effort) return;
        final next = Map.of(_value.efforts)..remove(model.fingerprint);
        if (effort != null) next[model.fingerprint] = effort;
        await _save(_models(_value.models, efforts: next));
      });

  Future<List<CatalogModel>> refreshCatalog(ModelConfig expected) async {
    final config = _current(expected.id);
    if (config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.preferencesChanged);
    }
    final epoch = _accountEpoch;
    final key = await requestKey(config);
    final entries = await (catalogClient ?? const ModelCatalogClient()).fetch(
      config,
      key,
    );
    await _queue.run(() async {
      if (_disposed ||
          _current(config.id).fingerprint != expected.fingerprint ||
          (config.chatGptSubscription
              ? epoch != _accountEpoch || !isAuthorized(config)
              : keyFor(config) != key)) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      if (config.chatGptSubscription &&
          entries.isNotEmpty &&
          !entries.any((entry) => entry.id == config.model)) {
        final first = config.withModel(entries.first.id, entries.first.name);
        await _save(
          _models([
            for (final item in value.models)
              item.id == config.id ? first : item,
          ]),
        );
      }
      _catalogs[config.id] = entries;
      _notify();
    });
    return entries;
  }

  final PreferencesStore store;
  final CredentialVault vault;
  final _queue = WorkspaceQueue();
  Preferences _value = Preferences();
  final _keys = <String, (String, String, String)>{};
  final _verified = <String, ModelConnection>{};
  late final _probes = <String, ModelVerification>{};
  ModelVerification? verification(ModelConfig config) =>
      _probes[config.fingerprint];

  Future<void> verify(ModelConfig config) async {
    final scope = config.fingerprint;
    final current = _current(config.id);
    if (current.fingerprint != scope || current.provider != config.provider) {
      throw const AppError(AppErrorCode.preferencesChanged);
    }
    if (config.chatGptSubscription && resolve(config) == null) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    final epoch = _accountEpoch;
    final key = await requestKey(config);
    final prior = _probes[scope];
    if (prior?.pending == true) return;
    final last = prior?.identity;
    final baseline = last?.model == config.model
        ? last?.fingerprint ?? prior?.previousFingerprint
        : prior?.previousFingerprint;
    final probe = ModelVerification._(baseline);
    _probes[scope] = probe;
    _notify();
    try {
      final result = await (transport ?? ModelHttpTransport()).verify(
        config,
        key,
      );
      if (_disposed || _probes[scope] != probe) return;
      probe._identity = result;
      recordResult(
        config,
        key,
        success: result.model == config.model,
        epoch: epoch,
      );
    } on AppError catch (e) {
      if (_disposed || _probes[scope] != probe) return;
      probe._error = e.code;
      if (e is ModelStreamFormatError) probe._streamFormat = e;
      recordResult(config, key, success: false, epoch: epoch);
    }
  }

  bool _disposed = false;
  Preferences get value => _value;
  ModelConfig? get selected =>
      _value.models.where((m) => m.id == _value.defaultModel).firstOrNull;
  void _notify() {
    _choices = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> load() => _queue.run(() async {
    try {
      _value = await store.load();
    } on AppError {
      if (_value.autoSave) {
        _value = _display(autoSave: false);
        _notify();
      }
      rethrow;
    }
    _keys.clear();
    _knownVaultScopes.clear();
    _rememberedSubscriptions.clear();
    _unreadableSubscriptions.clear();
    _catalogs.clear();
    _verified.clear();
    _probes.clear();
    await subscription.deactivate();
    await _restoreSavedCredentials();
    _notify();
  });

  Future<void> _restoreSavedCredentials() async {
    for (final config in _value.models) {
      if (config.chatGptSubscription) continue;
      final scope = config.scope;
      try {
        final data = await vault.read(scope);
        if (data == null) continue;
        _knownVaultScopes.add(scope.reference);
        // An interrupted remember operation can leave a record without a reference.
        // The user must explicitly load or delete that record.
        if (config.credentialReference == null) continue;
        final key = data['apiKey'] ?? '';
        _validateKey(key);
        var historyId = data['historyId'];
        if (historyId == null ||
            !RegExp(r'^model-[0-9a-f]{32}$').hasMatch(historyId)) {
          historyId = ModelConfig.newId();
          try {
            await _rememberAuthorization(config, key, historyId);
          } on AppError {
            // Keep the restored key active even if upgrading historyId fails.
          }
        }
        _credentialEpochs[config.id] = (_credentialEpochs[config.id] ?? 0) + 1;
        _keys[config.id] = (scope.reference, key, historyId);
      } on AppError catch (e) {
        if (e.code == AppErrorCode.credentialInvalid) {
          _knownVaultScopes.add(scope.reference);
        }
      }
    }
    final subscriptions = _value.models
        .where((m) => m.chatGptSubscription && m.registration != null)
        .toList();
    final defaultId = _value.defaultModel;
    subscriptions.sort((a, b) {
      final byDefault = (a.id == defaultId ? 0 : 1).compareTo(
        b.id == defaultId ? 0 : 1,
      );
      if (byDefault != 0) return byDefault;
      return (a.chatGptRemembered ? 0 : 1).compareTo(
        b.chatGptRemembered ? 0 : 1,
      );
    });
    for (final config in subscriptions) {
      final registration = config.registration!;
      try {
        final canActivate = subscription.registration == null;
        final found = canActivate
            ? await subscription.restore(registration)
            : await subscription.hasSavedSession(registration);
        if (!found) continue;
        _rememberedSubscriptions.add(registration);
        if (canActivate) _accountEpoch++;
      } on AppError catch (e) {
        if (config.chatGptRemembered ||
            e.code == AppErrorCode.credentialInvalid) {
          _rememberedSubscriptions.add(registration);
        } else if (e.code == AppErrorCode.credentialStorageUnavailable) {
          _unreadableSubscriptions.add(registration);
        }
      }
    }
  }

  Future<void> _save(Preferences next) async {
    await store.save(next);
    _value = next;
    _notify();
  }

  Future<void> setDisplay({
    String? language,
    bool? cards,
    bool? foldersFirst,
    bool? dark,
    bool? autoSave,
  }) => _queue.run(
    () => _save(
      _display(
        language: language,
        cards: cards,
        foldersFirst: foldersFirst,
        dark: dark,
        autoSave: autoSave,
      ),
    ),
  );

  Preferences _display({
    String? language,
    bool? cards,
    bool? foldersFirst,
    bool? dark,
    bool? autoSave,
  }) => Preferences(
    language: language ?? _value.language,
    chatGptHostId: _value.chatGptHostId,
    cards: cards ?? _value.cards,
    dark: dark ?? _value.dark,
    autoSave: autoSave ?? _value.autoSave,
    foldersFirst: foldersFirst ?? _value.foldersFirst,
    models: _value.models,
    defaultModel: _value.defaultModel,
    efforts: _value.efforts,
  );
  Preferences _models(
    List<ModelConfig> list, {
    String? selected,
    String? hostId,
    Map<String, String>? efforts,
  }) => Preferences(
    language: _value.language,
    chatGptHostId: hostId ?? _value.chatGptHostId,
    cards: _value.cards,
    dark: _value.dark,
    autoSave: _value.autoSave,
    foldersFirst: _value.foldersFirst,
    models: list,
    efforts: Map.fromEntries(
      (efforts ?? _value.efforts).entries.where(
        (e) => list.any(
          (m) => e.key.startsWith('${m.id}|${m.endpoint}|${m.protocol.wire}|'),
        ),
      ),
    ),
    defaultModel:
        selected ??
        (_value.defaultModel != null &&
                list.any((m) => m.id == _value.defaultModel)
            ? _value.defaultModel
            : list.firstOrNull?.id),
  );
  ModelConfig _current(String id) => _value.models.firstWhere(
    (m) => m.id == id,
    orElse: () => throw const AppError(AppErrorCode.preferencesChanged),
  );
  Future<String> addPreset(ModelProvider provider) => _queue.run(() async {
    final existing = _value.models
        .where((m) => m.provider == provider && !m.chatGptSubscription)
        .firstOrNull;
    if (existing != null) return existing.id;
    final config = modelPreset(provider);
    await _save(_models([..._value.models, config]));
    return config.id;
  });
  Future<void> put(ModelConfig config) => _queue.run(() async {
    final old = _value.models.where((m) => m.id == config.id).firstOrNull;
    if (old?.chatGptSubscription == true || config.chatGptSubscription) {
      if (old?.registration != config.registration ||
          !config.chatGptSubscription ||
          !catalogFor(config).any((entry) => entry.id == config.model)) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
    }
    final sameScope = old?.scope.reference == config.scope.reference;
    var next = config.withCredential(
      config.chatGptSubscription
          ? old?.chatGptRemembered == true
          : sameScope && old?.credentialReference != null,
    );
    // Delete only this owned scope before detaching it; failure preserves config.
    if (old != null && !sameScope && _hasSavedApiKey(old)) {
      await vault.forget(old.scope);
      _knownVaultScopes.remove(old.scope.reference);
    }
    await _save(
      _models([
        for (final item in _value.models)
          if (item.id != config.id) item,
        next,
      ]),
    );
    if (!sameScope) _keys.remove(config.id);
    if (!sameScope || old?.provider != config.provider) {
      _catalogs.remove(config.id);
    }
    if (old?.fingerprint != config.fingerprint ||
        old?.provider != config.provider) {
      _clearVerification(config.id);
    }
    _notify();
  });
  Future<void> setDefault(String id) => _queue.run(() async {
    _current(id);
    await _save(_models(_value.models, selected: id));
  });
  Future<void> remove(String id) => _queue.run(() async {
    final config = _current(id);
    if (config.registration case final registration?) {
      if (isAuthorized(config)) {
        await subscription.deactivate();
        _invalidateSubscriptionCatalogs();
      }
      await subscription.forget(registration);
      _rememberedSubscriptions.remove(registration);
      _unreadableSubscriptions.remove(registration);
    } else if (_hasSavedApiKey(config)) {
      await vault.forget(config.scope);
      _knownVaultScopes.remove(config.scope.reference);
    }
    await _save(_models(_value.models.where((m) => m.id != id).toList()));
    _keys.remove(id);
    _catalogs.remove(id);
    _clearVerification(id);
    _notify();
  });
  ModelConnection connection(ModelConfig config) => !isAuthorized(config)
      ? ModelConnection.needsAuthorization
      : (_verified[config.fingerprint] ?? ModelConnection.needsVerification);
  void _clearVerification(String id) {
    _verified.removeWhere((fingerprint, _) => fingerprint.startsWith('$id|'));
    _probes.removeWhere((fingerprint, _) => fingerprint.startsWith('$id|'));
  }

  String? keyFor(ModelConfig config) {
    final key = _keys[config.id];
    return key != null && key.$1 == config.scope.reference ? key.$2 : null;
  }

  /// Opaque identity for matching restored turns to an actively authorized model.
  String? historyIdentityFor(ModelConfig config) {
    if (!isAuthorized(config)) return null;
    if (config.chatGptSubscription) {
      final identity = jsonEncode(config.registration!.toJson());
      return 'subscription-${sha256.convert(utf8.encode(identity))}';
    }
    return _keys[config.id]?.$3;
  }

  static void _validateKey(String key) {
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
  }

  Future<void> _rememberAuthorization(
    ModelConfig config,
    String key,
    String historyId,
  ) async {
    try {
      await vault.remember(config.scope, {
        'apiKey': key,
        'historyId': historyId,
      });
    } on AppError catch (e) {
      if (e.code != AppErrorCode.credentialTooLarge) rethrow;
      // A key that filled a legacy vault record must remain usable.
      await vault.remember(config.scope, {'apiKey': key});
    }
  }

  Future<void> authorize(
    ModelConfig expected,
    String key, {
    required bool remember,
  }) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.chatGptSubscription ||
        config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    _validateKey(key);
    final historyId = ModelConfig.newId();
    if (remember) {
      await _rememberAuthorization(config, key, historyId);
      _knownVaultScopes.add(config.scope.reference);
      await _save(
        _models([
          for (final item in _value.models)
            item.id == config.id ? item.withCredential(true) : item,
        ]),
      );
    } else if (_hasSavedApiKey(config)) {
      await vault.forget(config.scope);
      _knownVaultScopes.remove(config.scope.reference);
      if (config.credentialReference != null) {
        await _save(
          _models([
            for (final item in _value.models)
              item.id == config.id ? item.withCredential(false) : item,
          ]),
        );
      }
    }
    _catalogs.remove(config.id);
    _credentialEpochs[config.id] = (_credentialEpochs[config.id] ?? 0) + 1;
    _keys[config.id] = (config.scope.reference, key, historyId);
    _clearVerification(config.id);
    _notify();
  });
  Future<void> loadCredential(ModelConfig expected) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.chatGptSubscription ||
        config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    final data = await vault.read(config.scope);
    if (data == null) {
      _knownVaultScopes.remove(config.scope.reference);
      throw const AppError(AppErrorCode.credentialMissing);
    }
    final key = data['apiKey'] ?? '';
    _validateKey(key);
    var historyId = data['historyId'];
    if (historyId == null ||
        !RegExp(r'^model-[0-9a-f]{32}$').hasMatch(historyId)) {
      historyId = ModelConfig.newId();
      await _rememberAuthorization(config, key, historyId);
    }
    _knownVaultScopes.add(config.scope.reference);
    if (config.credentialReference == null) {
      await _save(
        _models([
          for (final item in _value.models)
            item.id == config.id ? item.withCredential(true) : item,
        ]),
      );
    }
    final existing = _keys[config.id];
    final unchanged =
        existing != null &&
        existing.$1 == config.scope.reference &&
        existing.$2 == key &&
        existing.$3 == historyId;
    _catalogs.remove(config.id);
    if (!unchanged) {
      _credentialEpochs[config.id] = (_credentialEpochs[config.id] ?? 0) + 1;
    }
    _keys[config.id] = (config.scope.reference, key, historyId);
    _clearVerification(config.id);
    _notify();
  });
  Future<void> forgetCredential(ModelConfig expected) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.chatGptSubscription ||
        config.scope.reference != expected.scope.reference) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    await vault.forget(config.scope);
    _knownVaultScopes.remove(config.scope.reference);
    _catalogs.remove(config.id);
    _credentialEpochs[config.id] = (_credentialEpochs[config.id] ?? 0) + 1;
    _keys.remove(config.id);
    _clearVerification(config.id);
    _notify();
    if (config.credentialReference != null) {
      await _save(
        _models([
          for (final item in _value.models)
            item.id == config.id ? item.withCredential(false) : item,
        ]),
      );
    }
  });

  /// Called only after a transport result, and ignored after edits/reauthorization.
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {
    if (resolve(expected) == null ||
        (expected.chatGptSubscription
            ? epoch != _accountEpoch || !isAuthorized(expected)
            : keyFor(expected) != usedKey)) {
      return;
    }
    _verified[expected.fingerprint] = success
        ? ModelConnection.ready
        : ModelConnection.failed;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelSignIn();
    subscription.deactivate();
    _keys.clear();
    super.dispose();
  }
}
