// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/util/src/patch.ts.
import 'opencode_file_edit.dart' show openCodeMatchTypography;

enum OpenCodePatchKind { add, delete, update }

typedef OpenCodePatchChange = ({
  OpenCodePatchKind kind,
  String path,
  String? moveTo,
  String added,
  List<OpenCodePatchChunk> chunks,
});

final class OpenCodePatchChunk {
  OpenCodePatchChunk(this.context);
  final String? context;
  final oldLines = <String>[];
  final newLines = <String>[];
  final _contextLine = <int, int>{};
  bool eof = false;
  bool get empty => oldLines.isEmpty && newLines.isEmpty;
}

const _begin = '*** Begin Patch';
const _end = '*** End Patch';
const _add = '*** Add File: ';
const _delete = '*** Delete File: ';
const _update = '*** Update File: ';
const _move = '*** Move to:';
const _eof = '*** End of File';

bool _boundary(String text) =>
    text == _end ||
    text.startsWith(_add) ||
    text.startsWith(_delete) ||
    text.startsWith(_update);

/// Parse the upstream multi-file patch syntax, not a shell invocation.
List<OpenCodePatchChange> parseOpenCodePatch(String patch) {
  final raw = patch.trim();
  final heredoc = RegExp(
    r'''^(?:cat\s+)?<<(['"]?)(\w+)\1\s*\n([\s\S]*?)\n\2\s*$''',
  ).firstMatch(raw);
  final lines = (heredoc?[3] ?? raw)
      .split('\n')
      .map(
        (line) =>
            line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
      )
      .toList();
  if (lines.first.trim() != _begin) {
    throw const FormatException(
      "The first line of the patch must be '*** Begin Patch'",
    );
  }
  if (lines.length < 2 || lines.last.trim() != _end) {
    throw const FormatException(
      "The last line of the patch must be '*** End Patch'",
    );
  }
  final result = <OpenCodePatchChange>[];
  final end = lines.length - 1;
  var index = 1;
  FormatException invalid(String reason, {int? at}) =>
      FormatException('Invalid hunk at line ${(at ?? index) + 1}: $reason');
  while (index < end) {
    final header = lines[index].trim();
    if (index == 1 &&
        header.startsWith('*** Environment ID:') &&
        header.substring('*** Environment ID:'.length).trim().isNotEmpty) {
      index++;
      continue;
    }
    final (kind, prefix) = switch (header) {
      _ when header.startsWith(_add) => (OpenCodePatchKind.add, _add),
      _ when header.startsWith(_delete) => (OpenCodePatchKind.delete, _delete),
      _ when header.startsWith(_update) => (OpenCodePatchKind.update, _update),
      _ => throw invalid("'$header' is not a valid hunk header."),
    };
    final path = header.substring(prefix.length).trim();
    final start = index++;
    String? moveTo;
    final added = StringBuffer();
    final chunks = <OpenCodePatchChunk>[];
    switch (kind) {
      case OpenCodePatchKind.add:
        while (index < end && !_boundary(lines[index].trim())) {
          final line = lines[index];
          if (!line.startsWith('+')) {
            throw invalid(
              "Invalid Add File line for '$path': expected a line starting with '+', got '${line.trim()}'",
            );
          }
          added.writeln(line.substring(1));
          index++;
        }
      case OpenCodePatchKind.delete:
        if (index < end && !_boundary(lines[index].trim())) {
          throw invalid(
            "Unexpected line after Delete File '$path': '${lines[index].trim()}'. Delete hunks do not contain body lines",
          );
        }
      case OpenCodePatchKind.update:
        while (index < end && lines[index].trimRight() == _eof) {
          index++;
        }
        final move = lines[index].trimRight();
        if (move == _move || move.startsWith('$_move ')) {
          moveTo = move.substring(_move.length).trim();
          if (moveTo.isEmpty) {
            throw invalid("Move destination for '$path' must not be empty");
          }
          index++;
        }
        var afterEof = false;
        while (index < end) {
          final line = lines[index];
          final marker = line.trimRight();
          final chunkStart = marker == '@@' || marker.startsWith('@@ ');
          if (afterEof) {
            if (marker.isEmpty) {
              index++;
              continue;
            }
            if (chunkStart) {
              afterEof = false;
            } else if (_boundary(marker)) {
              break;
            } else {
              throw invalid(
                "Expected update hunk to start with a @@ context marker, got: '$line'",
              );
            }
          }
          if (marker == _eof) {
            if (chunks.isNotEmpty) {
              if (chunks.last.empty) {
                throw invalid('Update hunk does not contain any lines');
              }
              chunks.last.eof = true;
              afterEof = true;
            }
            index++;
            continue;
          }
          if (_boundary(marker)) break;
          if (chunkStart) {
            if (chunks.isNotEmpty && chunks.last.empty) {
              throw invalid(
                "Unexpected line found in update hunk: '$line'. Every line should start with ' ', '+', or '-'",
              );
            }
            chunks.add(
              OpenCodePatchChunk(marker == '@@' ? null : marker.substring(3)),
            );
          } else {
            if (chunks.isEmpty) chunks.add(OpenCodePatchChunk(null));
            final chunk = chunks.last;
            if (line.isEmpty || line.startsWith(' ')) {
              final context = line.isEmpty ? '' : line.substring(1);
              chunk._contextLine[chunk.newLines.length] = chunk.oldLines.length;
              chunk.oldLines.add(context);
              chunk.newLines.add(context);
            } else if (line.startsWith('-')) {
              chunk.oldLines.add(line.substring(1));
            } else if (line.startsWith('+')) {
              chunk.newLines.add(line.substring(1));
            } else {
              throw invalid(
                chunk.empty
                    ? "Unexpected line found in update hunk: '$line'. Every line should start with ' ', '+', or '-'"
                    : "Expected update hunk to start with a @@ context marker, got: '$line'",
              );
            }
          }
          index++;
        }
        if (chunks.isEmpty) {
          throw invalid(
            "Update file hunk for path '$path' is empty",
            at: start,
          );
        }
        if (chunks.last.empty) {
          throw invalid('Update hunk does not contain any lines');
        }
    }
    result.add((
      kind: kind,
      path: path,
      moveTo: moveTo,
      added: added.toString(),
      chunks: chunks,
    ));
  }
  return result;
}

