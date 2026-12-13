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

/// A request-local index over authorized, successful pairs. Scan once, even
/// when fitting many candidate prefixes across multiple tool rounds.
class HistoryDigest {
  HistoryDigest(this._history, {this.prompt = ''});

  final List<ChatMessage> _history;
  final String prompt;
  late final _points = _collect();

  static final _kinds = {
    'open': RegExp(
      r'待办|待验|未完成|\b(todo|pending|remaining)\b',
      caseSensitive: false,
    ),
    'decision': RegExp(
      r'约定|确认|决定|改用|\b(agreed|decision|decided)\b',
      caseSensitive: false,
    ),
    'goal': RegExp(
      r'目标|要求|\b(goal|require|requirement)\b',
      caseSensitive: false,
    ),
  };
  static final _source = RegExp(
    r'引用|@\S+|\.md\b|\b(reference|cite)\b',
    caseSensitive: false,
  );
  static final _locator = RegExp(
    r'(?:^|[\s，,。；;()（）])([^\s，,。；;()（）]+?\.md\b(?:#[^\s，,。；;()（）]+)?|@[^\s，,。；;()（）]+)',
    caseSensitive: false,
  );
  static final _ignore = RegExp(
    r'仅举例|不采用|仅供参考|\b(example only|not adopted)\b',
    caseSensitive: false,
  );
  static final _update = RegExp(
    r'^(?:请)?(?:撤销|撤回|取消|作废|替代|取代|revoke\s+|cancel\s+|supersede\s+)(.+)$',
    caseSensitive: false,
  );
  static final _done = RegExp(
    r'^(?:待办)?(.+?)(?:已完成|已办结| done)$',
    caseSensitive: false,
  );
  static final _ending = RegExp(r'(?:的)?(?:要求|决定|约定)$');
  static final _lines = RegExp(r'[\n\r。；;]+');
  static final _clauses = RegExp(
    r'[，,](?=\s*(?:撤销|撤回|取消|作废|替代|取代|待办|决定|约定|\S+\s*已完成))',
  );

  List<_Point> _collect() {
    final points = <_Point>[];
    for (var i = 0; i <= _history.length; i++) {
      final current = i == _history.length;
      final message = current
          ? ChatMessage(ChatRole.user, prompt)
          : _history[i];
      final user = message.role == ChatRole.user;
      for (final line in message.text.split(_lines)) {
        if (_ignore.hasMatch(line)) continue;
        for (final raw in line.split(_clauses)) {
          final clause = raw.trim();
          if (clause.isEmpty) continue;
          if (user) {
            final done = _done.firstMatch(clause);
            final change = done ?? _update.firstMatch(clause);
            if (change != null) {
              final target = change[1]!.trim().replaceFirst(_ending, '').trim();
              final matches = points
                  .where((p) => p.matches(target, todo: done != null))
                  .take(2)
                  .toList();
              if (matches.length == 1) {
                final old = matches.single;
                points.remove(old);
                // A citation can share a sentence with the superseded rule.
                // Preserve the locator alone, never the obsolete instruction.
                for (final match in _locator.allMatches(old.text)) {
                  points.add(_Point(old.index, 'reference', match[1]!));
                }
              } else if (!current) {
                points.add(_Point(i, 'unresolved_update', clause));
              }
              continue;
            }
          }
          if (current) continue;
          final kind = user
              ? _kinds.entries
                    .where((e) => e.value.hasMatch(clause))
                    .firstOrNull
                    ?.key
              : null;
          if (kind != null) {
            points.add(_Point(i, kind, clause));
          } else if (_source.hasMatch(clause)) {
            points.add(_Point(i, 'reference', clause));
          }
        }
      }
    }
    return points;
  }

  /// [end] is an exclusive message index at a complete pair boundary.
  /// Compact mode may discard incidental prose, never an indexed item.
  Map<String, Object> summarize(int end, {bool compact = false}) {
    final points = _points;
    return {
      'covered_turns': [1, end ~/ 2],
      'key_points': [
        for (final point in points)
          if (point.index < end)
            {
              'turn': point.index ~/ 2 + 1,
              'role': _history[point.index].role.name,
              'kind': point.kind,
              'excerpt': point.text,
            },
      ],
      'reviews': [
        for (var i = 1; i < end; i += 2)
          if (_history[i].review.isNotEmpty && _history[i].review != 'none')
            {'turn': i ~/ 2 + 1, 'status': _history[i].review},
      ],
      if (end > 0 &&
          !_ignore.hasMatch(_history.first.text) &&
          !_kinds.values.any((re) => re.hasMatch(_history.first.text)) &&
          !_source.hasMatch(_history.first.text))
        'first_question_excerpt': contextPage(
          _history.first.text,
          0,
          limit: compact ? 48 : 140,
        )['content']!,
    };
  }
}

class _Point {
  const _Point(this.index, this.kind, this.text);
  final int index;
  final String kind, text;

  bool matches(String target, {required bool todo}) {
    if (target.isEmpty ||
        (todo && kind != 'open') ||
        kind == 'reference' ||
        kind == 'unresolved_update') {
      return false;
    }
    if (RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(target)) {
      return RegExp(
        '\\b${RegExp.escape(target)}\\b',
        caseSensitive: false,
      ).hasMatch(text);
    }
    return text.contains(target);
  }
}

Map<String, Object> historyDigest(
  List<ChatMessage> history,
  int end, {
  bool compact = false,
}) => HistoryDigest(history).summarize(end, compact: compact);
