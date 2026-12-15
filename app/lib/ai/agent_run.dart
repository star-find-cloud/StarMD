import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../core/errors/app_error.dart';
import '../models/model_config.dart';
import 'chat_session.dart';
import 'model_tool_protocol.dart';

/// One user submission. Only complete, provider-issued calls enter the executor.
/// Continuations are request-local and may be compacted by the context budget.
class AgentRun {
  AgentRun(
    this.protocol,
    this.cancel, {
    this.maxRounds = defaultMaxRounds,
    this.maxCalls = defaultMaxCalls,
    this.maxStalledRounds = defaultMaxStalledRounds,
    this.maxBatchCalls = defaultMaxBatchCalls,
  });
  final ModelProtocol protocol;
  final ChatCancellation cancel;
  final continuation = <Map<String, Object?>>[];
  // Null on the normal answer path. Empty means protocol recovery ended
  // before any verified document excerpt reached the final request.
  List<ModelReadPage>? interruptedPages;
  static const defaultMaxRounds = 16;
  static const defaultMaxCalls = 48;
  static const defaultMaxStalledRounds = 3;
  static const absoluteMaxRounds = 64;

  /// Calls executed from one model turn. The rest are answered in place with
  /// [batchLimitStatus], so a wide batch never discards the whole turn.
  static const defaultMaxBatchCalls = 16;
  static const batchLimitStatus = 'tool_batch_limit_exceeded';

  /// A call is refused once this many consecutive rounds returned the results
  /// of the round before. Those rounds run first, so a call that would return
  /// something new is never refused. Results that changed mean the state
  /// moved on and start the count again.
  static const repeatLimit = 2;

  /// Rounds in which calls are actually refused before the tools go off. A
  /// useful new result in between lifts the refusal.
  static const maxRefusedRounds = 2;
  static const repeatedCallStatus = 'repeated_call_blocked';
  static const _repeatedCallOutput =
      '{"status":"$repeatedCallStatus","hint":"This call repeats an earlier call that returned the same result. Do not send it again. Use another tool, change the arguments, or answer from the verified results."}';

  /// A refusal blocks only the repeated calls. This note follows a round in
  /// which calls really were refused while a signature is still refused.
  static const _repetitionGuidance =
      'Some calls were refused because they repeated earlier calls with the same results. Do not send those calls again. Use another tool or different arguments, or answer from the verified results.';

  /// Automatic corrections for tool markup printed in the text channel.
  static const maxRepairs = 1;
  final int maxRounds, maxCalls, maxStalledRounds, maxBatchCalls;

  /// Rounds and calls grow with the usable input window, because a larger
  /// window keeps more tool results reachable. The ceiling bounds a runaway
  /// model; only [defaultMaxRounds] applies to a small window.
  static ({int maxRounds, int maxCalls}) budgetFor(int inputTokens) {
    final rounds = (inputTokens ~/ 4096).clamp(
      defaultMaxRounds,
      absoluteMaxRounds,
    );
    return (maxRounds: rounds, maxCalls: rounds * 3);
  }

  /// Index lookups return locations, never document text. They spend rounds
  /// and stay subject to the batch limit and repetition check, but do not
  /// consume the budget for reads, edits and proposals.
  static const locatorTools = {'locate_heading', 'wiki_find_sources'};

  /// Tool results that change nothing the model can use. A round in which
  /// every call returns one of these makes no progress. Any other status,
  /// including an unknown one, counts as progress.
  static const stalledStatuses = {
    'tool_not_authorized',
    'invalid_arguments',
    'invalid_proposal',
    'proposal_limit_exceeded',
    'path_not_authorized',
    'invalid_path',
    'path_already_exists',
    'unsaved_documents',
    'directory_contains_trash',
    'repository_busy',
    'storage_failed',
    'cancelled',
    'heading_index_unavailable',
    'heading_not_found',
    'heading_scope_unresolved',
    'proposal_already_queued',
    'save_document_first',
    'no_unstaged_change',
    'unknown_or_expired_ref',
    repeatedCallStatus,
    'tool_budget_exhausted',
    'page_budget_deferred',
    batchLimitStatus,
  };

