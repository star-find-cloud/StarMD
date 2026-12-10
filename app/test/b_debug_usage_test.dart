import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/debug_usage.dart';
import 'package:starmd/models/model_config.dart';

void main() {
  test('W90 meter is off outside the manual workspace and filters models', () {
    expect(DebugUsage.active, isNull);
    ModelConfig model({
      String name = 'deepseek-flash',
      String host = 'api.deepseek.com',
      ModelProvider provider = ModelProvider.deepseek,
    }) => ModelConfig(
      id: ModelConfig.newId(),
      name: 'Synthetic',
      model: name,
      provider: provider,
      endpoint: 'https://$host/',
      protocol: ModelProtocol.chatCompletions,
    );
    expect(DebugUsage.covers(model()), isTrue);
    expect(DebugUsage.covers(model(name: 'other')), isFalse);
    expect(DebugUsage.covers(model(host: 'other.invalid')), isFalse);
    expect(DebugUsage.covers(model(provider: ModelProvider.custom)), isFalse);
  });

  test('tool rounds count once, even on repeated or reordered usage', () {
    final meter = DebugUsage();
    addTearDown(meter.dispose);
    final first = meter.begin();
    final second = meter.begin();
    expect(meter.value, (requests: 2, input: 0, total: 0, unknown: 2));
    second(20, 27);
    second(20, 27);
    first(10, 14);
    meter.begin()(26, 33);
    expect(meter.value, (requests: 3, input: 56, total: 74, unknown: 0));
  });

  test('cancelled, missing or inconsistent counts stay unknown', () {
    final meter = DebugUsage();
    addTearDown(meter.dispose);
    meter.begin();
    meter.begin()(null, 4);
    meter.begin()(7, null);
    meter.begin()(7, 2);
    meter.begin()(-1, 2);
    meter.begin()(0, 0);
    meter.begin()(17, 22);
    expect(meter.value, (requests: 7, input: 17, total: 22, unknown: 6));
  });
}
