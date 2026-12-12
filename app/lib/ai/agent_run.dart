import 'dart:convert';

import 'package:flutter/foundation.dart' show mapEquals;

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
  final int maxRounds, maxCalls, maxStalledRounds;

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
    'path_not_authorized',
    'heading_index_unavailable',
    'heading_not_found',
    'heading_scope_unresolved',
    'proposal_already_queued',
    'save_document_first',
    'no_unstaged_change',
    'unknown_or_expired_ref',
    'repeated_call_blocked',
    'tool_budget_exhausted',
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
    String? Function()? readingGuidance,
    bool forceFullRead = false,
  }) async {
    final ids = <String>{};
    final replies = <String>[];
    var rounds = 0, executed = 0, repetitions = 0, stalled = 0;
    var previous = <String, int>{};
    var repairs = 0, lastRepairRound = -1, repairing = false;
    var protocolStopped = false;
    String? finishReason, readReminder;
    while (true) {
      cancel.check();
      final repeated = repetitions >= 3;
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
          'Tools are disabled because $stop. Answer the latest question in its language using only the supplied content and verified tool results. A file listing is not evidence of its contents. If evidence is missing, explain exactly what could not be verified. Do not claim to have read unread text or performed an unconfirmed action. Return plain Markdown without tool calls.',
        if (finalOnly && missingReads != null)
          'The following reads remain outstanding. Report the gaps in your answer: $missingReads',
        if (enforceReads && readReminder != null) readReminder,
        if (!finalOnly && !forceFullRead && missingReads != null) missingReads,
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
        if (!protocolStopped || e.code != AppErrorCode.modelResponseInvalid) {
          rethrow;
        }
        throw ModelToolProtocolError(_readPages());
      }
      cancel.check();
      stream.finish();
      // Responses may supply the authoritative text only in the terminal item.
      final terminal = _AgentText((_) {})..add(turn.text);
      if (stream.leaked || terminal.leaked) {
        if (finalOnly) throw ModelToolProtocolError(_readPages());
        if (rounds == lastRepairRound || repairs >= 2) {
          repairing = false;
          protocolStopped = true;
          finishReason = 'native tool formatting failed after a correction';
        } else {
          repairs++;
          lastRepairRound = rounds;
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
      if (finalOnly) throw const AppError(AppErrorCode.aiToolLimit);
      readReminder = null;
      if (turn.text.trim().isNotEmpty) replies.add(turn.text);
      if (!turn.calls.every((call) => ids.add(call.id))) {
        throw const AppError(AppErrorCode.modelResponseInvalid);
      }
      await validateScope();
      rounds++;
      final batch = <String, int>{};
      for (final call in turn.calls) {
        final key = _signature(call);
        batch[key] = (batch[key] ?? 0) + 1;
      }
      repetitions = mapEquals(previous, batch) ? repetitions + 1 : 1;
      previous = batch;
      continuation.addAll(turn.continuation);
      var progressed = false;
      for (final call in turn.calls) {
        cancel.check();
        final locator = locatorTools.contains(call.name);
        final String output;
        if (repetitions >= 3) {
          output = '{"status":"repeated_call_blocked"}';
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
          output = await execute(call);
          if (!locator) executed++;
        }
        cancel.check();
        if (!_stalled(output)) progressed = true;
        continuation.add(call.result(protocol, output));
      }
      stalled = progressed ? 0 : stalled + 1;
    }
  }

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

/// Buffer only a potential marker across SSE chunks. Quoted Markdown examples
/// are ordinary text. Never interpret arguments from the content channel.
class _AgentText {
  _AgentText(this.emit);
  final void Function(String) emit;
  static const _markers = ['<｜｜DSML｜｜', '<||DSML||', '<｜DSML｜', '<|DSML|'];
  String _pending = '';
  bool leaked = false;
  bool _quoted = false;

  void add(String delta) {
    if (leaked) return;
    final text = _pending + delta;
    _pending = '';
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 96) _quoted = !_quoted;
      if (_quoted || text.codeUnitAt(i) != 60) continue;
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
        return;
      }
    }
    if (text.isNotEmpty) emit(text);
  }

  void finish() {
    if (_pending.isNotEmpty) emit(_pending);
  }
}