  Future<String> run({
    required Future<ModelTurn> Function(
      bool finalOnly,
      String guidance,
      void Function(String) emit,
    )
    infer,
    required Future<void> Function() validateScope,
    required Future<String> Function(ModelToolCall) execute,
    required void Function(String) onDelta,
    bool Function()? awaitingConsent,
    String? Function()? readingGuidance,
    bool forceFullRead = false,
    // Replaces [validateScope] before a tool batch only. It receives the
    // names of every call in that batch; the answer always uses the full check.
    Future<void> Function(List<String> tools)? validateBatch,
  }) async {
    final ids = <String>{};
    final readSignatures = <String>{};
    final replies = <String>[];
    var rounds = 0, executed = 0, stalled = 0;
    // Per call signature: consecutive rounds that returned the results of the
    // round before, and the latest results in call order. Signatures absent
    // from a round are forgotten.
    var repeats = <String, int>{};
    var results = <String, List<String>>{};
    // A signature that reached [repeatLimit] is due for refusal. Only rounds
    // that refused a call count toward the limit.
    var blocked = false, refusedRounds = 0, refusedLastRound = false;
    var repairs = 0, repairing = false;
    var protocolStopped = false;
    String? finishReason, readReminder;
    while (true) {
      cancel.check();
      // A refusal keeps the tools on while the model can still change its
      // calls. It ends them once calls were refused in [maxRefusedRounds]
      // rounds without a new result in between.
      final repeated = blocked && refusedRounds >= maxRefusedRounds;
      final missingReads = readingGuidance?.call();
      // The first matching cause names the exhaustion for the final request.
      final stop =
          finishReason ??
          (repeated
              ? 'the same calls repeated'
              : executed >= maxCalls
              ? 'the tool call budget is exhausted'
              : rounds >= maxRounds
              ? 'the tool rounds are exhausted'
              : stalled >= maxStalledRounds
              ? 'consecutive rounds made no progress'
              : null);
      final finalOnly = stop != null;
      // Only a whole-document request withholds an answer while reads remain.
      // Other questions receive the gaps as disclosure and keep their text.
      final enforceReads = forceFullRead && !finalOnly && missingReads != null;
      final guidance = [
        if (finalOnly)
          'Tools are disabled because $stop. Answer the latest question in its language using only the supplied content and verified tool results. A file listing is not evidence of its contents. State what is missing when it matters, and do not claim an unconfirmed action. Return plain Markdown without tool calls.',
        if (finalOnly && missingReads != null)
          'The following reads remain outstanding. Report the gaps in your answer: $missingReads',
        if (enforceReads && readReminder != null) readReminder,
        if (!finalOnly && !forceFullRead && missingReads != null) missingReads,
        if (!finalOnly && refusedLastRound && blocked) _repetitionGuidance,
        if (repairing) 'Your previous response contained invalid tool markup. No calls from that response ran. Keep the verified results. Use only native function calls to obtain any missing source or queue the requested review. Never print tool markup. If you cannot continue, name the missing source and what remains unverified.',
      ].join('\n');
      if (repairing || finalOnly || rounds > 0) {
        cancel.onProgress?.call(
          repairing
              ? AgentProgress.repairing
              : finalOnly
              ? AgentProgress.finishing
              : AgentProgress.continuing,
        );
      }
      cancel.check();
      var started = false;
      final stream = _AgentText((text) {
        cancel.check();
        // A premature conclusion may be discarded when pages are outstanding.
        if (enforceReads) return;
        if (!started && replies.isNotEmpty) onDelta('\n\n');
        started = true;
        onDelta(text);
      });
      late ModelTurn turn;
      try {
        turn = await infer(finalOnly, guidance, stream.add);
      } on AppError catch (e) {
        cancel.check();
        if (e.code == AppErrorCode.modelOutputLimit ||
            e.code == AppErrorCode.modelStreamInterrupted) {
          stream.finish();
        }
        if (!protocolStopped || e.code != AppErrorCode.modelResponseInvalid) {
          rethrow;
        }
        throw ModelToolProtocolError(_readPages());
      }
      cancel.check();
      stream.finish();
      // Responses may supply the authoritative text only in the terminal item.
      final terminal = _AgentText((_) {})..add(turn.text);
      // Provider-issued calls stay valid even when the text channel leaked.
      // Only the text is dropped; nothing printed as markup is ever run.
      final leaked = stream.leaked || terminal.leaked;
      turn = turn.withUniqueCallIds(ids);
      if (leaked && turn.calls.isEmpty) {
        if (finalOnly) throw ModelToolProtocolError(_readPages());
        if (repairs >= maxRepairs) {
          repairing = false;
          protocolStopped = true;
          finishReason = 'native tool formatting failed after a correction';
        } else {
          repairs++;
          repairing = true;
        }
        continue;
      }
      repairing = false;
      if (turn.calls.isEmpty) {
        if (enforceReads) {
          if (readReminder == null) {
            readReminder = missingReads;
          } else {
            finishReason = 'the requested reads did not continue';
          }
          continue;
        }
        if (turn.text.trim().isEmpty) {
          if (protocolStopped) throw ModelToolProtocolError(_readPages());
          throw const AppError(AppErrorCode.modelResponseInvalid);
        }
        await validateScope();
        cancel.check();
        if (protocolStopped) interruptedPages = _readPages();
        return [...replies, turn.text].join('\n\n');
      }
      if (protocolStopped) throw ModelToolProtocolError(_readPages());
      final body = leaked ? null : turn.text;
      if (finalOnly) {
        // Tools are disabled here. Calls the model still emits are dropped;
        // the text already paid for is the answer.
        final text = [
          ...replies,
          if (body != null && body.trim().isNotEmpty) body,
        ].join('\n\n');
        if (text.trim().isEmpty) throw const AppError(AppErrorCode.aiToolLimit);
        await validateScope();
        cancel.check();
        return text;
      }
      readReminder = null;
      if (body != null && body.trim().isNotEmpty) replies.add(body);
      await (validateBatch?.call([for (final call in turn.calls) call.name]) ??
          validateScope());
      rounds++;
      continuation.addAll(turn.continuation);
      final latest = <String, List<String>>{};
      final seen = {for (final call in turn.calls) _signature(call)};
      final useful = <String>{};
      var progressed = false, refusedThisRound = false;
      for (final (index, call) in turn.calls.indexed) {
        cancel.check();
        final locator = locatorTools.contains(call.name);
        final signature = _signature(call);
        final String output;
        if (_repeated(repeats[signature])) {
          refusedThisRound = true;
          output = _repeatedCallOutput;
        } else if (index >= maxBatchCalls) {
          output = '{"status":"$batchLimitStatus"}';
        } else if (!locator && executed >= maxCalls) {
          output = '{"status":"tool_budget_exhausted"}';
        } else {
          cancel.onProgress?.call(switch (call.name) {
            'read_markdown' => AgentProgress.reading,
            'git_status' || 'git_diff' => AgentProgress.inspectingGit,
            'propose_markdown_edit' ||
            'git_stage' ||
            'git_commit' => AgentProgress.preparingReview,
            _ => AgentProgress.usingTool,
          });
          cancel.check();
          final read = call.name == 'read_markdown';
          cancel.recordTool(
            read: read,
            repeated: read && !readSignatures.add(signature),
          );
          output = await execute(call);
          // Consent ends this submission. Never run later calls in the
          // batch or wait for another inference to display the request.
          if (awaitingConsent?.call() == true) {
            await validateScope();
            cancel.check();
            return replies.join('\n\n');
          }
          if (!locator) executed++;
          latest.putIfAbsent(signature, () => []).add(output);
        }
        cancel.check();
        if (!_stalled(output)) {
          progressed = true;
          useful.add(signature);
        }
        continuation.add(call.result(protocol, output));
      }
      stalled = progressed ? 0 : stalled + 1;
      // Each call that ran is compared with its previous results; refused
      // calls keep their count and absent ones are forgotten.
      final moved = latest.entries.any(
        (entry) =>
            useful.contains(entry.key) &&
            !listEquals(results[entry.key], entry.value),
      );
      for (final signature in latest.keys) {
        final output = latest[signature]!;
        final before = results[signature];
        repeats[signature] = before != null && listEquals(before, output)
            ? (repeats[signature] ?? 0) + 1
            : 1;
        results[signature] = output;
      }
      repeats.removeWhere((signature, _) => !seen.contains(signature));
      results.removeWhere((signature, _) => !seen.contains(signature));
      // A useful result that differs from any before it is new information:
      // the state moved on, so a refusal it followed is lifted.
      if (moved) repeats.removeWhere((_, count) => _repeated(count));
      blocked = repeats.values.any(_repeated);
      refusedRounds = !blocked
          ? 0
          : refusedThisRound
          ? refusedRounds + 1
          : refusedRounds;
      refusedLastRound = refusedThisRound;
    }
  }

