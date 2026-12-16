// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/{plugin/glob,plugin/grep,search}.ts and ripgrep.ts.
// Host-only Dart execution for supported globs and literal matching, not an
// embedded Rust regex engine or a claim of ripgrep's full ignore parity.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../session/session_runner.dart';

const _defaultLimit = 100;
const _timeout = Duration(seconds: 30);
const _maxSubmatches = 100;
const _previewChars = 2000;
const _modelBytes = 50 * 1024;
const _limit = {'type': 'integer', 'minimum': 1};
const _string = {'type': 'string'};
const _boolean = {'type': 'boolean'};
const _entry = {
  'type': 'object',
  'required': ['path', 'type'],
  'properties': {
    'path': _string,
    'type': {
      'enum': ['file', 'directory'],
    },
  },
};
const openCodeGlobDescription =
    'Search file paths with a glob, for example **/*.md or src/**/*.{ts,tsx}. '
    'Uses this host workspace’s local ignore rules; hidden entries are optional.';
const openCodeGrepDescription =
    'Search file contents for literal text on this host. Narrow with path or a filename glob. '
    'General regular expressions require a compatible search backend.';

const Map<String, Object?> openCodeGlobInput = {
  'type': 'object',
  'required': ['pattern'],
  'additionalProperties': false,
  'properties': {
    'pattern': _string,
    'path': _string,
    'hidden': _boolean,
    'limit': _limit,
  },
};
const Map<String, Object?> openCodeGlobOutput = {
  'type': 'array',
  'items': _entry,
};
const Map<String, Object?> openCodeGrepInput = {
  'type': 'object',
  'required': ['pattern'],
  'additionalProperties': false,
  'properties': {
    'pattern': _string,
    'path': _string,
    'include': _string,
    'literal': _boolean,
    'caseSensitive': _boolean,
    'limit': _limit,
  },
};
const Map<String, Object?> openCodeGrepOutput = {
  'type': 'array',
  'items': {
    'type': 'object',
    'required': ['entry', 'line', 'offset', 'text', 'submatches'],
    'properties': {
      'entry': _entry,
      'line': _limit,
      'offset': {'type': 'integer', 'minimum': 0},
      'text': _string,
      'submatches': {
        'type': 'array',
        'items': {
          'type': 'object',
          'required': ['text', 'start', 'end'],
          'properties': {
            'text': _string,
            'start': {'type': 'integer', 'minimum': 0},
            'end': {'type': 'integer', 'minimum': 0},
          },
        },
      },
    },
  },
};

typedef _Json = Map<String, Object?>;

/// Caller supplies canonical native paths and a live hard-scope check.
/// Never follows symlinks or invokes a shell; incrementally emits matching
/// eligible files in native enumeration order, with one extra for truncation.
Future<SessionLocalToolResult> globOpenCodeFiles({
  required String absolutePath,
  required String workspaceRoot,
  required String pattern,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  bool hidden = false,
  int? limit,
  void Function()? check,
}) async {
  if (limit != null && limit <= 0) {
    return _failed('Limit must be a positive integer');
  }
  final _Glob? match;
  try {
    match = pattern.isEmpty ? null : _Glob(pattern);
  } on FormatException catch (error) {
    return _failed('Invalid glob in pattern: ${error.message}');
  }
  final search = _HostSearch(workspaceRoot, absolutePath, canAccess, check);
  try {
    final type = await search.rootType();
    if (type != FileSystemEntityType.directory) {
      return _failed(
        'Search path is not a directory: ${search.relative(absolutePath)}',
      );
    }
    final files = <String>[];
    final max = limit ?? _defaultLimit;
    await for (final path in search.files(
      absolutePath,
      hidden: hidden,
      filter: match,
    )) {
      files.add(path);
      if (files.length > max) break;
    }
    final truncated = files.length > max;
    if (truncated) files.removeLast();
    return _result(
      [for (final path in files) search.entry(path)],
      [
        if (files.isEmpty) 'No files found' else ...files,
        if (truncated) '',
        if (truncated) _notice(files.length),
      ].join('\n'),
      {'count': files.length, 'truncated': truncated},
    );
  } on _SearchFailure catch (error) {
    return _failed(error.message, type: error.type);
  } on FileSystemException {
    return _failed('Unable to find files matching $pattern');
  }
}

