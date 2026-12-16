import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

/// Inject only the operating system socket outcome; request construction,
/// classification, retry policy and durable settlement are the real module.
class _FailedSocketClient implements HttpClient {
  _FailedSocketClient(this.error);
  final SocketException error;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async => throw error;

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final (
    routeErrno,
    refusalErrno,
    dnsErrno,
  ) = switch (Platform.operatingSystem) {
    'windows' => (10051, 10061, 11002),
    'macos' || 'ios' => (51, 61, 2),
    'android' => (101, 111, 2),
    _ => (101, 111, -3),
  };

  Future<({int attempts, List<Duration> delays, List<Object?> codes})> run(
    int Function(int attempt) errorCode,
  ) async {
    final directory = await Directory.systemTemp.createTemp('socket-retry-');
    addTearDown(() => directory.delete(recursive: true));
    final store = await OpenCodeSessionStore.open(
      File('${directory.path}/session.db'),
    );
    addTearDown(store.close);
    const id = 'session';
    store.create(sessionId: id, workspaceId: 'fixture');
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'socket fixture',
      model: 'synthetic',
      endpoint: 'https://model.invalid/v1',
      protocol: ModelProtocol.responses,
    );
    final reported = <Object>[];
    final waits = <Duration>[];
    var now = DateTime.utc(2026);
    var attempts = 0;
    final transport = OpenCodeModelTransport(
      authorize: (_) => (config: model, key: 'synthetic-fixture-key'),
      clientFactory: () {
        attempts++;
        return _FailedSocketClient(
          SocketException(
            'fixture socket error, message must not be parsed',
            osError: OSError('fixture errno', errorCode(attempts)),
          ),
        );
      },
    );
    final runner = OpenCodeSessionRunner(
      store,
      stream: transport.stream,
      select: (_) => const SessionRunnerSelection(
        agent: 'build',
        model: SessionModelRef(providerId: 'custom', id: 'synthetic'),
      ),
      executeTool: (_) => throw StateError('No tools in this request'),
      clock: () => now,
      retryRandom: () => .5,
      retryWait: (delay) async {
        waits.add(delay);
        now = now.add(delay);
      },
    );
    final coordinator = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => reported.add(error),
    );
    addTearDown(coordinator.close);
    await store.prompt(sessionId: id, prepare: (_) => {'text': 'fixture'});
    await coordinator.awaitIdle(id);
    expect(reported, isEmpty);
    expect(store.executionSummary(id).outcome, SessionExecutionOutcome.failed);
    final codes = store
        .events(id)
        .where((event) => event.kind == SessionEventKind.retryScheduled)
        .map((event) => (event.data['error'] as Map)['code'])
        .toList();
    expect(codes, hasLength(waits.length));
    return (attempts: attempts, delays: waits, codes: codes);
  }

  // core/src/model-retry.ts:38–88: unreachable and refusal budgets differ.
  test(
    'network unreachable retries past ten within a one hour window',
    () async {
      final result = await run((_) => routeErrno);
      expect(result.attempts, greaterThan(11));
      expect(
        result.delays,
        everyElement(lessThanOrEqualTo(const Duration(seconds: 30))),
      );
      final total = result.delays.fold(
        Duration.zero,
        (sum, delay) => sum + delay,
      );
      expect(total, greaterThanOrEqualTo(const Duration(hours: 1)));
      expect(total, lessThan(const Duration(hours: 1, seconds: 30)));
      expect(result.codes, everyElement('ENETUNREACH'));
    },
  );

  test(
    'DNS temporary failure enters the same independent retry budget',
    () async {
      final result = await run((_) => dnsErrno);
      expect(result.attempts, greaterThan(11));
      expect(result.codes, everyElement('EAI_AGAIN'));
    },
  );

  test('an active connection refusal uses the ordinary budget', () async {
    final result = await run((_) => refusalErrno);
    expect(result.attempts, 11);
    expect(result.delays, hasLength(10));
    expect(
      result.delays,
      everyElement(lessThanOrEqualTo(const Duration(seconds: 10))),
    );
    expect(result.codes, everyElement('ECONNREFUSED'));
  });

  test('unreachable attempts do not spend the ordinary budget', () async {
    final result = await run(
      (attempt) => attempt <= 12 ? routeErrno : refusalErrno,
    );
    expect(result.attempts, 23);
    expect(result.codes.take(12), everyElement('ENETUNREACH'));
    expect(result.codes.skip(12), everyElement('ECONNREFUSED'));
    expect(result.delays[12], const Duration(seconds: 2));
  });
}
