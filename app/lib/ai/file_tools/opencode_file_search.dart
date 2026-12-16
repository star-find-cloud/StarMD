// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/{plugin/glob,plugin/grep,search}.ts and ripgrep.ts.
// Scoped host search; matching follows an explicit subset of ripgrep syntax.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../session/session_runner.dart';

part 'opencode_file_search_pattern.dart';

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
    'Search file contents using literal text or single-line regular expressions '
    'with groups, alternation, quantifiers, anchors and common Unicode classes. '
    'Narrow with path or a filename glob.';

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
typedef _IgnoreContext = ({bool git, List<_Ignore> rules});

const _IgnoreContext _noIgnoreContext = (git: false, rules: []);

/// Caller supplies canonical native paths and a live hard-scope check.
/// Never follows symlinks or invokes a shell; incrementally emits matching
/// eligible files in native enumeration order, with one extra for truncation.
Future<SessionLocalToolResult> globOpenCodeFiles({
  required String absolutePath,
  required String workspaceRoot,
  required String pattern,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  FutureOr<bool> Function(String absolutePath)? canReadAncestorIgnore,
  FutureOr<bool> Function(String absoluteFolder)? canInspectAncestorGitFolder,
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
  final search = _HostSearch(
    workspaceRoot,
    absolutePath,
    canAccess,
    canReadAncestorIgnore,
    canInspectAncestorGitFolder,
    check,
  );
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
      inherited: await search.ancestorIgnoreContext(),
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

/// Matches one entry per line using a literal or supported Rust-syntax regex.
/// Text is decoded for display, while coordinates use original stream bytes.
Future<SessionLocalToolResult> grepOpenCodeFiles({
  required String absolutePath,
  required String workspaceRoot,
  required String pattern,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  FutureOr<bool> Function(String absolutePath)? canReadAncestorIgnore,
  FutureOr<bool> Function(String absoluteFolder)? canInspectAncestorGitFolder,
  String? include,
  bool literal = false,
  bool caseSensitive = true,
  int? limit,
  void Function()? check,
}) async {
  if (limit != null && limit <= 0) {
    return _failed('Limit must be a positive integer');
  }
  if (pattern.isEmpty) return _failed('Search pattern must not be empty');
  final search = _HostSearch(
    workspaceRoot,
    absolutePath,
    canAccess,
    canReadAncestorIgnore,
    canInspectAncestorGitFolder,
    check,
  );
  final _SearchPattern matcher;
  try {
    matcher = _SearchPattern(
      pattern,
      literal: literal,
      caseSensitive: caseSensitive,
      check: search.checkSearch,
    );
  } on _SearchFailure catch (error) {
    return _failed(error.message, type: error.type);
  } on _PatternError catch (error) {
    final category = error.unsupported
        ? 'Regex is not supported by this host search'
        : 'Invalid regex pattern';
    final message = error.message;
    return _failed('$category: $message');
  }
  final _Glob? filter;
  try {
    filter = include == null || include.isEmpty ? null : _Glob(include);
  } on FormatException catch (error) {
    return _failed('Invalid glob in include: ${error.message}');
  }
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
        : search.files(
            absolutePath,
            hidden: true,
            filter: filter,
            inherited: await search.ancestorIgnoreContext(),
          );
    await for (final path in files) {
      matches.addAll(
        await search.matches(
          path,
          matcher,
          max - matches.length + 1,
          explicit: kind == FileSystemEntityType.file,
        ),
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
  _HostSearch(
    this.workspace,
    this.target,
    this.canAccess,
    this.canReadAncestorIgnore,
    this.canInspectAncestorGitFolder,
    this.check,
  );
  final String workspace, target;
  final FutureOr<bool> Function(String) canAccess;
  final FutureOr<bool> Function(String)? canReadAncestorIgnore;
  final FutureOr<bool> Function(String)? canInspectAncestorGitFolder;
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
    _IgnoreContext inherited = _noIgnoreContext,
  }) async* {
    checkSearch();
    final context = await _folderIgnores(root, inherited, probeGit: true);
    await for (final child in Directory(root).list(followLinks: false)) {
      checkSearch();
      if (child is! Directory && child is! File) continue;
      final name = p.basename(child.path);
      if (name == '.git' || !hidden && name.startsWith('.')) continue;
      final inside = p.split(p.relative(child.path, from: target)).join('/');
      bool ignored = false;
      var priority = -1;
      for (final rule in context.rules) {
        if (rule.priority < priority) continue;
        final result = rule.matches(child.path, child is Directory);
        if (result != null) {
          ignored = result;
          priority = rule.priority;
        }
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
            inherited: context,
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

  /// Inspect ancestors only within the selected workspace. Authority to
  /// inspect a folder's Git marker and authority to read an individual ignore
  /// file are separate; a narrow search grant does not imply either one.
  Future<_IgnoreContext> ancestorIgnoreContext() async {
    final authorize = canReadAncestorIgnore;
    final probe = canInspectAncestorGitFolder;
    if ((authorize == null && probe == null) ||
        !p.isWithin(workspace, target)) {
      return _noIgnoreContext;
    }
    final ancestors = <String>[];
    for (var folder = p.dirname(target); ; folder = p.dirname(folder)) {
      ancestors.add(folder);
      if (p.equals(folder, workspace)) break;
    }
    var context = _noIgnoreContext;
    for (final folder in ancestors.reversed) {
      checkSearch();
      final mayProbeGit = probe != null && await probe(folder);
      checkSearch();
      if (mayProbeGit &&
          await FileSystemEntity.type(folder, followLinks: false) !=
              FileSystemEntityType.directory) {
        break;
      }
      context = await _folderIgnores(
        folder,
        context,
        probeGit: mayProbeGit,
        ancestor: true,
      );
    }
    return context;
  }

  Future<_IgnoreContext> _folderIgnores(
    String folder,
    _IgnoreContext inherited, {
    required bool probeGit,
    bool ancestor = false,
  }) async {
    // ripgrep v16.0.0 crates/ignore/src/dir.rs:369–381,578–611,656–677.
    // Default require-git uses an on-disk .git marker, not git CLI state.
    // A regular gitdir file delimits linked worktrees without opening its
    // referent (which often lies outside the selected workspace). Product
    // scope deliberately does not follow a link used as a marker.
    final marker = probeGit
        ? await FileSystemEntity.type(
            p.join(folder, '.git'),
            followLinks: false,
          )
        : FileSystemEntityType.notFound;
    checkSearch();
    final startsGit =
        marker == FileSystemEntityType.file ||
        marker == FileSystemEntityType.directory;
    // An unreadable ancestor may introduce a new repository, but it cannot
    // make a descendant of a confirmed repository cease to be in one.
    final git = startsGit || inherited.git;
    final inheritGitRules = probeGit && !startsGit;
    final authorize = ancestor ? canReadAncestorIgnore : null;
    return (
      git: git,
      rules: [
        // Drop outer Git rules across a known boundary or an unreadable gap,
        // independently of whether local rules can apply in a Git context.
        for (final rule in inherited.rules)
          if (rule.priority != 0 || inheritGitRules) rule,
        if (!ancestor || authorize != null)
          ...await _ignores(folder, git: probeGit && git, ancestor: authorize),
      ],
    );
  }

  // Ignore file types have precedence even when their rules originated in an
  // ancestor. Within a kind, later rules from the same/nearer folder win.
  Future<List<_Ignore>> _ignores(
    String folder, {
    required bool git,
    FutureOr<bool> Function(String)? ancestor,
  }) async {
    final result = <_Ignore>[];
    for (final (priority, name) in [
      '.gitignore',
      '.ignore',
      '.rgignore',
    ].indexed) {
      checkSearch();
      if (priority == 0 && !git) continue;
      final file = File(p.join(folder, name));
      if (ancestor != null &&
          (!await ancestor(file.path) ||
              await FileSystemEntity.type(folder, followLinks: false) !=
                  FileSystemEntityType.directory)) {
        continue;
      }
      checkSearch();
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      if (ancestor == null && !await _visible(file.path)) {
        throw const _SearchFailure(
          'Search cannot read this directory’s local ignore rules.',
        );
      }
      if (ancestor != null && !await ancestor(file.path)) continue;
      checkSearch();
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      final String text;
      try {
        text = await file.readAsString();
      } on FormatException {
        // Like the pinned ignore reader, unreadable text rules do not
        // invalidate an otherwise searchable workspace.
        continue;
      } on FileSystemException {
        continue;
      }
      checkSearch();
      for (var line in const LineSplitter().convert(text)) {
        // Unescaped trailing blanks are not part of a Git-style ignore rule.
        while (line.endsWith(' ') && !line.endsWith(r'\ ')) {
          line = line.substring(0, line.length - 1);
        }
        if (line.isEmpty || line.startsWith('#')) continue;
        try {
          result.add(_Ignore(folder, _Glob(line), priority));
        } on FormatException {
          // Keep the other usable rules in a partly malformed ignore file.
          continue;
        }
      }
    }
    return result;
  }

  Future<List<_Json>> matches(
    String path,
    _SearchPattern pattern,
    int limit, {
    required bool explicit,
  }) async {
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
      final input = _SearchLine(
        bytes,
        firstLine: lineNumber == 1,
        check: checkSearch,
      );
      final items = <_Json>[];
      var first = 0;
      for (final match
          in pattern.matches(input, checkSearch).take(_maxSubmatches)) {
        if (items.isEmpty) first = input.unitsBefore(match.start);
        items.add({
          'text': input.text(match.start, match.end),
          'start': input.offsets[match.start],
          'end': input.offsets[match.end],
        });
      }
      if (items.isNotEmpty) {
        final text = input.text(0, input.runes.length);
        final shown = _preview(terminated ? '$text\n' : text, first);
        result.add({
          'entry': entry(path),
          'line': lineNumber,
          'offset': offset,
          'text': shown,
          'submatches': items,
        });
      }
      offset += input.lengthBytes + (terminated ? 1 : 0);
      lineNumber++;
    }

    await for (final chunk in _searchByteChunks(File(path).openRead())) {
      checkSearch();
      // The default rg walker skips files containing NUL, but an explicit
      // file can be searched as binary. BOM-decoded streams use LF in place
      // of NUL as their line boundary; regular raw explicit files retain it.
      if (!explicit && chunk.bytes.contains(0)) return const [];
      var start = 0;
      for (var i = 0; i < chunk.bytes.length; i++) {
        final byte = chunk.bytes[i];
        if (byte != 10 && !(chunk.decoded && byte == 0)) continue;
        line.add(chunk.bytes.sublist(start, i));
        collect(line.takeBytes(), terminated: true);
        if (result.length >= limit) return result;
        start = i + 1;
      }
      if (start < chunk.bytes.length) {
        line.add(chunk.bytes.sublist(start));
      }
    }
    if (line.isNotEmpty) collect(line.takeBytes(), terminated: false);
    return result;
  }
}

/// Only BOM-directed decoding, as in the default rg reader. UTF-16LE/BE
/// offsets are counted in the transcoded UTF-8 stream, not input code units.
Stream<({List<int> bytes, bool decoded})> _searchByteChunks(
  Stream<List<int>> source,
) async* {
  final prefix = <int>[];
  _Utf16SearchStream? utf16;
  bool? decoded;
  await for (var bytes in source) {
    var start = 0;
    if (decoded == null) {
      if (prefix.length + bytes.length < 3) {
        prefix.addAll(bytes);
        continue;
      }
      if (prefix.isNotEmpty) bytes = [...prefix, ...bytes];
      final little = bytes[0] == 0xff && bytes[1] == 0xfe;
      final big = bytes[0] == 0xfe && bytes[1] == 0xff;
      if (little || big) {
        utf16 = _Utf16SearchStream(little: little);
        start = 2;
      }
      decoded =
          little ||
          big ||
          bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;
    }
    final chunk = utf16?.convert(bytes, start) ?? bytes;
    if (chunk.isNotEmpty) yield (bytes: chunk, decoded: decoded);
  }
  if (decoded == null && prefix.isNotEmpty) {
    final onlyUtf16Bom =
        prefix.length == 2 &&
        (prefix[0] == 0xff && prefix[1] == 0xfe ||
            prefix[0] == 0xfe && prefix[1] == 0xff);
    if (!onlyUtf16Bom) yield (bytes: prefix, decoded: false);
  }
  if (utf16?.incomplete ?? false) {
    yield (bytes: const [0xef, 0xbf, 0xbd], decoded: true);
  }
}

final class _Utf16SearchStream {
  _Utf16SearchStream({required this.little});
  final bool little;
  int? _firstByte, _high;
  bool get incomplete => _firstByte != null || _high != null;

  List<int> convert(List<int> bytes, int start) {
    final output = <int>[];
    for (var i = start; i < bytes.length; i++) {
      final next = bytes[i];
      final first = _firstByte;
      if (first == null) {
        _firstByte = next;
        continue;
      }
      _firstByte = null;
      final unit = little ? first | next << 8 : first << 8 | next;
      final high = _high;
      if (high != null) {
        _high = null;
        if (unit >= 0xdc00 && unit <= 0xdfff) {
          _appendRune(
            output,
            0x10000 + ((high - 0xd800) << 10) + unit - 0xdc00,
          );
          continue;
        }
        _appendRune(output, 0xfffd);
      }
      if (unit >= 0xd800 && unit <= 0xdbff) {
        _high = unit;
      } else {
        _appendRune(output, unit >= 0xdc00 && unit <= 0xdfff ? 0xfffd : unit);
      }
    }
    return output;
  }

  void _appendRune(List<int> output, int rune) {
    if (rune <= 0x7f) {
      output.add(rune);
    } else if (rune <= 0x7ff) {
      output
        ..add(0xc0 | rune >> 6)
        ..add(0x80 | rune & 63);
    } else if (rune <= 0xffff) {
      output
        ..add(0xe0 | rune >> 12)
        ..add(0x80 | rune >> 6 & 63)
        ..add(0x80 | rune & 63);
    } else {
      output
        ..add(0xf0 | rune >> 18)
        ..add(0x80 | rune >> 12 & 63)
        ..add(0x80 | rune >> 6 & 63)
        ..add(0x80 | rune & 63);
    }
  }
}

final class _Ignore {
  const _Ignore(this.root, this.pattern, this.priority);
  final String root;
  final _Glob pattern;
  final int priority;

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
