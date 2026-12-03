import 'dart:convert';
import 'dart:math' as math;

import '../core/errors/app_error.dart';
import 'chat_session.dart';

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
  const ContextBudget(this.windowTokens, {this.outputTokens = 4096});
  final int windowTokens, outputTokens;
  static ContextBudget forModel(int? declaredWindow) =>
      ContextBudget(declaredWindow ?? 16384);

  int get inputTokens => windowTokens - outputTokens;
  // One token per UTF-8 byte is a conservative fallback without a tokenizer.
  int estimate(Object payload) => utf8.encode(jsonEncode(payload)).length;

  void check(int tokens) {
    if (tokens > inputTokens) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
  }
}

/// Extractive, request-local summary with one-based eligible turn numbers.
Map<String, Object> historyDigest(
  List<ChatMessage> history,
  int end, {
  bool compact = false,
}) {
  String excerpt(String value) =>
      contextPage(value, 0, limit: compact ? 48 : 140)['content'] as String;
  final important = <String, Map<String, Object>>{};
  final fields = {
    'goal': RegExp(r'目标|要求|goal|require', caseSensitive: false),
    'decision': RegExp(
      r'约定|确认|决定|agreed|decision|decided',
      caseSensitive: false,
    ),
    'open': RegExp(r'待办|待验|未完成|todo|pending|remaining', caseSensitive: false),
  };
  for (var i = 0; i < end; i++) {
    final message = history[i];
    for (final field in fields.entries) {
      final match = field.value.firstMatch(message.text);
      if (match == null) continue;
      final start = message.text.lastIndexOf('\n', match.start) + 1;
      final from = match.start - start > 80 ? match.start : start;
      important[field.key] = {
        'turn': i ~/ 2 + 1,
        'role': message.role.name,
        'excerpt': excerpt(message.text.substring(from)),
      };
    }
    if (message.review.isNotEmpty && message.review != 'none') {
      important['review'] = {'turn': i ~/ 2 + 1, 'status': message.review};
    }
  }
  return {
    'covered_turns': [1, end ~/ 2],
    'key_points': important,
    'excerpts': [
      for (var i = 0; i + 1 < end; i += 2)
        if (compact ? i == 0 : i < 8 || i >= end - 8)
          {
            'turn': i ~/ 2 + 1,
            'user': excerpt(history[i].text),
            'assistant': excerpt(history[i + 1].text),
            'review': history[i + 1].review,
          },
    ],
  };
}