/// Matches literal text or a regex-free plain pattern. Byte offsets use the
/// original file UTF-8 bytes; a match result remains one entry per line.
Future<SessionLocalToolResult> grepOpenCodeFiles({
  required String absolutePath,
  required String workspaceRoot,
  required String pattern,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  String? include,
  bool literal = false,
  bool caseSensitive = true,
  int? limit,
  void Function()? check,
}) async {
  if (limit != null && limit <= 0) {
    return _failed('Limit must be a positive integer');
  }
  if ((!literal && RegExp(r'[.\^$*+?()\[\]{}|\\]').hasMatch(pattern)) ||
      pattern.contains('\n') ||
      pattern.contains('\r')) {
    return _failed(
      'This host search supports only single-line literal text. '
      'General regex requires a compatible search backend.',
    );
  }
  final _Glob? filter;
  try {
    filter = include == null || include.isEmpty ? null : _Glob(include);
  } on FormatException catch (error) {
    return _failed('Invalid glob in include: ${error.message}');
  }
  final search = _HostSearch(workspaceRoot, absolutePath, canAccess, check);
  final matcher = pattern.isEmpty
      ? null
      : RegExp(
          RegExp.escape(pattern),
          caseSensitive: caseSensitive,
          unicode: true,
        );
  try {
    final kind = await search.rootType();
    if (kind != FileSystemEntityType.file &&
        kind != FileSystemEntityType.directory) {
      return _failed(
        'Search path is not a file or directory: ${search.relative(absolutePath)}',
      );
    }
    final matches = <_Json>[];
    final max = limit ?? _defaultLimit;
    final files = kind == FileSystemEntityType.file
        ? Stream<String>.value(absolutePath)
        : search.files(absolutePath, hidden: true, filter: filter);
    await for (final path in files) {
      matches.addAll(
        await search.matches(path, matcher, max - matches.length + 1),
      );
      if (matches.length > max) break;
    }
    final cut = matches.length > max;
    if (cut) matches.removeLast();
    final rendered = _renderMatches(workspaceRoot, matches, cut);
    return _result(matches, rendered.text, {
      'matches': matches.length,
      'truncated': rendered.truncated,
    });
  } on _SearchFailure catch (error) {
    return _failed(error.message, type: error.type);
  } on FileSystemException {
    return _failed('Unable to grep for $pattern');
  }
}

final class _SearchFailure implements Exception {
  const _SearchFailure(this.message, {this.type = 'tool.execution'});
  final String message, type;
}

final class _HostSearch {
  _HostSearch(this.workspace, this.target, this.canAccess, this.check);
  final String workspace, target;
  final FutureOr<bool> Function(String) canAccess;
  final void Function()? check;
  final _elapsed = Stopwatch()..start();

  void checkSearch() {
    check?.call();
    if (_elapsed.elapsed >= _timeout) {
      throw const _SearchFailure(
        'Search timed out after 30 seconds. Consider using a more specific path or pattern.',
      );
    }
  }

  Future<bool> _visible(String path) async {
    checkSearch();
    final visible = await canAccess(path);
    checkSearch();
    return visible;
  }

  String relative(String path) =>
      p.split(p.relative(path, from: workspace)).join('/');

  _Json entry(String file) => {'path': relative(file), 'type': 'file'};

  Future<FileSystemEntityType> rootType() async {
    if (!await _visible(target)) {
      throw _SearchFailure(
        'Search is not authorized: ${relative(target)}',
        type: 'permission.rejected',
      );
    }
    final kind = await FileSystemEntity.type(target, followLinks: false);
    checkSearch();
    if (kind == FileSystemEntityType.notFound) {
      throw _SearchFailure('Search path does not exist: ${relative(target)}');
    }
    return kind;
  }

  Stream<String> files(
    String root, {
    required bool hidden,
    _Glob? filter,
    List<_Ignore> inherited = const [],
  }) async* {
    checkSearch();
    final ignores = [...inherited, ...await _ignores(root)];
    await for (final child in Directory(root).list(followLinks: false)) {
      checkSearch();
      if (child is! Directory && child is! File) continue;
      final name = p.basename(child.path);
      if (name == '.git' || !hidden && name.startsWith('.')) continue;
      final inside = p.split(p.relative(child.path, from: target)).join('/');
      bool ignored = false;
      for (final rule in ignores) {
        final result = rule.matches(child.path, child is Directory);
        if (result != null) ignored = result;
      }
      if (child is Directory) {
        if (!ignored &&
            await _visible(child.path) &&
            await FileSystemEntity.type(child.path, followLinks: false) ==
                FileSystemEntityType.directory) {
          yield* files(
            child.path,
            hidden: hidden,
            filter: filter,
            inherited: ignores,
          );
        }
        continue;
      }

      final included = filter?.matches(inside);
      final overridesIgnore = included == true && filter?.negative == false;
      if (included == false || (ignored && !overridesIgnore)) continue;
      if (await _visible(child.path) &&
          await FileSystemEntity.type(child.path, followLinks: false) ==
              FileSystemEntityType.file) {
        yield child.path;
      }
    }
  }

