import 'dart:convert';
import 'dart:math' as math;

import '../core/errors/app_error.dart';

/// A cursor counts UTF-16 code units within the authorized snapshot only.
Map<String, Object> contextPage(String text, int offset, {int limit = 2048}) {
  bool low(int i) =>
      i < text.length &&
      text.codeUnitAt(i) >= 0xdc00 &&
      text.codeUnitAt(i) <= 0xdfff;
  if (offset < 0 || offset > text.length || low(offset)) {
    throw const FormatException('Invalid page offset');
  }
  var end = math.min(text.length, offset + limit);
  if (low(end)) end--;
  return {
    'content': text.substring(offset, end),
    'offset_utf16': offset,
    'total_utf16': text.length,
    'next_offset_utf16': end < text.length ? end : -1,
  };
}

/// Local operating caps. Reserve space for the response before selecting input.
class ContextBudget {
  const ContextBudget(this.windowTokens, {this.outputTokens});
  final int windowTokens;

  /// Reserve fixed by the caller. Null scales it with the window.
  final int? outputTokens;

  /// Window assumed for a model that declares none and has no known value.
  static const defaultWindowTokens = 32768;
  static const minOutputTokens = 2048, maxOutputTokens = 4096;

  /// Reserve for a caller that sets none: a tenth of the window, so a 16K
  /// window keeps 2,048 for the response and 41K or more reserves 4,096.
  static int outputReserve(int windowTokens) =>
      (windowTokens * .1).round().clamp(minOutputTokens, maxOutputTokens);
  static ContextBudget forModel(int? declaredWindow) =>
      ContextBudget(declaredWindow ?? defaultWindowTokens);

  int get responseTokens => outputTokens ?? outputReserve(windowTokens);
  int get inputTokens => windowTokens - responseTokens;

  /// Largest UTF-8 size of one estimated token. ASCII and CJK text both cost
  /// three wire bytes per token, so byte budgets can be derived from tokens.
  static const bytesPerToken = 3;
  static const _asciiPerToken = 3;

  /// Input tokens estimated for a JSON request body. Without a tokenizer,
  /// ASCII allows about three characters per token and every other UTF-16
  /// unit counts as one token, which is closer than one token per UTF-8 byte
  /// for CJK text. Server usage calibrates the result after the first round.
  static int estimateJson(String encoded) {
    var ascii = 0, other = 0;
    for (var i = 0; i < encoded.length; i++) {
      if (encoded.codeUnitAt(i) < 0x80) {
        ascii++;
      } else {
        other++;
      }
    }
    return other + (ascii + _asciiPerToken - 1) ~/ _asciiPerToken;
  }

  int estimate(Object payload) => estimateJson(jsonEncode(payload));

  /// Exact UTF-8 size of an encoded JSON body. This is the unit of the
  /// transport's hard limit and is unrelated to [estimateJson].
  static int wireBytes(String encoded) => utf8.encode(encoded).length;

  void check(int tokens) {
    if (tokens > inputTokens) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
  }
}
