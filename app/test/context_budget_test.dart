import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

ModelConfig _model({int? contextTokens}) => ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Gateway',
  model: 'unknown-model',
  endpoint: 'https://example.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
  contextTokens: contextTokens,
);

Matcher _failure(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('AG04 estimate', () {
    test('CJK and ASCII text is not over-estimated threefold', () {
      for (final text in [
        'StarMD 是一款 Markdown 编辑器。\n' * 200,
        'plain ascii words and punctuation.\n' * 200,
        '中文' * 2000,
      ]) {
        final payload = {'role': 'user', 'content': text};
        final encoded = jsonEncode(payload);
        var units = 0, wide = 0;
        for (var i = 0; i < encoded.length; i++) {
          units++;
          if (encoded.codeUnitAt(i) >= 0x80) wide++;
        }
        final tokens = const ContextBudget(32768).estimate(payload);
        // ASCII allows three characters per token, every other unit is one.
        expect(tokens, wide + (units - wide + 2) ~/ 3, reason: text);
        final bytes = utf8.encode(encoded).length;
        // The former estimate was one token per UTF-8 byte.
        expect(tokens, lessThan(bytes ~/ 2), reason: text);
        expect(tokens, greaterThanOrEqualTo(bytes ~/ 3 - 1));
      }
    });

    test('the 2 MiB body limit measures real bytes, not estimates', () {
      final cjk = {'role': 'user', 'content': '字' * 800000};
      final encoded = jsonEncode(cjk);
      final bytes = utf8.encode(encoded).length;
      expect(ContextBudget.wireBytes(encoded), bytes);
      final million = ContextBudget.forModel(1000000);
      // The tokens fit a 1M window while the body exceeds the transport cap.
      expect(million.estimate(cjk), lessThan(million.inputTokens));
      expect(
        ContextBudget.wireBytes(encoded),
        greaterThan(ModelHttpTransport.maxRequestBytes),
      );
      final small = {'role': 'user', 'content': 'x' * 1000};
      expect(
        ContextBudget.wireBytes(jsonEncode(small)),
        utf8.encode(jsonEncode(small)).length,
      );
    });
  });

  group('AG04 budget', () {
    test('an unknown model falls back to a 32K window', () {
      expect(ContextBudget.defaultWindowTokens, 32768);
      expect(ContextBudget.forModel(null).windowTokens, 32768);
      expect(ContextBudget.forModel(65536).windowTokens, 65536);
    });

    test('the output reserve scales with the window', () {
      for (final (window, reserve) in [
        (8192, 2048),
        (16384, 2048),
        (32768, 3277),
        (40960, 4096),
        (131072, 4096),
        (1000000, 4096),
      ]) {
        final budget = ContextBudget(window);
        expect(budget.responseTokens, reserve, reason: 'window $window');
        expect(budget.inputTokens, window - reserve);
      }
      final fixed = ContextBudget(16384, outputTokens: 1000);
      expect(fixed.responseTokens, 1000);
      expect(fixed.inputTokens, 15384);
    });
  });

  group('AG04 declared window', () {
    test('contextTokens round-trips and old records stay valid', () {
      final model = _model(contextTokens: 65536);
      expect(model.toJson()['contextTokens'], 65536);
      expect(ModelConfig.fromJson(model.toJson()).contextTokens, 65536);
      final legacy = _model().toJson()..remove('contextTokens');
      expect(legacy, isNot(contains('contextTokens')));
      final restored = ModelConfig.fromJson(legacy);
      expect(restored.contextTokens, isNull);
      expect(restored.toJson(), isNot(contains('contextTokens')));
      for (final valid in [4096, 10000000]) {
        expect(_model(contextTokens: valid).contextTokens, valid);
      }
      for (final invalid in [4095, 10000001, -1]) {
        expect(
          () => _model(contextTokens: invalid),
          throwsA(_failure(AppErrorCode.invalidInput)),
        );
      }
      expect(
        _model(contextTokens: 65536).withCredential(false).contextTokens,
        65536,
      );
      expect(
        _model(contextTokens: 65536).withCredential(true).contextTokens,
        65536,
      );
      expect(
        _model(contextTokens: 65536).withModel('other', 'Other').contextTokens,
        65536,
      );
    });

    test('a declared window survives a reload of the settings file', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final file = File('${fixture.container.path}/settings.json');
      final first = ModelRegistry(PreferencesStore(file));
      await first.load();
      await first.put(_model(contextTokens: 8192));
      first.dispose();
      final second = ModelRegistry(PreferencesStore(file));
      await second.load();
      addTearDown(second.dispose);
      expect(second.value.models.single.contextTokens, 8192);
    });
  });

  // Ordinary-chat routing, overflow and replay now use the fixed OpenCode
  // model request and compaction tests. This remains the explicit-audit budget.
}
