/// CodeMirror tokenization for read-only viewers. Unlike editor proposals it
/// accepts a prefix spanning multiple viewport pages, preserving mode state.
library;

import 'dart:math' as math;

import 'package:flark/code.dart';
import 'package:flark_codemirror/flark_codemirror.dart';
// The pinned mode implementation is the same one FlarkCodeMirror invokes.
// ignore: implementation_imports
import 'package:flark_codemirror/src/highlight.dart' show codeMirrorKind;
// ignore: implementation_imports
import 'package:flark_codemirror/src/mode.dart'
    show LineList, ModeConfig, readToken, splitLines, streamFor;

/// Returns only styled tokens in the requested range. Earlier tokens advance
/// the same lexer state, but are not converted to Flark tokens or retained.
List<CodeToken> highlightResourcePage(
  String prefix,
  String language,
  int startOffset,
) {
  if (prefix.length <= FlarkCodeMirror.maxCodeUnits) {
    return [
      for (final token in FlarkCodeMirror().highlight(prefix, language).tokens)
        if (token.kind != null && token.end > startOffset)
          CodeToken(math.max(token.start, startOffset), token.end, token.kind),
    ];
  }
  final mode =
      (language == 'html'
              ? CodeMirrorLanguages.html
              : CodeMirrorLanguages.javascript)
          .mode(const ModeConfig());
  final tokens = <CodeToken>[];
  try {
    final state = mode.startState();
    final (:lines, :starts) = splitLines(prefix);
    final oracle = LineList(lines);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i], offset = starts[i];
      oracle.line = i;
      final stream = streamFor(mode, line, oracle);
      if (line.isEmpty) mode.blankLine(state);
      while (!stream.eol()) {
        final style = readToken(mode, stream, state);
        final end = offset + stream.pos;
        if (style == null || end <= startOffset) continue;
        final kind = codeMirrorKind(style, line, stream.start, stream.pos);
        if (kind != null) {
          tokens.add(
            CodeToken(math.max(startOffset, offset + stream.start), end, kind),
          );
        }
      }
    }
  } on Object {
    // Like Flark's editor path, a failing mode leaves the remaining text plain.
  }
  return tokens;
}
