import 'package:flutter/foundation.dart';

import '../ai/model_http_transport.dart';
import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../files/document_store.dart';
import 'model_config.dart';
import 'model_catalog.dart';
import 'preferences_store.dart';

/// Latest explicit verification for this configuration and authorization.
class ModelVerification {
  ModelVerification._(this.previousFingerprint);
  final String? previousFingerprint;
  ModelIdentity? _identity;
  AppErrorCode? _error;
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
  });
  final ModelCatalogClient? catalogClient;
  final ModelHttpTransport? transport;
  final _catalogs = <String, List<CatalogModel>>{};
  List<CatalogModel> catalogFor(ModelConfig config) =>
      _catalogs[config.id] ?? const [];

  List<ModelConfig>? _choices;
  List<ModelConfig> get availableModels =>
      _choices ??= List.unmodifiable(_availableModels());
  Iterable<ModelConfig> _availableModels() sync* {
    for (final config in value.models) {
      yield config;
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
        base.protocol != expected.protocol) {
      return null;
    }
    if (base.model == expected.model) return base;
    final entry = catalogFor(base)
        .where((e) => e.id == expected.model)
        .firstOrNull;
    return entry == null ? null : base.withModel(entry.id, entry.name);
  }

  CatalogModel metadata(ModelConfig config) {
    final entry = catalogFor(config)
        .where((e) => e.id == config.model)
        .firstOrNull;
    if (entry != null && (entry.levels.isNotEmpty || entry.thinking == false)) {
      return entry;
    }
    final levels = switch ((config.provider, config.model)) {
      (ModelProvider.openai, 'gpt-6-luna')
          when config.protocol == ModelProtocol.responses =>
        ['none', 'low', 'medium', 'high', 'xhigh', 'max'],
      (ModelProvider.gemini, 'gemini-4-hydrogen' || 'gemini-4-neon') => [
        'low',
        'medium',
        'high',
        'xhigh',
      ],
      (ModelProvider.gemini, 'gemini-4-carbon' || 'gemini-4-argon') => [
        'low',
        'medium',
        'high',
      ],
      _ => <String>[],
    };
    return CatalogModel(
      config.model,
      entry?.name ?? config.name,
      levels: levels,
      defaultLevel: entry?.defaultLevel,
      thinking: entry?.thinking,
    );
  }

  Future<void> rememberEffort(ModelConfig model, String? effort) =>
      _queue.run(() async {
        if (resolve(model) == null) {
          throw const AppError(AppErrorCode.preferencesChanged);
        }
        if (effort != null && !ModelConfig.validEffort(effort)) {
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
    final key = keyFor(config);
    if (key == null) throw const AppError(AppErrorCode.credentialMissing);
    final entries = await (catalogClient ?? const ModelCatalogClient()).fetch(
      config,
      key,
    );
    if (_disposed ||
        _current(config.id).fingerprint != config.fingerprint ||
        keyFor(config) != key) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    _catalogs[config.id] = entries;
    _notify();
    return entries;
  }

  final PreferencesStore store;
  final CredentialVault vault;
  final _queue = WorkspaceQueue();
  Preferences _value = Preferences();
  final _keys = <String, (String, String)>{};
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
    final key = keyFor(config);
    if (key == null) throw const AppError(AppErrorCode.credentialMissing);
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
      recordResult(config, key, success: result.model == config.model);
    } on AppError catch (e) {
      if (_disposed || _probes[scope] != probe) return;
      probe._error = e.code;
      recordResult(config, key, success: false);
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
    _value = await store.load();
    _notify();
  });
  Future<void> _save(Preferences next) async {
    await store.save(next);
    _value = next;
    _notify();
  }

  Future<void> setDisplay({String? language, bool? cards}) => _queue.run(
    () => _save(
      Preferences(
        language: language ?? _value.language,
        cards: cards ?? _value.cards,
        models: _value.models,
        defaultModel: _value.defaultModel,
        efforts: _value.efforts,
      ),
    ),
  );
  Preferences _models(
    List<ModelConfig> list, {
    String? selected,
    Map<String, String>? efforts,
  }) => Preferences(
    language: _value.language,
    cards: _value.cards,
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
        .where((m) => m.provider == provider)
        .firstOrNull;
    if (existing != null) return existing.id;
    final config = modelPreset(provider);
    await _save(_models([..._value.models, config]));
    return config.id;
  });
  Future<void> put(ModelConfig config) => _queue.run(() async {
    final old = _value.models.where((m) => m.id == config.id).firstOrNull;
    final sameScope = old?.scope.reference == config.scope.reference;
    var next = config.withCredential(
      sameScope && old?.credentialReference != null,
    );
    // Delete only this owned scope before detaching it; failure preserves config.
    if (old != null && !sameScope && old.credentialReference != null) {
      await vault.forget(old.scope);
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
    if (config.credentialReference != null) await vault.forget(config.scope);
    await _save(_models(_value.models.where((m) => m.id != id).toList()));
    _keys.remove(id);
    _catalogs.remove(id);
    _clearVerification(id);
    _notify();
  });
  ModelConnection connection(ModelConfig config) => keyFor(config) == null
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

  static void _validateKey(String key) {
    if (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key)) {
      throw const AppError(AppErrorCode.credentialInvalid);
    }
  }

  Future<void> authorize(
    ModelConfig expected,
    String key, {
    required bool remember,
  }) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    _validateKey(key);
    if (remember) {
      await vault.remember(config.scope, {'apiKey': key});
      await _save(
        _models([
          for (final item in _value.models)
            item.id == config.id ? item.withCredential(true) : item,
        ]),
      );
    }
    _catalogs.remove(config.id);
    _keys[config.id] = (config.scope.reference, key);
    _clearVerification(config.id);
    _notify();
  });
  Future<void> loadCredential(ModelConfig expected) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    final data = await vault.read(config.scope);
    if (data == null) throw const AppError(AppErrorCode.credentialMissing);
    final key = data['apiKey'] ?? '';
    _validateKey(key);
    _catalogs.remove(config.id);
    _keys[config.id] = (config.scope.reference, key);
    _clearVerification(config.id);
    _notify();
  });
  Future<void> forgetCredential(ModelConfig expected) => _queue.run(() async {
    final config = _current(expected.id);
    if (config.scope.reference != expected.scope.reference) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    await vault.forget(config.scope);
    _catalogs.remove(config.id);
    _keys.remove(config.id);
    _clearVerification(config.id);
    _notify();
    await _save(
      _models([
        for (final item in _value.models)
          item.id == config.id ? item.withCredential(false) : item,
      ]),
    );
  });

  /// Called only after a transport result, and ignored after edits/reauthorization.
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
  }) {
    if (resolve(expected) == null || keyFor(expected) != usedKey) {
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
    _keys.clear();
    super.dispose();
  }
}
