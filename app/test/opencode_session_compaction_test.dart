import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';

const _session = 'compaction-fixture';
const _model = SessionModelRef(providerId: 'openai', id: 'fixture');
const _tool = SessionModelTool(
  name: 'write',
  description: 'Fixture write',
  parameters: {},
);
const _overflow = SessionModelStreamException(
  kind: SessionModelErrorKind.contextOverflow,
  message: 'Context limit exceeded',
);
const _summary = '## Objective\n- Continue the actual work.';
const _usage = {
  'input': 7,
  'output': 2,
  'reasoning': 1,
  'cache': {'read': 3, 'write': 1},
};

Iterable<SessionStreamEvent> _text(
  String text, {
  Map<String, Object?>? usage,
  num cost = 0,
}) => [
  const SessionTextStart(id: 'text'),
  SessionTextDelta(id: 'text', text: text),
  const SessionTextEnd(id: 'text'),
  SessionModelFinish(reason: 'stop', usage: usage, cost: cost),
];

String _body(SessionRunnerRequest request) => request.messages
    .expand((message) => message.content)
    .where((part) => part['type'] == 'text')
    .map((part) => part['text'] as String)
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late File path;
  late OpenCodeSessionStore store;
  SessionRunCoordinator? coordinator;
  late List<SessionRunnerRequest> requests;
  late List<Object> lifecycleFailures;
  late int effects;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('starmd-compaction-');
    path = File(p.join(tmp.path, 'session.sqlite3'));
    store = await OpenCodeSessionStore.open(path);
    store.create(sessionId: _session, workspaceId: 'fixture');
    requests = [];
    lifecycleFailures = [];
    effects = 0;
  });

  tearDown(() async {
    await coordinator?.close();
    coordinator = null;
    store.close();
    await tmp.delete(recursive: true);
    expect(lifecycleFailures, isEmpty);
  });

  void bind(
    Stream<SessionStreamEvent> Function(SessionRunnerRequest) stream, {
    SessionCompactionSettings settings = const SessionCompactionSettings(),
  }) {
    final runner = OpenCodeSessionRunner(
      store,
      stream: (request) {
        requests.add(request);
        return stream(request);
      },
      select: (_) => SessionRunnerSelection(
        agent: 'build',
        model: _model,
        system: const [],
        tools: const [_tool],
        compaction: settings,
      ),
      executeTool: (_) {
        effects++;
        return const SessionLocalToolResult(
          content: [
            {'type': 'text', 'text': 'completed write evidence'},
          ],
        );
      },
      retryWait: (_) async {},
    );
    coordinator = SessionRunCoordinator(
      store,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycleFailures.add(error),
    );
  }

  Future<SessionAdmission> prompt(
    String text, {
    SessionDelivery delivery = SessionDelivery.steer,
  }) => store.prompt(
    sessionId: _session,
    delivery: delivery,
    resume: false,
    prepare: (_) => {'text': text},
  );

  Future<void> reopen() async {
    await coordinator?.close();
    coordinator = null;
    store.close();
    store = await OpenCodeSessionStore.open(path);
  }

  List<SessionMessage> checkpoints() => store
      .messages(_session)
      .where((entry) => entry.kind == SessionMessageKind.compaction)
      .toList();

  SessionAdmission manual({String? id, bool resume = false}) =>
      store.enqueueCompaction(_session, inputId: id, resume: resume);

  test(
    'manual controls retain a recent reference, nudge once and survive reopen',
    () async {
      const settings = SessionCompactionSettings(
        contextWindow: 100000,
        keep: 15,
        auto: false,
      );
      var summaries = 0;
      bind((request) async* {
        if (request.toolsDisabled) {
          summaries++;
          if (summaries == 1) {
            yield const SessionToolCall(
              id: 'do-not-run',
              name: 'write',
              input: {'path': 'generated.md'},
            );
            yield* Stream.fromIterable(
              _text('not a template', usage: _usage, cost: 1),
            );
          } else {
            yield* Stream.fromIterable(_text(_summary, usage: _usage, cost: 2));
          }
        } else {
          yield* Stream.fromIterable(_text('recent reply'));
        }
      }, settings: settings);
      final old = await prompt('old content not retained verbatim');
      await coordinator!.run(_session);
      const instruction =
          '<system-update>Keep the active file convention.</system-update>';
      store.recordSynthetic(
        _session,
        instruction,
        metadata: const {
          'instruction': {
            'paths': ['AGENTS.md'],
          },
        },
      );
      final recent = await prompt('recent question');
      await coordinator!.run(_session);
      final control = manual();
      expect(store.inbox(_session), isEmpty);
      await coordinator!.run(_session);

      expect(summaries, 2);
      expect(effects, 0);
      expect(_body(requests[2]), contains('old content not retained verbatim'));
      expect(
        _body(requests[3]),
        contains('did not fill in the required summary template'),
      );
      final checkpoint = checkpoints().single;
      expect(checkpoint.id, control.id);
      expect(checkpoint.payload, containsPair('keepID', recent.id));
      expect(checkpoint.payload, containsPair('status', 'completed'));
      expect(checkpoint.payload, containsPair('summary', _summary));
      expect(checkpoint.payload, containsPair('cost', 3));
      expect(checkpoint.payload['usage'], {
        'input': 14,
        'output': 4,
        'reasoning': 2,
        'cache': {'read': 6, 'write': 2},
      });
      expect(
        store
            .messages(_session)
            .where((e) => e.kind == SessionMessageKind.user)
            .map((e) => e.id),
        [old.id, recent.id],
      );
      expect(
        store
            .events(_session)
            .where((e) => e.kind == SessionEventKind.toolCalled),
        isEmpty,
      );

      await reopen();
      requests.clear();
      bind(
        (request) => Stream.fromIterable(
          _text(
            request.toolsDisabled
                ? '## Objective\n- Updated.'
                : 'post-checkpoint reply',
          ),
        ),
        settings: settings,
      );
      await prompt('new question');
      await coordinator!.run(_session);
      final after = _body(requests.single);
      expect(
        requests.single.messages.first.content.single['text'],
        instruction,
      );
      expect(after, contains('<conversation-checkpoint>'));
      expect(after, contains('<recent-context>\n[User]: recent question'));
      expect(after, contains('[Assistant]: recent reply'));
      expect(after, contains('new question'));
      expect(after, isNot(contains('old content not retained verbatim')));

      expect(manual(id: control.id, resume: true).id, control.id);
      await coordinator!.awaitIdle(_session);
      expect(requests, hasLength(1));
      final update = manual();
      await coordinator!.run(_session);
      expect(_body(requests.last), contains('Update the existing checkpoint'));
      expect(_body(requests.last), contains(_summary));
      expect(checkpoints().map((entry) => entry.id), [control.id, update.id]);

      // Compaction never deletes history or substitutes for a rewind boundary.
      await store.stageRevert(_session, recent.id);
      expect(checkpoints(), isEmpty);
      expect(
        store
            .messages(_session)
            .where((message) => message.kind == SessionMessageKind.user)
            .single
            .id,
        old.id,
      );
      await store.clearRevert(_session);
      await coordinator!.awaitIdle(_session);
      expect(checkpoints(), hasLength(2));
    },
  );

  test('automatic compaction includes provider usage and rebuilds the primary step once', () async {
    const settings = SessionCompactionSettings(
      contextWindow: 100000,
      keep: 0,
      background: false,
    );
    bind(
      (request) => Stream.fromIterable(
        request.toolsDisabled
            ? _text(_summary)
            : _text(
                'normal reply',
                usage: const {
                  'input': 75000,
                  'output': 1000,
                  'reasoning': 0,
                  'cache': {'read': 7000, 'write': 1000},
                },
              ),
      ),
      settings: settings,
    );
    await prompt('first turn');
    await coordinator!.run(_session);
    expect(requests.single.toolsDisabled, isFalse);
    await prompt('latest request');
    await coordinator!.run(_session);

    expect(requests.map((request) => request.toolsDisabled), [
      false,
      true,
      false,
    ]);
    expect(requests[1].outputTokens, inInclusiveRange(1024, 16000));
    expect(_body(requests.last), contains(_summary));
    expect(_body(requests.last), isNot(contains('first turn')));
    final checkpoint = checkpoints().single;
    expect(checkpoint.payload['trigger'], 'auto');
    expect(checkpoint.payload['status'], 'completed');
    expect(
      store
          .events(_session)
          .where((e) => e.kind == SessionEventKind.compactionStarted),
      hasLength(1),
    );
  });

  test(
    'before-output overflow compacts as text once then retries the primary',
    () async {
      var primaries = 0;
      bind((request) async* {
        if (request.toolsDisabled) {
          expect(request.tools, isEmpty);
          expect(_body(request), contains('[User]: newest request'));
          yield* Stream.fromIterable(_text(_summary));
        } else if (++primaries == 2) {
          throw _overflow;
        } else {
          yield* Stream.fromIterable(_text('normal reply'));
        }
      }, settings: const SessionCompactionSettings(keep: 0));
      await prompt('earlier request');
      await coordinator!.run(_session);
      await prompt('newest request');
      await coordinator!.run(_session);

      expect(requests.map((request) => request.toolsDisabled), [
        false,
        false,
        true,
        false,
      ]);
      expect(checkpoints().single.payload['trigger'], 'overflow');
      expect(_body(requests.last), contains(_summary));
      expect(effects, 0);
    },
  );

  test(
    'a rejected summary reduces older exchanges and preserves the newest one',
    () async {
      var primary = 0, summaries = 0;
      bind((request) async* {
        if (request.toolsDisabled) {
          if (++summaries == 1) throw _overflow;
          yield* Stream.fromIterable(_text(_summary));
        } else {
          if (++primary == 4) throw _overflow;
          yield* Stream.fromIterable(_text('accepted'));
        }
      }, settings: const SessionCompactionSettings(keep: 0));
      for (var i = 0; i < 3; i++) {
        await prompt('old exchange $i: ${List.filled(3100, 'p').join()}');
        await coordinator!.run(_session);
      }
      await prompt('newest exact requirement');
      await coordinator!.run(_session);

      final attempts = requests
          .where((request) => request.toolsDisabled)
          .toList();
      expect(attempts, hasLength(2));
      expect(attempts.every((request) => request.tools.isEmpty), isTrue);
      expect(_body(attempts[1]).length, lessThan(_body(attempts[0]).length));
      expect(_body(attempts[1]), contains('[User]: newest exact requirement'));
      expect(checkpoints().single.payload['status'], 'completed');
    },
  );

  test(
    'overflow after tool output does not compact or replay the confirmed call',
    () async {
      bind((request) async* {
        if (requests.length == 1) {
          yield const SessionToolCall(
            id: 'write-a',
            name: 'write',
            input: {'path': 'note.md'},
          );
          yield const SessionToolInputStart(id: 'unfinished', name: 'write');
          yield const SessionToolInputDelta(
            id: 'unfinished',
            name: 'write',
            text: '{"path":"other.md"',
          );
          throw _overflow;
        }
        yield* Stream.fromIterable(_text('read only the durable history'));
      });
      await prompt('make one change');
      await expectLater(
        coordinator!.run(_session),
        throwsA(
          isA<SessionRunFailure>().having(
            (e) => e.error['type'],
            'type',
            'context-overflow',
          ),
        ),
      );
      expect(requests, hasLength(1));
      expect(checkpoints(), isEmpty);
      expect(effects, 1);

      await prompt('next question');
      await coordinator!.run(_session);
      final parts = requests.last.messages.expand((m) => m.content);
      expect(parts.where((p) => p['type'] == 'tool-call').map((p) => p['id']), [
        'write-a',
      ]);
      expect(
        parts.where((p) => p['type'] == 'tool-result').map((p) => p['id']),
        ['write-a'],
      );
      expect(effects, 1);
    },
  );

  test(
    'an invalid summary fails twice without replacing live history',
    () async {
      bind(
        (request) => Stream.fromIterable(
          _text(request.toolsDisabled ? 'invalid summary' : 'normal response'),
        ),
      );
      await prompt('history still available');
      await coordinator!.run(_session);
      manual();
      await coordinator!.run(_session);
      expect(checkpoints().single.payload['status'], 'failed');
      expect(checkpoints().single.payload['error'], {
        'type': 'compaction.failed',
        'message': 'Compaction summary did not match the required template',
      });
      expect(requests.where((request) => request.toolsDisabled), hasLength(2));
      await prompt('continue the history');
      await coordinator!.run(_session);
      expect(_body(requests.last), contains('history still available'));
      expect(
        _body(requests.last),
        isNot(contains('<conversation-checkpoint>')),
      );
    },
  );

  test(
    'stopping a manual summary closes its stream and keeps original history',
    () async {
      final started = Completer<void>(), closed = Completer<void>();
      final provider = StreamController<SessionStreamEvent>(
        onListen: started.complete,
        onCancel: closed.complete,
      );
      bind(
        (request) => request.toolsDisabled
            ? provider.stream
            : Stream.fromIterable(_text('original answer')),
      );
      await prompt('earlier question');
      await coordinator!.run(_session);
      manual();
      final running = coordinator!.run(_session);
      final stopped = expectLater(
        running,
        throwsA(isA<SessionRunInterrupted>()),
      );
      await started.future;
      provider.add(
        const SessionTextDelta(id: 'preview', text: 'not a checkpoint'),
      );
      expect(coordinator!.interrupt(_session), isTrue);
      await stopped;
      await closed.future;
      await provider.close();

      final checkpoint = checkpoints().single;
      expect(checkpoint.payload['status'], 'failed');
      expect(
        checkpoint.payload['error'],
        containsPair('type', 'compaction.interrupted'),
      );
      expect(checkpoint.payload.containsKey('summary'), isFalse);
      await prompt('next question');
      await coordinator!.run(_session);
      expect(_body(requests.last), contains('original answer'));
      expect(_body(requests.last), isNot(contains('not a checkpoint')));
      expect(requests.where((request) => request.toolsDisabled), hasLength(1));
    },
  );

  test(
    'reopen settles an orphaned manual summary without calling it again',
    () async {
      bind((_) => Stream.fromIterable(_text('held context')));
      await prompt('keep this answer');
      await coordinator!.run(_session);
      final unfinished = manual();
      store.beginCompaction(_session, reason: 'manual', inputId: unfinished.id);
      expect(checkpoints().single.payload['status'], 'running');
      await reopen();
      bind((_) => Stream.fromIterable(_text('answer next question')));
      await prompt('continue after restart');
      await coordinator!.run(_session);
      expect(requests.where((r) => r.toolsDisabled), isEmpty);
      expect(checkpoints().single.payload['status'], 'failed');
      expect(
        (checkpoints().single.payload['error'] as Map)['type'],
        'compaction.interrupted',
      );
      expect(_body(requests.last), contains('held context'));
    },
  );

  test(
    'catalog limits reproduce the v2.5.0 reserve and unknown-window boundary',
    () {
      const limited = SessionCompactionSettings(
        contextWindow: 400000,
        inputLimit: 272000,
      );
      const small = SessionCompactionSettings(
        contextWindow: 100000,
        outputLimit: 10000,
      );
      expect(limited.ceiling, 231200);
      expect(small.ceiling, 84000);
      expect(
        const SessionCompactionSettings(
          contextWindow: 100000,
          buffer: '25%',
        ).ceiling,
        75000,
      );
      expect(
        const SessionCompactionSettings(
          contextWindow: 100000,
          buffer: 100000,
        ).ceiling,
        84000,
      );
      expect(const SessionCompactionSettings().ceiling, isNull);
    },
  );
}
