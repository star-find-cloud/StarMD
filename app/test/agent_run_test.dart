import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/agent_run.dart';
import 'package:starmd/ai/ai_tools.dart';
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
    String Function(ModelToolCall call)? output,
  }) => agent.run(
    infer: infer,
    validateScope: () async => token.check(),
    execute: (call) async {
      executed.add(call.id);
      return output?.call(call) ?? '{"status":"ok"}';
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

  test('a final less-than sign is retained when output stops early', () async {
    await expectLater(
      run((last, guidance, emit) async {
        emit('x <');
        throw const AppError(AppErrorCode.modelOutputLimit);
      }),
      throwsA(isA<AppError>()),
    );
    expect(visible.toString(), 'x <');
    expect(executed, isEmpty);
  });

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
          return const ModelTurn(markup);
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

  test(
    'AG03 leaked text beside native calls keeps the calls and drops the text',
    () async {
      var n = 0;
      final reply = await run((last, guidance, emit) async {
        switch (++n) {
          case 1:
            return ModelTurn('', calls: [read(1)]);
          case 2:
            // The markup arrives split across chunks before the final item.
            for (final unit in 'Checking more. $markup'.split('')) {
              emit(unit);
            }
            return ModelTurn(
              'Checking more. $markup',
              calls: [read(2)],
              continuation: [
                {
                  'role': 'assistant',
                  'tool_calls': [read(2).chatItem],
                },
              ],
            );
          default:
            // No correction round is spent on a turn that already ran.
            expect(last, isFalse);
            expect(guidance, isEmpty);
            emit('done');
            return const ModelTurn('done');
        }
      });
      expect(reply, 'done');
      expect(visible.toString(), 'Checking more. done');
      expect(visible.toString(), isNot(contains('DSML')));
      expect(executed, ['call-1', 'call-2']);
      expect(progress, isNot(contains(AgentProgress.repairing)));
      expect(
        agent.continuation
            .where((item) => item['role'] == 'tool')
            .map((item) => item['tool_call_id']),
        ['call-1', 'call-2'],
      );
    },
  );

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
            // One correction is offered; the second leak disables tools.
            final invalid = 'I will check. $markup';
            emit(invalid);
            return ModelTurn(invalid);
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
      expect(n, 4);
    },
  );

  test('AG03 a second leak after native calls resume gets one tools-disabled round', () async {
    var n = 0;
    final answer = await run((last, guidance, emit) async {
      n++;
      switch (n) {
        case 1:
          return const ModelTurn(markup);
        case 2:
          expect(guidance, contains('native function calls'));
          return ModelTurn('', calls: [read(n, n)]);
        case 3:
          return const ModelTurn(markup);
        default:
          expect(last, isTrue);
          expect(guidance, contains('verified tool results'));
          return const ModelTurn('Only page 2 was verified.');
      }
    });
    expect(answer, 'Only page 2 was verified.');
    expect(executed, ['call-2']);
    expect(n, 4);
    expect(AgentRun.maxRepairs, 1);
  });

  for (final ownText in [false, true]) {
    test(
      'AG03 a tools-disabled round that still emits calls keeps earlier text (own text: $ownText)',
      () async {
        agent = AgentRun(ModelProtocol.chatCompletions, token, maxRounds: 1);
        var n = 0, validated = 0;
        final answer = await agent.run(
          infer: (last, guidance, emit) async {
            if (++n == 1) {
              emit('First page read.');
              return ModelTurn('First page read.', calls: [read(1)]);
            }
            expect(last, isTrue);
            if (ownText) emit('Conclusion.');
            return ModelTurn(
              ownText ? 'Conclusion.' : '',
              calls: [read(2), read(3)],
            );
          },
          validateScope: () async {
            validated++;
            token.check();
          },
          execute: (call) async {
            executed.add(call.id);
            return '{"status":"ok"}';
          },
          onDelta: visible.write,
        );
        expect(
          answer,
          ownText ? 'First page read.\n\nConclusion.' : 'First page read.',
        );
        expect(visible.toString(), answer);
        expect(executed, ['call-1']);
        expect(validated, 2);
        // The ignored calls are neither paired nor sent back to the model.
        expect(agent.continuation, hasLength(1));
        expect(n, 2);
      },
    );
  }

  test('AG03 a tools-disabled round with calls but no text at all reports the limit', () async {
    agent = AgentRun(ModelProtocol.chatCompletions, token, maxRounds: 1);
    var n = 0;
    await expectLater(
      agent.run(
        infer: (last, guidance, emit) async =>
            ModelTurn('', calls: [read(++n)]),
        validateScope: () async {},
        execute: (call) async {
          executed.add(call.id);
          return '{"status":"ok"}';
        },
        onDelta: visible.write,
      ),
      throwsA(
        isA<AppError>().having((e) => e.code, 'code', AppErrorCode.aiToolLimit),
      ),
    );
    expect(executed, ['call-1']);
    expect(visible.isEmpty, isTrue);
  });

  test(
    'AG03 a protocol stop still exposes the gap when calls are repeated',
    () async {
      var n = 0;
      await expectLater(
        run((last, guidance, emit) async {
          if (++n == 1) return ModelTurn('', calls: [read(1)]);
          if (last) return ModelTurn('untrusted', calls: [read(n)]);
          return const ModelTurn(markup);
        }),
        throwsA(isA<ModelToolProtocolError>()),
      );
      expect(n, 4);
      expect(executed, ['call-1']);
      expect(visible.isEmpty, isTrue);
    },
  );

  const fenced =
      '```md\n'
      'Use `<｜DSML｜ example` and <｜｜DSML｜｜ calls> inside the fence.\n'
      '```\n'
      'A `gap <||DSML|| in line` and ``a ` <｜DSML｜ b`` stay inline.\n'
      '~~~text\n'
      '<｜｜DSML｜｜ invoke name="read_markdown">\n'
      '<|DSML|>\n'
      '~~~\n'
      'End.';

  test('AG03 markup inside fenced and inline code is ordinary text', () async {
    // Every split position must give the same answer.
    for (var cut = 0; cut <= fenced.length; cut++) {
      visible.clear();
      final reply = await run((last, guidance, emit) async {
        emit(fenced.substring(0, cut));
        emit(fenced.substring(cut));
        return ModelTurn(fenced);
      });
      expect(reply, fenced, reason: 'split at $cut');
      expect(visible.toString(), fenced, reason: 'split at $cut');
      expect(progress, isNot(contains(AgentProgress.repairing)));
    }
  });

  test(
    'AG03 markup after a closed fence or a shorter closing fence still leaks',
    () async {
      const afterFence = '```\n<｜｜DSML｜｜ calls>\n```\nNext <｜｜DSML｜｜ calls>';
      var n = 0;
      await expectLater(
        run((last, guidance, emit) async {
          // The repair and final rounds are not streamed again.
          if (++n > 1) return ModelTurn(afterFence);
          for (final unit in afterFence.split('')) {
            emit(unit);
          }
          return ModelTurn(afterFence);
        }),
        throwsA(isA<ModelToolProtocolError>()),
      );
      expect(n, 3);
      expect(visible.toString(), '```\n<｜｜DSML｜｜ calls>\n```\nNext ');

      agent = AgentRun(ModelProtocol.chatCompletions, token);
      visible.clear();
      // A fence closes only with a line of its own character and enough length.
      const stillOpen = '````\n```not a closer\n<｜｜DSML｜｜ calls>\n````\nDone.';
      final reply = await run((last, guidance, emit) async {
        for (final unit in stillOpen.split('')) {
          emit(unit);
        }
        return ModelTurn(stillOpen);
      });
      expect(reply, stillOpen);
      expect(visible.toString(), stillOpen);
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

  test('AG06 two identical results refuse the call from the third round and tools stay on for one more round', () async {
    var n = 0;
    await run((last, guidance, emit) async {
      if (++n <= 4) {
        expect(last, isFalse);
        // The note follows only a round that really refused a call.
        expect(
          guidance,
          n == 4
              ? contains('Some calls were refused')
              : isNot(contains('Some calls were refused')),
        );
        return ModelTurn('', calls: [read(n)]);
      }
      expect(last, isTrue);
      expect(guidance, contains('the same calls repeated'));
      expect(agent.continuation.last['tool_call_id'], 'call-4');
      expect(
        agent.continuation.last['content'],
        contains('repeated_call_blocked'),
      );
      return const ModelTurn('partial');
    });
    // Two identical results confirm the repetition; nothing runs after.
    expect(executed, ['call-1', 'call-2']);
    expect(progress.last, AgentProgress.finishing);
    expect(n, 5);
  });

  test(
    'AG06 identical calls are refused only while their results stay the same',
    () async {
      expect(AgentRun.repeatLimit, 2);
      // Result of the same call in each round, and the rounds that run it.
      for (final (revisions, ran) in [
        ([1, 2, 3, 4, 5], 5),
        ([1, 2, 2, 2, 2, 2], 3),
        ([1, 1, 1, 1], 2),
      ]) {
        agent = AgentRun(ModelProtocol.chatCompletions, token);
        executed.clear();
        var n = 0;
        await run(
          (last, guidance, emit) async {
            n++;
            if (last || n > revisions.length) return const ModelTurn('done');
            expect(last, isFalse);
            return ModelTurn('', calls: [read(n)]);
          },
          output: (call) {
            final round = int.parse(call.id.substring(5));
            return '{"status":"ok","revision":${revisions[round - 1]}}';
          },
        );
        expect(executed, [for (var i = 1; i <= ran; i++) 'call-$i']);
        final refused = (revisions.length - ran).clamp(
          0,
          AgentRun.maxRefusedRounds,
        );
        expect(
          [
            for (final item in agent.continuation)
              jsonDecode(item['content'] as String)['status'],
          ],
          [
            for (var i = 1; i <= ran; i++) 'ok',
            for (var i = 1; i <= refused; i++) AgentRun.repeatedCallStatus,
          ],
        );
      }
    },
  );

  test('AG06 rereading after another tool ran is not a repetition', () async {
    var n = 0;
    final answer = await run((last, guidance, emit) async {
      switch (++n) {
        case 1:
        case 3:
          return ModelTurn('', calls: [read(n)]);
        case 2:
          return ModelTurn('', calls: [read(2, 1)]);
        default:
          expect(guidance, isEmpty);
          return const ModelTurn('done');
      }
    });
    expect(answer, 'done');
    expect(executed, ['call-1', 'call-2', 'call-3']);
  });

  test('AG06 a refusal keeps the tools on, blocks only the repeated call and another call recovers the run', () async {
    var n = 0;
    final answer = await run((last, guidance, emit) async {
      switch (++n) {
        case 1:
        case 2:
          // Same arguments, distinct ids.
          return ModelTurn('', calls: [read(n)]);
        case 3:
          // Tools stay on. Only the repeated call is refused and paired
          // like any call; its neighbour with new arguments runs. Nothing
          // was refused before this round, so no note preceded it.
          expect(last, isFalse);
          expect(guidance, isNot(contains('Some calls were refused')));
          return ModelTurn('', calls: [read(3), read(4, 2048)]);
        case 4:
          // That result lifted the refusal and the old count, so the
          // earlier arguments run again and the note is gone.
          expect(last, isFalse);
          expect(guidance, isEmpty);
          return ModelTurn('', calls: [read(5)]);
        default:
          expect(last, isFalse);
          expect(guidance, isEmpty);
          emit('done');
          return const ModelTurn('done');
      }
    });
    expect(answer, 'done');
    expect(executed, ['call-1', 'call-2', 'call-4', 'call-5']);
    expect(
      [
        for (final item in agent.continuation)
          (jsonDecode(item['content'] as String) as Map)['status'],
      ],
      ['ok', 'ok', AgentRun.repeatedCallStatus, 'ok', 'ok'],
    );
    expect(agent.continuation.map((item) => item['tool_call_id']), [
      'call-1',
      'call-2',
      'call-3',
      'call-4',
      'call-5',
    ]);
  });

  for (final protocol in ModelProtocol.values) {
    test(
      'AG06 ${protocol.name} calls that stay on a refused signature finish without tools',
      () async {
        agent = AgentRun(protocol, token);
        var n = 0;
        final answer = await run((last, guidance, emit) async {
          if (++n <= 4) {
            expect(last, isFalse);
            expect(
              guidance,
              n == 4
                  ? contains('Some calls were refused')
                  : isNot(contains('Some calls were refused')),
            );
            return ModelTurn('', calls: [read(n)]);
          }
          expect(last, isTrue);
          expect(guidance, contains('the same calls repeated'));
          return const ModelTurn('partial');
        });
        expect(answer, 'partial');
        // Two rounds ran, two were refused, then the tools went off.
        expect(n, 5);
        expect(executed, ['call-1', 'call-2']);
        expect(progress.last, AgentProgress.finishing);
        expect(
          progress.where((p) => p == AgentProgress.finishing),
          hasLength(1),
        );
        final results = [
          for (final item in agent.continuation)
            if (item['role'] == 'tool' ||
                item['type'] == 'function_call_output')
              item,
        ];
        // Every call is answered once, in order, on its own protocol.
        expect(results.map((item) => item['tool_call_id'] ?? item['call_id']), [
          'call-1',
          'call-2',
          'call-3',
          'call-4',
        ]);
        expect(
          results.every((item) => item['role'] == 'tool'),
          protocol == ModelProtocol.chatCompletions,
        );
        for (final (index, item) in results.indexed) {
          final result =
              jsonDecode((item['content'] ?? item['output']) as String) as Map;
          expect(
            result['status'],
            index < 2 ? 'ok' : AgentRun.repeatedCallStatus,
          );
          // Every refused call says what to do instead.
          expect(result.containsKey('hint'), index >= 2);
        }
      },
    );
  }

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
          expect(n, lessThan(AgentRun.defaultMaxCalls));
          return ModelTurn(
            '',
            calls: [for (var i = 0; i < size; i++) read(++n, n)],
          );
        });
        expect(
          executed.length,
          size == 1 ? AgentRun.defaultMaxRounds : AgentRun.defaultMaxCalls,
        );
        expect(
          // Responses protocol carries the tool output in its own field.
          agent.continuation.last['output'],
          size == 1 ? contains('"ok"') : contains('tool_budget_exhausted'),
        );
      },
    );
  }

  ModelToolCall locate(int index, String title) => ModelToolCall(
    'locate-$index',
    'locate_heading',
    '{"path":"a.md","title":"$title"}',
  );

  test(
    'AG02 round and call budgets are reported as different causes',
    () async {
      for (final (rounds, calls, cause, ran) in [
        (2, 48, 'the tool rounds are exhausted', 2),
        (16, 2, 'the tool call budget is exhausted', 2),
      ]) {
        agent = AgentRun(
          ModelProtocol.chatCompletions,
          token,
          maxRounds: rounds,
          maxCalls: calls,
        );
        executed.clear();
        var n = 0;
        await run((last, guidance, emit) async {
          if (++n <= ran) return ModelTurn('', calls: [read(n, n * 2048)]);
          expect(last, isTrue);
          expect(guidance, contains(cause));
          expect(guidance, isNot(contains('The following reads remain')));
          return const ModelTurn('partial');
        });
        expect(executed, [for (var i = 1; i <= ran; i++) 'call-$i']);
        expect(n, ran + 1);
      }
    },
  );

  test(
    'AG02 window-scaled budgets keep the defaults and an absolute ceiling',
    () {
      for (final (tokens, rounds, calls) in [
        (12288, 16, 48),
        (65536, 16, 48),
        (131072, 32, 96),
        (995904, 64, 192),
        (8388608, 64, 192),
      ]) {
        final budget = AgentRun.budgetFor(tokens);
        expect((budget.maxRounds, budget.maxCalls), (rounds, calls));
      }
      expect(AgentRun.defaultMaxStalledRounds, 3);
    },
  );

  test(
    'AG02 locate_heading calls do not spend the heavy tool budget',
    () async {
      agent = AgentRun(
        ModelProtocol.chatCompletions,
        token,
        maxCalls: 1,
        maxRounds: 4,
      );
      var n = 0;
      final answer = await run((last, guidance, emit) async {
        switch (++n) {
          case 1:
          case 2:
            return ModelTurn('', calls: [locate(n, 'Title $n')]);
          case 3:
            // The first heavy call spends the budget of one; the second is
            // refused inside the same batch.
            return ModelTurn('', calls: [read(3), read(4)]);
          default:
            expect(last, isTrue);
            // The call budget is checked before the round budget.
            expect(guidance, contains('the tool call budget is exhausted'));
            return const ModelTurn('located only');
        }
      });
      expect(answer, 'located only');
      expect(executed, ['locate-1', 'locate-2', 'call-3']);
      expect(
        jsonDecode(agent.continuation.last['content'] as String)['status'],
        'tool_budget_exhausted',
      );
      expect(n, 4);
    },
  );

  test(
    'AG02 locator loops still stop at the round budget and repetition check',
    () async {
      for (final repeated in [false, true]) {
        agent = AgentRun(ModelProtocol.chatCompletions, token, maxRounds: 9);
        executed.clear();
        var n = 0;
        await run((last, guidance, emit) async {
          if (last) {
            expect(
              guidance,
              contains(repeated ? 'repeated' : 'the tool rounds are exhausted'),
            );
            return const ModelTurn('stop');
          }
          expect(n, lessThan(9));
          // A repeated batch keeps its arguments; only the id differs.
          return ModelTurn(
            '',
            calls: [locate(++n, repeated ? 'Same' : 'Title $n')],
          );
        });
        // The first two identical batches run and confirm the repetition.
        // The refusal keeps the tools on for one more round before the
        // tools-disabled round.
        expect(n, repeated ? 4 : 9);
        expect(executed, hasLength(repeated ? 2 : 9));
      }
    },
  );

  test('AG02 consecutive rounds without progress finish early with the gaps', () async {
    // Statuses of every call in each tool round; the run ends one round later.
    for (final (statuses, calls) in [
      (
        [
          ['heading_not_found'],
          ['heading_not_found'],
          ['heading_not_found'],
        ],
        3,
      ),
      (
        [
          ['invalid_arguments', 'path_not_authorized'],
          ['invalid_arguments', 'ok'],
          ['heading_not_found'],
          ['heading_not_found'],
          ['heading_not_found'],
        ],
        7,
      ),
    ]) {
      agent = AgentRun(ModelProtocol.chatCompletions, token);
      executed.clear();
      var n = 0;
      final answer = await run(
        (last, guidance, emit) async {
          n++;
          if (n <= statuses.length) {
            expect(last, isFalse);
            return ModelTurn(
              '',
              calls: [
                for (var i = 0; i < statuses[n - 1].length; i++)
                  ModelToolCall(
                    'call-$n-$i',
                    'read_markdown',
                    '{"path":"a.md","offset":${n * 10 + i}}',
                  ),
              ],
            );
          }
          expect(last, isTrue);
          expect(guidance, contains('consecutive rounds made no progress'));
          expect(guidance, contains('missing tail'));
          expect(guidance, isNot(contains('exhausted')));
          emit('Only part was verified.');
          return const ModelTurn('Only part was verified.');
        },
        readingGuidance: () => n > 1 ? 'missing tail' : null,
        output: (call) {
          final round = int.parse(call.id.split('-')[1]);
          final index = int.parse(call.id.split('-')[2]);
          return '{"status":"${statuses[round - 1][index]}"}';
        },
      );
      expect(answer, 'Only part was verified.');
      expect(n, statuses.length + 1);
      expect(executed, hasLength(calls));
    }
    expect(AgentRun.stalledStatuses, isNot(contains('ok')));
    expect(AgentRun.stalledStatuses, contains(AgentRun.batchLimitStatus));
    expect(AgentRun.stalledStatuses, contains(AiTools.proposalLimitStatus));
    expect(AgentRun.locatorTools, ['locate_heading', 'wiki_find_sources']);
  });

  for (final protocol in ModelProtocol.values) {
    test(
      'AG03 ${protocol.name} runs the first calls of a wide batch and answers the rest in place',
      () async {
        expect(AgentRun.defaultMaxBatchCalls, 16);
        agent = AgentRun(protocol, token, maxBatchCalls: 3, maxRounds: 1);
        final calls = [for (var i = 1; i <= 7; i++) read(i, i * 2048)];
        var n = 0;
        final answer = await run((last, guidance, emit) async {
          if (last || n++ > 0) return const ModelTurn('summary');
          return ModelTurn(
            '',
            calls: calls,
            continuation: protocol == ModelProtocol.chatCompletions
                ? [
                    {
                      'role': 'assistant',
                      'tool_calls': [for (final call in calls) call.chatItem],
                    },
                  ]
                : [
                    for (final call in calls)
                      {
                        'type': 'function_call',
                        'call_id': call.id,
                        'name': call.name,
                        'arguments': call.arguments,
                      },
                  ],
          );
        });
        expect(answer, 'summary');
        expect(executed, ['call-1', 'call-2', 'call-3']);
        final results = [
          for (final item in agent.continuation)
            if (item['role'] == 'tool' ||
                item['type'] == 'function_call_output')
              item,
        ];
        // Every call is paired exactly once, in order, on its own protocol.
        final offered = protocol == ModelProtocol.chatCompletions
            ? (agent.continuation.first['tool_calls'] as List)
            : agent.continuation
                  .where((item) => item['type'] == 'function_call')
                  .toList();
        expect(offered, hasLength(7));
        expect(results, hasLength(7));
        for (final (index, result) in results.indexed) {
          final key = protocol == ModelProtocol.chatCompletions
              ? 'tool_call_id'
              : 'call_id';
          expect(
            result[key],
            (offered[index] as Map)['id'] ?? (offered[index] as Map)['call_id'],
          );
          expect(
            jsonDecode((result['content'] ?? result['output']) as String),
            {'status': index < 3 ? 'ok' : 'tool_batch_limit_exceeded'},
          );
        }
      },
    );
  }

  test('AG03 the default batch limit admits sixteen calls and refuses the seventeenth', () async {
    final calls = [for (var i = 1; i <= 17; i++) read(i, i * 2048)];
    var n = 0;
    final answer = await run((last, guidance, emit) async {
      if (n++ > 0) {
        expect(last, isFalse);
        return const ModelTurn('summary');
      }
      return ModelTurn('', calls: calls);
    });
    expect(answer, 'summary');
    expect(executed, calls.take(16).map((call) => call.id));
    expect(
      agent.continuation
          .where((item) => item['role'] == 'tool')
          .map((item) => item['tool_call_id']),
      calls.map((call) => call.id),
    );
    expect(
      jsonDecode(agent.continuation.last['content'] as String)['status'],
      'tool_batch_limit_exceeded',
    );
  });

  test(
    'AG03 empty, oversized and repeated call ids are remapped across rounds',
    () async {
      ModelToolCall call(String id, int offset) => ModelToolCall(
        id,
        'read_markdown',
        '{"path":"a.md","offset":$offset}',
      );
      var n = 0;
      ModelTurn wide(List<ModelToolCall> calls) => ModelTurn(
        '',
        calls: calls,
        continuation: [
          {
            'role': 'assistant',
            'tool_calls': [for (final call in calls) call.chatItem],
          },
        ],
      );
      final answer = await run((last, guidance, emit) async {
        switch (++n) {
          case 1:
            return wide([call('dup', 1), call('dup', 2)]);
          case 2:
            return wide([
              call('', 3),
              call('x' * 257, 4),
              call('dup', 5),
              call('starmd_call_1', 6),
            ]);
          default:
            return const ModelTurn('done');
        }
      });
      expect(answer, 'done');
      expect(executed, [
        'dup',
        'starmd_call_1',
        'starmd_call_2',
        'starmd_call_3',
        'starmd_call_4',
        'starmd_call_5',
      ]);
      final offered = [
        for (final item in agent.continuation)
          if (item['role'] == 'assistant')
            ...(item['tool_calls'] as List).cast<Map>(),
      ];
      final answered = [
        for (final item in agent.continuation)
          if (item['role'] == 'tool') item['tool_call_id'],
      ];
      expect(offered.map((call) => call['id']), executed);
      expect(answered, executed);
      for (final (index, call) in offered.indexed) {
        // Arguments stay attached to their own remapped call.
        expect(
          jsonDecode(
            (call['function'] as Map)['arguments'] as String,
          )['offset'],
          index + 1,
        );
      }
    },
  );

  test('AG05 batch validation receives tool names; the answer keeps the full check', () async {
    final batches = <List<String>>[];
    var full = 0, n = 0;
    const status = ModelToolCall('g1', 'git_status', '{}');
    final answer = await agent.run(
      infer: (last, guidance, emit) async {
        switch (++n) {
          case 1:
            return ModelTurn('', calls: [read(1)]);
          case 2:
            return ModelTurn('', calls: [read(2, 2048), status]);
          default:
            emit('done');
            return const ModelTurn('done');
        }
      },
      validateScope: () async => full++,
      validateBatch: (tools) async => batches.add(tools),
      execute: (call) async => '{"status":"ok"}',
      onDelta: visible.write,
    );
    expect(answer, 'done');
    expect(batches, [
      ['read_markdown'],
      ['read_markdown', 'git_status'],
    ]);
    // Only the final answer runs the full scope check.
    expect(full, 1);
  });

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
