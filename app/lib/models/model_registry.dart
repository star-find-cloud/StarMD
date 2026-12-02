import 'package:flutter/foundation.dart';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../files/document_store.dart';
import 'model_config.dart';
import 'model_catalog.dart';
import 'preferences_store.dart';

/// Owns preferences and session-only keys. UI owns neither secret persistence
/// nor connection truth. Every mutation is serialized and persisted first.
class ModelRegistry extends ChangeNotifier {
  ModelRegistry(
    this.store, {
    this.vault = const CredentialVault(),
    this.catalogClient = const ModelCatalogClient(),
  });
  final ModelCatalogClient catalogClient;
  final _catalogs = <String, List<CatalogModel>>{};
  List<CatalogModel> catalogFor(ModelConfig config) =>
      _catalogs[config.id] ?? const [];

  Future<List<CatalogModel>> refreshCatalog(ModelConfig expected) async {
    final config = _current(expected.id);
    if (config.fingerprint != expected.fingerprint) {
      throw const AppError(AppErrorCode.preferencesChanged);
    }
    final key = keyFor(config);
    if (key == null) throw const AppError(AppErrorCode.credentialMissing);
    final entries = await catalogClient.fetch(config, key);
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
  bool _disposed = false;
  Preferences get value => _value;
  ModelConfig? get selected =>
      _value.models.where((m) => m.id == _value.defaultModel).firstOrNull;
  void _notify() {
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
      ),
    ),
  );
  Preferences _models(List<ModelConfig> list, {String? selected}) =>
      Preferences(
        language: _value.language,
        cards: _value.cards,
        models: list,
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
    if (old?.fingerprint != config.fingerprint) _verified.remove(config.id);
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
    _verified.remove(id);
    _notify();
  });
  ModelConnection connection(ModelConfig config) => keyFor(config) == null
      ? ModelConnection.needsAuthorization
      : (_verified[config.id] ?? ModelConnection.needsVerification);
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
    _verified.remove(config.id);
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
    _verified.remove(config.id);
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
    _verified.remove(config.id);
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
    final current = _value.models.where((m) => m.id == expected.id).firstOrNull;
    if (current?.fingerprint != expected.fingerprint ||
        keyFor(expected) != usedKey) {
      return;
    }
    _verified[expected.id] = success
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
