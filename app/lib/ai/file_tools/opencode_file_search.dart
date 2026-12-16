// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/{plugin/glob,plugin/grep,search}.ts and ripgrep.ts.
// Scoped host search; matching and ignore rules run entirely in Dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../session/session_runner.dart';

part 'opencode_file_search_glob.dart';
part 'opencode_file_search_pattern.dart';
part 'opencode_search_regex_classes.dart';
part 'opencode_search_regex_unicode.dart';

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
    'Search file contents using literal text or ripgrep-style regular expressions. '
    'Returns matching paths, line numbers and previews. '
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
/// [canReadLocalIgnore] checks content access separately from path visibility.
/// Never follows symlinks or invokes a shell; incrementally emits matching
/// eligible files in native enumeration order, with one extra for truncation.
Future<SessionLocalToolResult> globOpenCodeFiles({
  required String absolutePath,
  required String workspaceRoot,
  required String pattern,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  bool Function(String absolutePath)? canReadLocalIgnore,
  FutureOr<bool> Function(String absolutePath)? canReadAncestorIgnore,
  FutureOr<bool> Function(String absoluteFolder)? canInspectAncestorGitFolder,
  bool hidden = false,
  int? limit,
  void Function()? check,
}) async {
  if (limit != null && limit <= 0) {
    return _failed('Limit must be a positive integer');
  }
  final search = _HostSearch(
    workspaceRoot,
    absolutePath,
    canAccess,
    canReadAncestorIgnore,
    canInspectAncestorGitFolder,
    check,
    canReadLocalIgnore: canReadLocalIgnore,
  );
  final _Glob? match;
  try {
    match = _Glob.parse(pattern, check: search.checkSearch);
  } on _SearchFailure catch (error) {
    return _failed(error.message, type: error.type);
  } on FormatException catch (error) {
    return _failed('Invalid glob in pattern: ${error.message}');
  }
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
    filter = include == null
        ? null
        : _Glob.parse(include, check: search.checkSearch);
  } on _SearchFailure catch (error) {
    return _failed(error.message, type: error.type);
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
    this.check, {
    this.canReadLocalIgnore,
  });
  final String workspace, target;
  final FutureOr<bool> Function(String) canAccess;
  final bool Function(String)? canReadLocalIgnore;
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
      final directory = child is Directory;
      final override = filter?.overrideIgnored(inside, directory);
      if (override ?? _ignored(child.path, directory, context.rules)) continue;
      if (child is Directory) {
        if (await _visible(child.path) &&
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

      if (await _visible(child.path) &&
          await FileSystemEntity.type(child.path, followLinks: false) ==
              FileSystemEntityType.file) {
        yield child.path;
      }
    }
  }

  bool _ignored(String path, bool directory, List<_Ignore> rules) {
    var ignored = false;
    var priority = -1;
    for (final rule in rules) {
      if (rule.priority < priority) continue;
      final result = rule.matches(path, directory);
      if (result != null) {
        ignored = result;
        priority = rule.priority;
      }
    }
    return ignored;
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
    // A regular .git pointer delimits a linked worktree without opening
    // its referent. .jj activates the same ignore rules in Jujutsu trees.
    // Neither marker can cause a symlink to be probed outside the scope.
    Future<bool> hasMarker(String name) async {
      final type = await FileSystemEntity.type(
        p.join(folder, name),
        followLinks: false,
      );
      checkSearch();
      return type == FileSystemEntityType.file ||
          type == FileSystemEntityType.directory;
    }

    final startsGit =
        probeGit && (await hasMarker('.git') || await hasMarker('.jj'));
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
      // glob may enumerate a name it cannot read. Do not let denied
      // ignore-file contents affect other names, and don't ask for a grant.
      if (ancestor == null && canReadLocalIgnore?.call(file.path) == false) {
        continue;
      }
      final List<int> bytes;
      try {
        bytes = await file.readAsBytes();
      } on FileSystemException {
        continue;
      }
      checkSearch();
      var start = 0;
      for (var end = 0; end <= bytes.length; end++) {
        if ((end & 0x3fff) == 0) checkSearch();
        if (end != bytes.length && bytes[end] != 10) continue;
        final begin = start;
        start = end + 1;
        if (begin == end) continue;
        try {
          final crlf = end < bytes.length && bytes[end - 1] == 13;
          var line = utf8.decode(bytes.sublist(begin, crlf ? end - 1 : end));
          if (begin == 0) {
            while (line.startsWith('\uFEFF')) {
              line = line.substring(1);
            }
          } else if (end - begin >= 3 &&
              bytes[begin] == 0xef &&
              bytes[begin + 1] == 0xbb &&
              bytes[begin + 2] == 0xbf) {
            // Dart's UTF-8 decoder strips a leading BOM from each slice;
            // upstream strips it only at the beginning of the ignore file.
            line = '\uFEFF$line';
          }
          final glob = _Glob.parse(line, check: checkSearch, ignoreFile: true);
          if (glob != null) result.add(_Ignore(folder, glob, priority));
        } on FormatException {
          // A malformed rule (including invalid UTF-8) cannot discard the
          // usable lines that follow it.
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
    var decodingReader = false;

    void collect(Uint8List bytes, {required bool terminated}) {
      checkSearch();
      final input = _SearchLine(
        bytes,
        firstLine: lineNumber == 1,
        // The decoded reader publishes complete lines before rolling the
        // unterminated tail to position zero on the next fill at EOF.
        // ripgrep 16.0.0 crates/searcher/src/line_buffer.rs:377–458.
        startsReportingBuffer: lineNumber == 1 || decodingReader && !terminated,
        terminated: terminated,
        check: checkSearch,
      );
      // A BOM alone is zero decoded bytes, not a final empty physical line.
      if (!terminated && input.lengthBytes == 0) return;
      final spans = pattern.spansForLine(
        input,
        check: checkSearch,
        limit: _maxSubmatches,
      );
      if (spans != null) {
        final first = spans.isEmpty
            ? 0
            : input.unitsBeforeByte(spans.first.start);
        final items = [
          for (final match in spans)
            <String, Object?>{
              'text': input.textBytes(match.start, match.end),
              'start': match.start,
              'end': match.end,
            },
        ];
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
      decodingReader = chunk.decoded;
      // Searcher/Glue's line-buffer Quit mode discards the chunk that first
      // reveals NUL, not matches already emitted from earlier chunks. Explicit
      // decoded streams convert NUL into LF; raw explicit files keep NUL.
      if (!explicit && chunk.bytes.contains(0)) return result;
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
    final relative = p.split(p.relative(path, from: root)).join('/');
    return pattern.rawMatch(relative, directory) ? !pattern.negative : null;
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
