// OpenCode v2.5.0 core/src/session/{compaction,history,runner/llm}.ts.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';

const _id = 'mode-fixture';
const _active = SessionModelRef(providerId: 'openai', id: 'active');
const _alternate = SessionModelRef(providerId: 'anthropic', id: 'summarizer');
const _summary = '## Objective\n- Preserve the requested work.';
const _checkpoint = SessionModelMessage(
  role: 'assistant',
  content: [
    {
      'type': 'compaction',
      'provider': 'openai',
      'id': 'cmp_fixture',
      'encrypted': 'opaque-fixture',
    },
  ],
);

Iterable<SessionStreamEvent> _reply(String text, {int? input, num cost = 0}) =>
    [
      const SessionTextStart(id: 'text'),
      SessionTextDelta(id: 'text', text: text),
      const SessionTextEnd(id: 'text'),
      SessionModelFinish(
        reason: 'stop',
        usage: input == null ? null : {'input': input},
        cost: cost,
      ),
    ];

Iterable<Map<String, Object?>> _parts(SessionRunnerRequest request) =>
    request.messages.expand((message) => message.content);

String _text(SessionRunnerRequest request) =>
    _parts(request)
        .where((part) => part['type'] == 'text')
        .map((part) => part['text'] as String)
        .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File database;
  late DateTime now;
  late OpenCodeSessionStore store;
  late List<SessionRunnerRequest> requests;
  late List<Object> lifecycleErrors;
  SessionRunCoordinator? coordinator;

  DateTime clock() => now;

  setUp(() async {
    now = DateTime.utc(2026, 12, 1);
    dir = await Directory.systemTemp.createTemp('starmd-compaction-modes-');
    database = File(p.join(dir.path, 'history.sqlite3'));
    store = await OpenCodeSessionStore.open(database, clock: clock);
    store.create(sessionId: _id, workspaceId: 'workspace');
    requests = [];
    lifecycleErrors = [];
  });

  tearDown(() async {
    await coordinator?.close();
    coordinator = null;
    store.close();
    await dir.delete(recursive: true);
    expect(lifecycleErrors, isEmpty);
  });

  void bind(
    SessionModelStream stream, {
    required SessionCompactionSettings settings,
    SessionModelRef model = _active,
    SessionNativeCompactor? compact,
    SessionResolveCompactionModel? resolve,
  }) {
    final runner = OpenCodeSessionRunner(
      store,
      stream: (request) {
        requests.add(request);
        return stream(request);
      },
      select: (_) => SessionRunnerSelection(
        agent: 'build',
        model: model,
        system: const [],
        tools: const [],
        compaction: settings,
      ),
      clock: clock,
      nativeCompaction: compact,
      resolveCompactionModel: resolve,
    );
    coordinator = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycleErrors.add(error),
    );
  }

  Future<void> turn(String text) async {
    await store.prompt(
      sessionId: _id,
      delivery: SessionDelivery.steer,
      resume: false,
      prepare: (_) => {'text': text},
    );
    await coordinator!.run(_id);
  }

  Future<void> manual() async {
    store.enqueueCompaction(_id, resume: false);
    await coordinator!.run(_id);
  }

  Future<void> reopen() async {
    await coordinator!.close();
    coordinator = null;
    store.close();
    store = await OpenCodeSessionStore.open(database, clock: clock);
  }

  List<SessionMessage> checkpoints() => store
      .messages(_id)
      .where((message) => message.kind == SessionMessageKind.compaction)
      .toList();

  test(
    'default precompute holds a real cached-prefix summary until due',
    () async {
      final summaryRequest = Completer<SessionRunnerRequest>();
      final finishSummary = Completer<void>();
      var primary = 0;
      bind((request) async* {
        if (request.toolsDisabled) {
          summaryRequest.complete(request);
          await Future.any([
            finishSummary.future,
            request.cancellation.whenInterrupted,
          ]);
          request.cancellation.check();
          yield* Stream.fromIterable(_reply(_summary, input: 350, cost: 0.25));
        } else {
          final i = ++primary;
          yield* Stream.fromIterable(
            _reply(
              'primary-$i',
              input: switch (i) {
                1 => 40000,
                2 => 68000,
                _ => 500,
              },
            ),
          );
        }
      }, settings: const SessionCompactionSettings(contextWindow: 100000));
      await turn('first user');
      await turn('second user');
      final background = await summaryRequest.future;
      expect(_text(background), contains('first user'));
      expect(_text(background), contains('primary-1'));
      expect(_text(background), contains('second user'));
      expect(_text(background), isNot(contains('primary-2')));
      expect(checkpoints(), isEmpty);
      expect(store.executionActive(_id), isFalse);
      final kept = store
          .messages(_id)
          .lastWhere((message) => message.kind == SessionMessageKind.assistant);

      final needCompaction = turn('newest user ${'x' * 68000}');
      // Wait until the actual runner opens the compaction before unblocking the
      // held provider stream. Its regular request cannot be issued beforehand.
      for (var i = 0; i < 200 && checkpoints().isEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(primary, 2);
      expect(checkpoints().single.payload['status'], 'running');
      finishSummary.complete();
      await needCompaction;

      expect(requests.where((request) => request.toolsDisabled), [background]);
      expect(_text(requests.last), contains(_summary));
      expect(_text(requests.last), contains('primary-2'));
      expect(_text(requests.last), contains('newest user'));
      expect(_text(requests.last), isNot(contains('first user')));
      expect(checkpoints().single.payload['keepID'], kept.id);
      expect(checkpoints().single.payload['status'], 'completed');
      final billed = store
          .events(_id)
          .where((event) => event.kind == SessionEventKind.compactionUsage)
          .single;
      expect(billed.data['cost'], 0.25);
      expect(billed.data['background'], true);
      expect(checkpoints().single.payload['cost'], 0.25);
    },
  );

  test(
    'stale cache suppresses precompute and idle shutdown cancels active work',
    () async {
      var primary = 0;
      final started = Completer<SessionRunnerRequest>();
      final stopped = Completer<SessionInterruptionReason>();
      bind((request) async* {
        if (request.toolsDisabled) {
          started.complete(request);
          stopped.complete(await request.cancellation.whenInterrupted);
          request.cancellation.check();
        } else {
          final i = ++primary;
          if (i == 2) now = now.add(const Duration(minutes: 5));
          yield* Stream.fromIterable(
            _reply('primary-$i', input: i == 1 ? 40000 : 68000),
          );
        }
      }, settings: const SessionCompactionSettings(contextWindow: 100000));
      await turn('cold first');
      await turn('response whose real prompt cache expired');
      await Future<void>.delayed(Duration.zero);
      expect(started.isCompleted, isFalse);
      await turn('fresh third request updates the provider cache');
      await started.future;
      await coordinator!.close();
      expect(await stopped.future, SessionInterruptionReason.shutdown);
      expect(checkpoints(), isEmpty);
      expect(requests.where((request) => request.toolsDisabled), hasLength(1));
    },
  );

  test('a catalog-configured compaction model changes only the real summary request', () async {
    final resolutions = <(String, SessionModelRef)>[];
    bind(
      (request) => Stream.fromIterable(
        _reply(request.toolsDisabled ? _summary : 'primary answer'),
      ),
      settings: const SessionCompactionSettings(auto: false),
      resolve: (id, active) {
        resolutions.add((id, active));
        return const SessionCompactionModel(
          _alternate,
          contextWindow: 32000,
          outputLimit: 2048,
          effort: 'low',
        );
      },
    );
    await turn('first user message');
    await manual();
    await turn('after compaction');
    expect(resolutions, [(_id, _active)]);
    expect(requests.map((request) => request.model.id), [
      'active',
      'summarizer',
      'active',
    ]);
    expect(requests[1].toolsDisabled, isTrue);
    expect(requests[1].outputTokens, 2048);
    expect(requests[1].effort, 'low');
    expect(
      checkpoints().single.payload['model'],
      containsPair('id', 'summarizer'),
    );
    expect(_text(requests.last), contains(_summary));
  });

  for (final mode in SessionNativeCompactionMode.values) {
    test(
      '${mode.name} stores native provider windows and replays only on the same model',
      () async {
        final native = <SessionRunnerRequest>[];
        final modes = <SessionNativeCompactionMode>[];
        final providerUser = const SessionModelMessage(
          role: 'user',
          content: [
            {'type': 'text', 'text': 'provider retained window'},
          ],
        );
        bind(
          (_) => Stream.fromIterable(_reply('old primary reply')),
          settings: SessionCompactionSettings(auto: false, nativeMode: mode),
          resolve: (_, _) => throw StateError(
            'Native compaction must not select the alternate agent model',
          ),
          compact: (request, mechanism) async {
            native.add(request);
            modes.add(mechanism);
            return (
              messages: [
                if (mechanism == SessionNativeCompactionMode.endpoint)
                  providerUser,
                _checkpoint,
              ],
              usage: {'input': 100, 'output': 5},
              cost: 0.4,
            );
          },
        );
        await turn('real original user');
        await manual();
        expect(requests, hasLength(1));
        expect(modes, [mode]);
        expect(_text(native.single), contains('real original user'));
        expect(_text(native.single), contains('old primary reply'));
        expect(_text(native.single), isNot(contains('structured summary')));
        expect(checkpoints().single.payload, containsPair('summary', ''));
        expect(checkpoints().single.payload, containsPair('cost', 0.4));
        await reopen();

        bind(
          (_) => Stream.fromIterable(_reply('same-model answer')),
          settings: const SessionCompactionSettings(auto: false),
        );
        await turn('new prompt after reopen');
        final wire = _parts(requests.last)
            .where((part) => part['type'] == 'compaction');
        expect(wire.single, containsPair('encrypted', 'opaque-fixture'));
        final retained = mode == SessionNativeCompactionMode.endpoint
            ? 'provider retained window'
            : 'real original user';
        expect(_text(requests.last), contains(retained));
        expect(_text(requests.last), isNot(contains('old primary reply')));
        await reopen();

        bind(
          (_) => Stream.fromIterable(_reply('another model answer')),
          settings: const SessionCompactionSettings(auto: false),
          model: const SessionModelRef(providerId: 'openai', id: 'different'),
        );
        await turn('model switched');
        expect(
          _parts(requests.last).where((part) => part['type'] == 'compaction'),
          isEmpty,
        );
        expect(_text(requests.last), contains('real original user'));
        expect(_text(requests.last), contains('old primary reply'));
        expect(
          store
              .messages(_id)
              .where((message) => message.kind == SessionMessageKind.user),
          hasLength(3),
        );
      },
    );
  }
}