  // Local rules only. We don't read global excludes, .git internals, or any
  // ignore file outside the caller's authorized search root. Positive tool
  // globs override file ignores, but do not descend a pruned ignored folder.
  Future<List<_Ignore>> _ignores(String folder) async {
    final result = <_Ignore>[];
    for (final name in ['.gitignore', '.ignore', '.rgignore']) {
      checkSearch();
      final file = File(p.join(folder, name));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      if (!await _visible(file.path)) {
        throw const _SearchFailure(
          'Search cannot read this directory’s local ignore rules.',
        );
      }
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw const _SearchFailure(
          'A local ignore file changed during search.',
        );
      }
      final String text;
      try {
        text = await file.readAsString();
      } on FormatException {
        throw const _SearchFailure('A local ignore file is not UTF-8.');
      }
      checkSearch();
      for (var line in const LineSplitter().convert(text)) {
        // Unescaped trailing blanks are not part of a Git-style ignore rule.
        while (line.endsWith(' ') && !line.endsWith(r'\ ')) {
          line = line.substring(0, line.length - 1);
        }
        if (line.isEmpty || line.startsWith('#')) continue;
        try {
          result.add(_Ignore(folder, _Glob(line)));
        } on FormatException {
          throw const _SearchFailure(
            'A local ignore rule is not supported by this host search.',
          );
        }
      }
    }
    return result;
  }

  Future<List<_Json>> matches(String path, RegExp? pattern, int limit) async {
    if (!await _visible(path) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
      return const [];
    }
    final result = <_Json>[];
    final line = BytesBuilder(copy: false);
    var offset = 0;
    var lineNumber = 1;

    void collect(Uint8List bytes, {required bool terminated}) {
      checkSearch();
      // rg decodes an initial UTF-8 BOM out of the search stream; its
      // byte coordinates count that decoded stream but retain internal BOMs.
      final hasBom =
          bytes.length >= 3 &&
          bytes[0] == 0xef &&
          bytes[1] == 0xbb &&
          bytes[2] == 0xbf;
      String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        throw _SearchFailure(
          'Host grep cannot retain byte offsets for invalid UTF-8: ${relative(path)}',
        );
      }
      final initialBom = lineNumber == 1 && hasBom;
      if (hasBom && !initialBom) text = '\uFEFF$text';
      final items = <_Json>[];
      var units = 0;
      var relativeBytes = 0;
      var first = 0;
      if (pattern == null) {
        // rg's empty pattern has a zero-width hit at each byte position,
        // including positions inside a UTF-8 code point.
        final count = math.min(
          _maxSubmatches,
          bytes.length - (initialBom ? 3 : 0) + 1,
        );
        for (var i = 0; i < count; i++) {
          items.add({'text': '', 'start': i, 'end': i});
        }
      }
      for (final match
          in pattern?.allMatches(text).take(_maxSubmatches) ??
              const <RegExpMatch>[]) {
        if (items.isEmpty) first = match.start;
        relativeBytes += utf8.encode(text.substring(units, match.start)).length;
        final matched = match.group(0)!;
        final end = relativeBytes + utf8.encode(matched).length;
        items.add({'text': matched, 'start': relativeBytes, 'end': end});
        units = match.end;
        relativeBytes = end;
      }
      if (items.isNotEmpty) {
        final shown = _preview(terminated ? '$text\n' : text, first);
        result.add({
          'entry': entry(path),
          'line': lineNumber,
          'offset': offset,
          'text': shown,
          'submatches': items,
        });
      }
      offset += bytes.length - (initialBom ? 3 : 0) + (terminated ? 1 : 0);
      lineNumber++;
    }

    await for (final chunk in File(path).openRead()) {
      checkSearch();
      // Do not display matches from a binary chunk or from a file already
      // known to contain NUL. Files are scanned incrementally until the cap.
      if (chunk.contains(0)) return const [];
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i] != 10) continue;
        line.add(chunk.sublist(start, i));
        collect(line.takeBytes(), terminated: true);
        if (result.length >= limit) return result;
        start = i + 1;
      }
      if (start < chunk.length) line.add(chunk.sublist(start));
    }
    if (line.isNotEmpty) collect(line.takeBytes(), terminated: false);
    return result;
  }
}

final class _Ignore {
  const _Ignore(this.root, this.pattern);
  final String root;
  final _Glob pattern;

  bool? matches(String path, bool directory) {
    if (pattern.directoryOnly && !directory) return null;
    final relative = p.split(p.relative(path, from: root)).join('/');
    if (!pattern.rawMatch(relative)) return null;
    return !pattern.negative;
  }
}

/// Globset-like matching for *, **, ?, bracket classes and brace alternatives.
/// Plain basename patterns match anywhere; slash patterns stay rooted.
final class _Glob {
  _Glob(String pattern)
    : negative = pattern.startsWith('!'),
      directoryOnly = pattern.endsWith('/'),
      _matcher = _compile(pattern);

