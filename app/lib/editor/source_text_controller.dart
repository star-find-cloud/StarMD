import 'package:flutter/widgets.dart';

import '../files/document_store.dart';

/// Presentation uses logical LF lines; the session retains original separators.
String logicalLines(String text) => text.replaceAll(RegExp(r'\r\n?|\n'), '\n');

String preferredLineEnding(String text) {
  final counts = <String, int>{};
  for (final match in RegExp(r'\r\n|\r|\n').allMatches(text)) {
    counts.update(match[0]!, (n) => n + 1, ifAbsent: () => 1);
  }
  var selected = '\n';
  var maximum = 0;
  for (final entry in counts.entries) {
    if (entry.value > maximum) {
      selected = entry.key;
      maximum = entry.value;
    }
  }
  return selected;
}

int _rawOffset(String raw, int logicalOffset) {
  var i = 0;
  for (var logical = 0; logical < logicalOffset; logical++) {
    if (raw.codeUnitAt(i) == 13 &&
        i + 1 < raw.length &&
        raw.codeUnitAt(i + 1) == 10) {
      i++;
    }
    i++;
  }
  return i;
}

class SourceTextController extends TextEditingController {
  SourceTextController(this.session)
    : lineEnding = preferredLineEnding(session.text),
      _previous = logicalLines(session.text),
      super(text: logicalLines(session.text)) {
    _remember(_previous, session.text);
    addListener(_apply);
  }
  final DocumentSession session;
  final String lineEnding;
  String _previous;
  final _history = <String, String>{};
  int _historyUnits = 0;
  Set<String>? _retainedHistory;

  /// Match byte-preserving snapshots to the live engine's bounded undo/redo
  /// history, plus its current composition. Never evict a reachable revision.
  void retainHistory(Iterable<String> sources) {
    final retained = _retainedHistory = sources.toSet();
    _history.removeWhere((view, raw) {
      if (retained.contains(view)) return false;
      _historyUnits -= view.length + raw.length;
      return true;
    });
  }

  int rawOffsetForLogical(int offset) => _rawOffset(session.text, offset);
  String? _plannedRaw;
  bool _restoreCachedText = true;

  /// Ordinary live input changes the current raw branch. Only recognized
  /// history moves can use the logical-text cache as a fallback.
  void applyLiveValue(TextEditingValue next, {required bool historyMove}) {
    final previous = _restoreCachedText;
    _restoreCachedText = historyMove;
    try {
      value = next;
    } finally {
      _restoreCachedText = previous;
    }
  }

  /// Engine history identifies states by visible source. Reject a reviewed edit
  /// that would alias two different raw byte layouts to the same undo state.
  bool canPreserveRawHistory(String raw) {
    final previous = _history[logicalLines(raw)];
    return previous == null || previous == raw;
  }

  /// Supply exact separators for a multi-line edit whose changed cells are
  /// disjoint in source. Only the synchronous, matching engine edit uses it.
  T withRawText<T>(String raw, T Function() edit) {
    final previous = _plannedRaw;
    _plannedRaw = raw;
    try {
      return edit();
    } finally {
      _plannedRaw = previous;
    }
  }

  void _remember(String view, String raw) {
    if (_history.containsKey(view)) return;
    _history[view] = raw;
    _historyUnits += view.length + raw.length;
    if (_retainedHistory != null) return;
    // Keep the current raw baseline even if CRLF makes a single large
    // snapshot exceed the optional history budget before the first edit.
    while (_history.length > 1 &&
        (_history.length > 32 || _historyUnits > 2 * 1024 * 1024)) {
      final key = _history.keys.first;
      _historyUnits -= key.length + _history.remove(key)!.length;
    }
  }

  void _apply() {
    final next = logicalLines(text);
    if (next == _previous) return;
    final planned = _plannedRaw;
    final restored = planned != null && logicalLines(planned) == next
        ? planned
        : _restoreCachedText
        ? _history[next]
        : null;
    if (restored != null) {
      session.edit(restored);
    } else {
      var prefix = 0;
      while (prefix < _previous.length &&
          prefix < next.length &&
          _previous.codeUnitAt(prefix) == next.codeUnitAt(prefix)) {
        prefix++;
      }
      var suffix = 0;
      while (suffix < _previous.length - prefix &&
          suffix < next.length - prefix &&
          _previous.codeUnitAt(_previous.length - suffix - 1) ==
              next.codeUnitAt(next.length - suffix - 1)) {
        suffix++;
      }
      final start = _rawOffset(session.text, prefix);
      final end = _rawOffset(session.text, _previous.length - suffix);
      session.edit(
        session.text.replaceRange(
          start,
          end,
          next
              .substring(prefix, next.length - suffix)
              .replaceAll('\n', lineEnding),
        ),
      );
    }
    _previous = next;
    _remember(next, session.text);
  }
}