  static bool _repeated(int? identicalRounds) =>
      identicalRounds != null && identicalRounds >= repeatLimit;

  static bool _stalled(String output) {
    try {
      final result = jsonDecode(output);
      return result is Map && stalledStatuses.contains(result['status']);
    } on FormatException {
      return false;
    }
  }

  List<ModelReadPage> _readPages() {
    final pages = <ModelReadPage>[];
    for (final item in continuation) {
      if (item['role'] != 'tool' && item['type'] != 'function_call_output') {
        continue;
      }
      final result = jsonDecode((item['content'] ?? item['output']) as String);
      if (result case {
        'status': 'ok',
        'path': final String path,
        'offset_utf16': final int offset,
        'content': final String content,
      }) {
        final start = switch (result) {
          {'range_utf16': [final int start, _]} => start,
          {'start_utf16': final int start} => start,
          _ => null,
        };
        if (start == null || content.isEmpty) continue;
        pages.add((
          path: path,
          from: start + offset,
          to: start + offset + content.length,
        ));
      }
    }
    return List.unmodifiable(pages);
  }

  static String _signature(ModelToolCall call) {
    try {
      final args = jsonDecode(call.arguments);
      if (args is Map<String, dynamic>) {
        return jsonEncode([
          call.name,
          {for (final key in args.keys.toList()..sort()) key: args[key]},
        ]);
      }
    } on FormatException {
      // Invalid arguments still go through the normal tool error path.
    }
    return jsonEncode([call.name, call.arguments]);
  }
}