  final bool negative, directoryOnly;
  final RegExp _matcher;

  bool rawMatch(String path) => _matcher.hasMatch(path);
  bool matches(String path) =>
      directoryOnly ? negative : negative != rawMatch(path);

  static RegExp _compile(String pattern) {
    final negative = pattern.startsWith('!');
    var body = negative ? pattern.substring(1) : pattern;
    final anchored = body.startsWith('/');
    if (anchored) body = body.substring(1);
    if (body.endsWith('/')) body = body.substring(0, body.length - 1);
    final re = StringBuffer('^');
    if (!anchored && !body.contains('/')) re.write('(?:.*/)?');
    var braces = 0;
    for (var i = 0; i < body.length; i++) {
      final ch = body[i];
      switch (ch) {
        case r'\':
          if (++i == body.length) {
            throw const FormatException('Trailing escape');
          }
          re.write(RegExp.escape(body[i]));
        case '*':
          if (i + 1 < body.length && body[i + 1] == '*') {
            i++;
            if (i + 1 < body.length && body[i + 1] == '/') {
              i++;
              re.write('(?:.*/)?');
            } else {
              re.write('.*');
            }
          } else {
            re.write('[^/]*');
          }
        case '?':
          re.write('[^/]');
        case '[':
          final end = body.indexOf(']', i + 1);
          if (end <= i + 1) {
            throw const FormatException('Unclosed or empty character class');
          }
          final group = body.substring(i + 1, end);
          final content = group.startsWith('!')
              ? '^${group.substring(1)}'
              : group;
          if (content.isEmpty ||
              content == '^' ||
              content.contains('[:') ||
              content.contains(r'\')) {
            throw const FormatException('Unsupported character class');
          }
          re.write('(?=[^/])[$content]');
          i = end;
        case '{':
          re.write('(?:');
          braces++;
        case ',' when braces > 0:
          re.write('|');
        case '}':
          if (braces == 0) throw const FormatException('Unexpected }');
          re.write(')');
          braces--;
        default:
          re.write(RegExp.escape(ch));
      }
    }
    if (braces != 0) throw const FormatException('Unclosed brace alternative');
    return RegExp('${re.toString()}\$');
  }
}

String _preview(String text, int firstMatch) {
  if (text.length <= _previewChars) return text;
  var start = math.max(
    0,
    math.min(firstMatch - _previewChars ~/ 2, text.length - _previewChars),
  );
  var end = math.min(text.length, start + _previewChars);
  if (start > 0 && _lowSurrogate(text.codeUnitAt(start))) start--;
  if (end < text.length && _lowSurrogate(text.codeUnitAt(end))) end--;
  return '${start == 0 ? '' : '...'}${text.substring(start, end)}${end == text.length ? '' : '...'}';
}

bool _lowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

String _notice(int shown) =>
    '(Results are truncated: showing first $shown results. Consider using a more specific path or pattern.)';

({String text, bool truncated}) _renderMatches(
  String workspace,
  List<_Json> matches,
  bool cut,
) {
  final lines = [
    matches.isEmpty ? 'No matches found' : 'Found ${matches.length} matches',
  ];
  final budget =
      _modelBytes - utf8.encode('\n\n${_notice(matches.length)}').length;
  var bytes = utf8.encode(lines.first).length;
  var shown = 0;
  String? current;
  for (final match in matches) {
    final path = (match['entry']! as _Json)['path']! as String;
    final text = match['text']! as String;
    final submatches = (match['submatches']! as List).length;
    final note = submatches > 1 && text.length > _previewChars
        ? ' ($submatches${submatches == _maxSubmatches ? '+' : ''} matches, showing the first)'
        : '';
    final section = [
      if (path != current) ...[
        if (current != null) '',
        '${p.join(workspace, p.joinAll(path.split('/')))}:',
      ],
      '  Line ${match['line']}$note: $text',
    ];
    final cost = section.fold(
      0,
      (sum, line) => sum + utf8.encode(line).length + 1,
    );
    if (bytes + cost > budget) break;
    bytes += cost;
    shown++;
    lines.addAll(section);
    current = path;
  }
  final truncated = cut || shown < matches.length;
  if (truncated) lines.addAll(['', _notice(shown)]);
  return (text: lines.join('\n'), truncated: truncated);
}

SessionLocalToolResult _result(
  List<_Json> output,
  String text,
  _Json metadata,
) => SessionLocalToolResult(
  output: (value: output),
  content: [
    {'type': 'text', 'text': text},
  ],
  metadata: metadata,
);

SessionLocalToolResult _failed(
  String message, {
  String type = 'tool.execution',
}) => SessionLocalToolResult(error: {'type': type, 'message': message});
