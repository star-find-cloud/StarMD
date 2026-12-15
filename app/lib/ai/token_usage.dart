/// One dispatched HTTP request. Null counts mean the provider didn't report
/// them. Payload bytes are measured before sending and are never token counts.
class TokenUsage {
  const TokenUsage({
    required this.at,
    required this.bytes,
    this.input,
    this.output,
    this.total,
    this.cached,
    this.reasoning,
    this.tools = 0,
    this.reads = 0,
    this.repeatedReads = 0,
  });

  final DateTime at;
  final int bytes, tools, reads, repeatedReads;
  final int? input, output, total, cached, reasoning;

  static int? _count(Object? n) => n is int && n >= 0 ? n : null;
  static int? _subset(int? count, int? whole) =>
      count != null && whole != null && count <= whole ? count : null;

  /// Usage frames are snapshots of the same request, never increments.
  TokenUsage reported(Map usage) {
    int? detail(Object? details, String key) =>
        details is Map ? _count(details[key]) : null;
    var i = _count(usage['prompt_tokens'] ?? usage['input_tokens']);
    var o = _count(usage['completion_tokens'] ?? usage['output_tokens']);
    var t = _count(usage['total_tokens']);
    if (i == null && o == null && t == null) return this;
    if (i != null && o != null) t ??= i + o;
    if (t != null) {
      if ((i != null && t < i) ||
          (o != null && t < o) ||
          (i != null && o != null && t != i + o)) {
        return this;
      }
      if (i != null) o ??= t - i;
      if (o != null) i ??= t - o;
    }
    if (total != null && t == null) return this;
    // Some streams finish with the same total but omit the breakdown.
    if (t != null && t == total && i == null && o == null) return this;
    final hit =
        _count(usage['prompt_cache_hit_tokens']) ??
        detail(
          usage['prompt_tokens_details'] ?? usage['input_tokens_details'],
          'cached_tokens',
        ) ??
        (i == input ? cached : null);
    final thought =
        detail(
          usage['completion_tokens_details'] ?? usage['output_tokens_details'],
          'reasoning_tokens',
        ) ??
        (o == output ? reasoning : null);
    return TokenUsage(
      at: at,
      bytes: bytes,
      input: i,
      output: o,
      total: t,
      cached: _subset(hit, i),
      reasoning: _subset(thought, o),
      tools: tools,
      reads: reads,
      repeatedReads: repeatedReads,
    );
  }

  TokenUsage withTool({required bool read, required bool repeated}) =>
      TokenUsage(
        at: at,
        bytes: bytes,
        input: input,
        output: output,
        total: total,
        cached: cached,
        reasoning: reasoning,
        tools: tools + 1,
        reads: reads + (read ? 1 : 0),
        repeatedReads: repeatedReads + (read && repeated ? 1 : 0),
      );

  Map<String, Object> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'bytes': bytes,
    'input': ?input,
    'output': ?output,
    'total': ?total,
    'cached': ?cached,
    'reasoning': ?reasoning,
    if (tools > 0) 'tools': tools,
    if (reads > 0) 'reads': reads,
    if (repeatedReads > 0) 'repeatedReads': repeatedReads,
  };

  /// Optional statistics must not prevent older conversations from opening.
  static TokenUsage? restore(Object? data) {
    if (data is! Map || data['at'] is! String) return null;
    final at = DateTime.tryParse(data['at']);
    final bytes = _count(data['bytes']);
    if (at == null || bytes == null) return null;
    final input = _count(data['input']);
    final output = _count(data['output']);
    return TokenUsage(
      at: at.toLocal(),
      bytes: bytes,
      input: input,
      output: output,
      total: _count(data['total']),
      cached: _subset(_count(data['cached']), input),
      reasoning: _subset(_count(data['reasoning']), output),
      tools: _count(data['tools']) ?? 0,
      reads: _count(data['reads']) ?? 0,
      repeatedReads: _count(data['repeatedReads']) ?? 0,
    );
  }
}

/// Totals of known values only. Cache hits and reasoning are subsets.
class UsageTotals {
  UsageTotals(Iterable<TokenUsage> items) {
    for (final item in items) {
      requests++;
      bytes += item.bytes;
      tools += item.tools;
      reads += item.reads;
      repeatedReads += item.repeatedReads;
      if (item.input case final n?) {
        input = (input ?? 0) + n;
      } else {
        missingInput++;
      }
      if (item.output case final n?) {
        output = (output ?? 0) + n;
      } else {
        missingOutput++;
      }
      if (item.total case final n?) {
        total = (total ?? 0) + n;
      } else {
        unknown++;
      }
      if (item.cached case final n?) {
        cached = (cached ?? 0) + n;
      } else {
        missingCache++;
      }
      if (item.reasoning case final n?) {
        reasoning = (reasoning ?? 0) + n;
      } else {
        missingReasoning++;
      }
    }
  }

  int requests = 0,
      unknown = 0,
      bytes = 0,
      tools = 0,
      reads = 0,
      repeatedReads = 0;
  int missingInput = 0,
      missingOutput = 0,
      missingCache = 0,
      missingReasoning = 0;
  int? input, output, total, cached, reasoning;

  /// All rates are in the user's chosen currency per million tokens.
  double? estimate({
    required double inputRate,
    required double outputRate,
    required double cachedRate,
  }) {
    if (requests == 0 ||
        unknown > 0 ||
        missingInput > 0 ||
        missingOutput > 0 ||
        (missingCache > 0 && inputRate != cachedRate) ||
        [inputRate, outputRate, cachedRate].any((r) => !r.isFinite || r < 0)) {
      return null;
    }
    final hits = cached ?? 0;
    final cost =
        ((input! - hits) * inputRate +
            hits * cachedRate +
            output! * outputRate) /
        1000000;
    return cost.isFinite ? cost : null;
  }
}
