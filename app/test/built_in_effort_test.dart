import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

class _Registry extends ModelRegistry {
  _Registry() : super(PreferencesStore(File('unused.json')));
  List<CatalogModel> catalog = [];

  @override
  List<CatalogModel> catalogFor(ModelConfig config) => catalog;
}

void main() {
  const deepseek = ['none', 'low', 'high', 'max'];
  const gemini = ['low', 'medium', 'high'];
  const extended = ['low', 'medium', 'high', 'xhigh'];
  const expected = {
    (ModelProvider.deepseek, 'deepseek-flash'): deepseek,
    (ModelProvider.deepseek, 'deepseek-v4-flash'): deepseek,
    (ModelProvider.deepseek, 'deepseek-v4-flash-vision-exp'): deepseek,
    (ModelProvider.deepseek, 'deepseek-v4-pro'): deepseek,
    (ModelProvider.openai, 'gpt-6-luna'): [
      'none',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
    ],
    (ModelProvider.gemini, 'gemini-4-hydrogen'): extended,
    (ModelProvider.gemini, 'gemini-4-neon'): extended,
    (ModelProvider.gemini, 'gemini-4-carbon'): gemini,
    (ModelProvider.gemini, 'gemini-4-argon'): gemini,
  };
  late _Registry registry;
  setUp(() => registry = _Registry());
  tearDown(() => registry.dispose());

  test('every built-in model and alias has an independent expectation', () {
    expect(ModelRegistry.builtInEffortModels, unorderedEquals(expected.keys));
  });

  for (final entry in expected.entries) {
    final (provider, id) = entry.key;
    test(
      '$id resolves exact ordered levels and respects catalog precedence',
      () {
        final config = modelPreset(provider).withModel(id, id);
        expect(registry.metadata(config).levels, orderedEquals(entry.value));
        registry.catalog = [CatalogModel(id, 'Catalog name', thinking: true)];
        expect(registry.metadata(config).levels, orderedEquals(entry.value));
        expect(registry.metadata(config).name, 'Catalog name');

        registry.catalog = [
          CatalogModel(
            id,
            id,
            levels: ['vendor-b', 'vendor-a'],
            defaultLevel: 'vendor-a',
          ),
        ];
        expect(registry.metadata(config).levels, ['vendor-b', 'vendor-a']);
        expect(registry.metadata(config).defaultLevel, 'vendor-a');
        registry.catalog = [CatalogModel(id, id, thinking: false)];
        expect(registry.metadata(config).levels, isEmpty);
        expect(registry.supportsEffort(config, 'high'), isFalse);
      },
    );
  }

  test('unknown models, mismatched providers, protocols and hosts get no built-in levels', () {
    final deepseek = modelPreset(ModelProvider.deepseek);
    final openai = modelPreset(ModelProvider.openai);
    for (final config in [
      deepseek.withModel('unknown', 'Unknown'),
      deepseek.withModel(openai.model, openai.name),
      for (final base in [deepseek, openai])
        ModelConfig(
          id: base.id,
          provider: base.provider,
          name: base.name,
          model: base.model,
          endpoint: base.endpoint,
          protocol: base == deepseek
              ? ModelProtocol.responses
              : ModelProtocol.chatCompletions,
        ),
      ModelConfig(
        id: deepseek.id,
        provider: deepseek.provider,
        name: deepseek.name,
        model: deepseek.model,
        endpoint: 'https://example.invalid',
        protocol: deepseek.protocol,
      ),
    ]) {
      expect(registry.metadata(config).levels, isEmpty);
      expect(registry.supportsEffort(config, 'custom-value'), isTrue);
    }
  });
}