int _seek(
  List<String> lines,
  List<String> pattern,
  int start, {
  bool eof = false,
}) {
  if (pattern.isEmpty) return -1;
  final last = lines.length - pattern.length;
  if (last < start) return -1;
  final keys = <String Function(String)>[
    (line) => line,
    (line) => line.trimRight(),
    (line) => line.trim(),
    (line) => openCodeMatchTypography(line.trim()),
  ];
  for (final key in keys) {
    final match = pattern.map(key).toList();
    for (var offset = eof ? last : start; offset <= last; offset++) {
      var equal = true;
      for (var i = 0; i < match.length; i++) {
        if (key(lines[offset + i]) != match[i]) {
          equal = false;
          break;
        }
      }
      if (equal) return offset;
    }
  }
  return -1;
}

// The matcher uses an LF view, but context is not a replacement. Keep its
// actual bytes, and use the replaced line's own ending when one exists.
List<String> _preservePatchLines(
  List<String> source,
  List<String> endings,
  int start,
  int removed,
  List<String> replacement,
  Map<int, int> context,
  String fallback,
) {
  final result = <String>[];
  var oldStart = 0, newStart = 0;
  for (var i = 0; i <= replacement.length; i++) {
    final old = i == replacement.length ? removed : context[i];
    if (old == null ||
        old > removed ||
        (i < replacement.length && old == removed)) {
      continue;
    }
    for (var j = newStart; j < i; j++) {
      final from = oldStart + j - newStart;
      final ending = from < old ? endings[start + from] : fallback;
      result.add(replacement[j] + ending);
    }
    if (i < replacement.length) {
      result.add(source[start + old] + endings[start + old]);
      oldStart = old + 1;
      newStart = i + 1;
    }
  }
  return result;
}

/// Uses upstream exact, trailing whitespace, trim and typography match tiers.
/// [source] is strict UTF-8 text with the transport BOM already separated.
String deriveOpenCodePatch(
  String path,
  List<OpenCodePatchChunk> chunks,
  String source,
) {
  final raw = source.split('\n');
  if (raw.last.isEmpty) raw.removeLast();
  final endings = [for (final line in raw) line.endsWith('\r') ? '\r' : ''];
  final lines = [
    for (var i = 0; i < raw.length; i++)
      endings[i].isEmpty ? raw[i] : raw[i].substring(0, raw[i].length - 1),
  ];
  final crlf = endings.where((ending) => ending.isNotEmpty).length;
  final fallback = crlf > endings.length - crlf ? '\r' : '';
  final replacements =
      <({int start, int remove, List<String> insert, int ordinal})>[];
  var lineIndex = 0;
  for (final chunk in chunks) {
    if (chunk.context case final context? when context.isNotEmpty) {
      final found = _seek(lines, [context], lineIndex);
      if (found < 0) {
        throw FormatException("Failed to find context '$context' in $path");
      }
      lineIndex = found + 1;
    }
    var old = chunk.oldLines, next = chunk.newLines;
    if (old.isEmpty) {
      replacements.add((
        start: lines.length,
        remove: 0,
        insert: [for (final line in next) line + fallback],
        ordinal: replacements.length,
      ));
      continue;
    }
    var found = _seek(lines, old, lineIndex, eof: chunk.eof);
    if (found < 0 && old.last.isEmpty) {
      old = old.sublist(0, old.length - 1);
      if (next.isNotEmpty && next.last.isEmpty) {
        next = next.sublist(0, next.length - 1);
      }
      found = _seek(lines, old, lineIndex, eof: chunk.eof);
    }
    if (found < 0) {
      if (chunk.oldLines.every((line) => line.isEmpty)) {
        final expected = chunk.oldLines.length == 1
            ? 'an expected blank line'
            : '${chunk.oldLines.length} consecutive blank lines';
        throw FormatException('Failed to find $expected in $path');
      }
      throw FormatException(
        "Failed to find expected lines in $path:\n${chunk.oldLines.join('\n')}",
      );
    }
    replacements.add((
      start: found,
      remove: old.length,
      insert: _preservePatchLines(
        lines,
        endings,
        found,
        old.length,
        next,
        chunk._contextLine,
        fallback,
      ),
      ordinal: replacements.length,
    ));
    lineIndex = found + old.length;
  }
  replacements.sort(
    (a, b) => a.start == b.start
        ? a.ordinal.compareTo(b.ordinal)
        : a.start.compareTo(b.start),
  );
  for (final item in replacements.reversed) {
    raw.replaceRange(item.start, item.start + item.remove, item.insert);
  }
  return [...raw, ''].join('\n');
}
