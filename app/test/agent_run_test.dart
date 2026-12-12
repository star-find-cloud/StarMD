import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/agent_run.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';

void main() {
  const markup = '<｜｜DSML｜｜ calls><｜｜DSML｜｜ invoke name="read_markdown">';
  late ChatCancellation token;
  late AgentRun agent;
  late List<AgentProgress> progress;
  late StringBuffer visible;
  late List<String> executed;
  setUp(() {
    progress = [];
    token = ChatCancellation(onProgress: progress.add);
    agent = AgentRun(ModelProtocol.chatCompletions, token);
    visible = StringBuffer();
    executed = [];
  });

  Future<String> run(
    Future<ModelTurn> Function(bool, String, void Function(String)) infer, {
    String? Function()? readingGuidance,
    bool forceFullRead = false,
  }) => agent.run(
    infer: infer,
    validateScope: () async => token.check(),
    execute: (call) async {
      executed.add(call.id);
      return '{"status":"ok"}';
    },
    onDelta: visible.write,
    readingGuidance: readingGuidance,
    forceFullRead: forceFullRead,
  );

  ModelToolCall read(int index, [int offset = 0]) => ModelToolCall(
    'call-$index',
    'read_markdown',
    '{"path":"a.md","offset":$offset}',
  );

  test('split markup is never executed or forwarded, retry preserves earlier results', () async {
    var n = 0;
    final reply = await run((last, guidance, emit) async {
      switch (++n) {
        case 1:
          return ModelTurn('', calls: [read(1)]);
        case 2:
          for (final unit in markup.split('')) {
            emit(unit);
          }
          return ModelTurn(markup, calls: [read(2)]);
        case 3:
          expect(guidance, contains('native function calls'));
          expect(agent.continuation.single['tool_call_id'], 'call-1');
          return ModelTurn('', calls: [read(3, 2048)]);
        default:
          expect(guidance, isEmpty);
          emit('done');
          return const ModelTurn('done');
      }
    });
    expect(visible.toString(), reply);
    expect(reply, 'done');
    expect(executed, ['call-1', 'call-3']);
    expect(progress, contains(AgentProgress.repairing));
  });

  test('terminal-only leaks stop after one native correction and one plain conclusion', () async {
    var n = 0;
    await expectLater(
      run((last, guidance, emit) async {
        n++;
        expect(last, n == 3);
        return const ModelTurn(markup);
      }),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.aiToolProtocol,
        ),
      ),
    );
    expect(n, 3);
    expect(visible.isEmpty, isTrue);
    expect(executed, isEmpty);
  });

  test(
    'repeated markup gets a tools-disabled conclusion from verified results',
    () async {
      var n = 0;
      final answer = await run((last, guidance, emit) async {
        switch (++n) {
          case 1:
            return ModelTurn('', calls: [read(1)]);
          case 2:
          case 3:
            final invalid = 'I will check. $markup';
            emit(invalid);
            return ModelTurn(invalid, calls: [read(n)]);
          default:
            expect(last, isTrue);
            expect(guidance, contains('verified tool results'));
            expect(agent.continuation.single['tool_call_id'], 'call-1');
            return const ModelTurn('Only the first page was verified.');
        }
      });
      expect(answer, 'Only the first page was verified.');
      expect(executed, ['call-1']);
      expect(progress.last, AgentProgress.finishing);
    },
  );

  test(
    'two separate repairs are bounded even when native calls resume',
    () async {
      var n = 0;
      await expectLater(
        run((last, guidance, emit) async {
          n++;
          if (last) return ModelTurn('', calls: [read(n)]);
          if (n.isOdd) return const ModelTurn(markup);
          expect(guidance, contains('native function calls'));
          return ModelTurn('', calls: [read(n, n)]);
        }),
        throwsA(isA<ModelToolProtocolError>()),
      );
      expect(n, 6);
      expect(executed, ['call-2', 'call-4']);
    },
  );

  test('AG01 an ordinary question keeps streamed text and adds no forced read round', () async {
    var n = 0;
    final answer = await run((last, guidance, emit) async {
      if (++n == 1) return ModelTurn('', calls: [read(1)]);
      expect(last, isFalse);
      // Gaps are disclosed to the model, never imposed as a reading order.
      expect(guidance, contains('missing tail'));
      expect(guidance, isNot(contains('before answering')));
      emit('Only the first page was verified.');
      return const ModelTurn('Only the first page was verified.');
    }, readingGuidance: () => executed.isEmpty ? null : 'missing tail');
    expect(visible.toString(), 'Only the first page was verified.');
    expect(answer, visible.toString());
    expect(n, 2);
    expect(executed, ['call-1']);
  });

  test('AG01 a whole-document request withholds premature text for one bounded reminder', () async {
    var n = 0, reminders = 0;
    const gap = 'missing tail: continue before answering';
    final answer = await run(
      (last, guidance, emit) async {
        n++;
        if (n == 1) return ModelTurn('', calls: [read(1)]);
        if (n == 3) {
          reminders++;
          expect(guidance, contains('missing tail'));
          expect(guidance, contains('before answering'));
          // The withheld round still reports progress to the caller.
          expect(progress, contains(AgentProgress.continuing));
        }
        if (n <= 3) {
          emit('I read it all.');
          return const ModelTurn('I read it all.');
        }
        expect(last, isTrue);
        expect(guidance, contains('missing tail'));
        emit('The tail remains unread.');
        return const ModelTurn('The tail remains unread.');
      },
      readingGuidance: () => executed.isEmpty ? null : gap,
      forceFullRead: true,
    );
    expect(visible.toString(), answer);
    expect(answer, 'The tail remains unread.');
    expect(n, 4);
    expect(reminders, 1);
  });

  test('AG01 a whole-document request reads the remaining pages after one reminder', () async {
    var n = 0;
    const gap = 'missing tail: continue before answering';
    final answer = await run(
      (last, guidance, emit) async {
        switch (++n) {
          case 1:
            return ModelTurn('', calls: [read(1)]);
          case 2:
            emit('I read it all.');
            return const ModelTurn('I read it all.');
          case 3:
            expect(guidance, contains('before answering'));
            return ModelTurn('', calls: [read(2, 2048)]);
          default:
            expect(guidance, isEmpty);
            emit('Every page was verified.');
            return const ModelTurn('Every page was verified.');
        }
      },
      readingGuidance: () => executed.contains('call-2') ? null : gap,
      forceFullRead: true,
    );
    expect(answer, 'Every page was verified.');
    expect(visible.toString(), answer);
    expect(executed, ['call-1', 'call-2']);
    expect(n, 4);
  });

  test(
    'Markdown examples, ordinary tags and comparisons survive split deltas',
    () async {
      const example = '`$markup` <b>html</b> x <';
      final reply = await run((last, guidance, emit) async {
        for (final unit in example.split('')) {
          emit(unit);
        }
        return const ModelTurn(example);
      });
      expect(visible.toString(), example);
      expect(reply, example);
    },
  );

  test(
    'third repeated batch is blocked, paired and finalized without tools',
    () async {
      var n = 0;
      await run((last, guidance, emit) async {
        if (++n <= 3) return ModelTurn('', calls: [read(n)]);
        expect(last, isTrue);
        expect(guidance, contains('repeated'));
        expect(agent.continuation.last['tool_call_id'], 'call-3');
        expect(
          agent.continuation.last['content'],
          contains('repeated_call_blocked'),
        );
        return const ModelTurn('partial');
      });
      expect(executed, ['call-1', 'call-2']);
      expect(progress.last, AgentProgress.finishing);
    },
  );

  for (final size in [1, 7]) {
    test(
      'Responses bounds $size calls per batch and settles every id',
      () async {
        agent = AgentRun(ModelProtocol.responses, token);
        var n = 0;
        await run((last, guidance, emit) async {
          if (last) {
            expect(agent.continuation.length, n);
            expect(agent.continuation.last['call_id'], 'call-$n');
            expect(
              jsonDecode(agent.continuation.last['output'] as String)['status'],
              size == 1 ? 'ok' : 'tool_budget_exhausted',
            );
            return const ModelTurn('summary');
          }
          expect(n, lessThan(AgentRun.maxCalls));
          return ModelTurn(
            '',
            calls: [for (var i = 0; i < size; i++) read(++n, n)],
          );
        });
        expect(
          executed.length,
          size == 1 ? AgentRun.maxRounds : AgentRun.maxCalls,
        );
      },
    );
  }

  test('cancellation between calls stops the batch', () async {
    await expectLater(
      agent.run(
        infer: (_, _, _) async => ModelTurn('', calls: [read(1), read(2)]),
        validateScope: () async {},
        execute: (call) async {
          executed.add(call.id);
          token.cancel();
          return '{}';
        },
        onDelta: visible.write,
      ),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.operationCancelled,
        ),
      ),
    );
    expect(executed, ['call-1']);
  });
}