/// Buffer only a potential marker across SSE chunks. Markdown examples in
/// inline code or fenced blocks are ordinary text. Never interpret arguments
/// from the content channel.
class _AgentText {
  _AgentText(this.emit);
  final void Function(String) emit;
  static const _markers = ['<｜｜DSML｜｜', '<||DSML||', '<｜DSML｜', '<|DSML|'];
  static const _backtick = 96, _tilde = 126, _lt = 60, _tab = 9;
  String _pending = '';
  bool leaked = false;
  _Code _code = _Code.plain;
  // Backtick or tilde run being measured. Three or more at the start of a
  // line open a fenced block; a shorter backtick run opens an inline span.
  int _candidate = 0, _run = 0;
  bool _runAtStart = false;
  // Open fenced block: its character, the opening length and the line being
  // read. Only a line of whitespace plus a long enough run of the same
  // character closes it.
  int _fence = 0, _length = 0, _closer = 0;
  _Line _line = _Line.leading;
  // Open inline span: the length of its opening backtick run and of the run
  // being read. Only an equal run closes it.
  int _ticks = 0, _seen = 0;
  // Line start, before or within up to three spaces.
  bool _start = true;
  int _indent = 0;

  void add(String delta) {
    if (leaked) return;
    final text = _pending + delta;
    _pending = '';
    void endRun() {
      if (_run >= 3 && _runAtStart) {
        _fence = _candidate;
        _length = _run;
        _line = _Line.other;
        _code = _Code.fence;
      } else if (_candidate == _backtick) {
        _ticks = _run;
        _seen = 0;
        _code = _Code.inline;
      } else {
        _code = _Code.plain;
      }
    }

    // True when scanning must stop: a marker leaked or may be completed by
    // the next chunk.
    bool plain(int unit, bool atStart, int i) {
      if (unit == _backtick || unit == _tilde && atStart) {
        _candidate = unit;
        _run = 1;
        _runAtStart = atStart;
        _code = _Code.candidate;
      } else if (unit == _lt) {
        for (final marker in _markers) {
          if (text.startsWith(marker, i)) {
            leaked = true;
          } else if (text.length - i < marker.length &&
              marker.startsWith(text.substring(i))) {
            _pending = text.substring(i);
          } else {
            continue;
          }
          if (i > 0) emit(text.substring(0, i));
          return true;
        }
      }
      return false;
    }

    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      final atStart = _start;
      if (unit == 10 || unit == 13) {
        if (_code == _Code.candidate) endRun();
        if (_code == _Code.fence &&
            (_line == _Line.trailing ||
                _line == _Line.run && _closer >= _length)) {
          _code = _Code.plain;
        }
        _line = _Line.leading;
        _start = true;
        _indent = 0;
        continue;
      }
      if (atStart) {
        if (unit == 32) {
          if (++_indent > 3) _start = false;
        } else {
          _start = false;
        }
      }
      var stop = false;
      switch (_code) {
        case _Code.plain:
          stop = plain(unit, atStart, i);
        case _Code.candidate:
          if (unit == _candidate) {
            _run++;
          } else {
            final wasTilde = _candidate == _tilde;
            endRun();
            // A short tilde run is ordinary text; its next character counts.
            if (wasTilde && _code == _Code.plain) {
              stop = plain(unit, atStart, i);
            }
          }
        case _Code.inline:
          if (unit == _backtick) {
            if (++_seen == _ticks) {
              _ticks = 0;
              _seen = 0;
              _code = _Code.plain;
            }
          } else {
            _seen = 0;
          }
        case _Code.fence:
          switch (_line) {
            case _Line.leading:
              if (unit == 32) break;
              _line = unit == _fence ? _Line.run : _Line.other;
              _closer = 1;
            case _Line.run:
              if (unit == _fence) {
                _closer++;
              } else {
                _line = (unit == 32 || unit == _tab) && _closer >= _length
                    ? _Line.trailing
                    : _Line.other;
              }
            case _Line.trailing:
              if (unit != 32 && unit != _tab) _line = _Line.other;
            case _Line.other:
              break;
          }
      }
      if (stop) return;
    }
    if (text.isNotEmpty) emit(text);
  }

  void finish() {
    if (_pending.isNotEmpty) emit(_pending);
  }
}

enum _Code { plain, candidate, inline, fence }

enum _Line { leading, run, trailing, other }
