// Dart port of the workspace portion of ripgrep 16.0.0 ignore/gitignore.rs,
// ignore/overrides.rs, and globset/glob.rs. No file I/O in the matcher.
part of 'opencode_file_search.dart';

final class _Glob {
  _Glob._(this.negative, this.directoryOnly, this._program, this._entry);

  final bool negative, directoryOnly;
  final _PatternProgram _program;
  final int _entry;

  static _Glob? parse(
    String line, {
    required void Function() check,
    bool ignoreFile = false,
  }) {
    check();
    if (line.startsWith('#')) return null;
    // A final run of unescaped ASCII spaces is not part of the glob.
    int? trailingSpaces;
    for (var i = 0; i < line.length; i++) {
      switch (line.codeUnitAt(i)) {
        case 0x5c:
          i++;
          trailingSpaces = null;
        case 0x20:
          trailingSpaces ??= i;
        default:
          trailingSpaces = null;
      }
    }
    if (trailingSpaces != null) line = line.substring(0, trailingSpaces);
    final negative = line.startsWith('!');
    if (negative) line = line.substring(1);
    final anchored = line.startsWith('/');
    if (anchored) line = line.substring(1);
    if (line.isEmpty) return null;
    final directoryOnly = line.endsWith('/');
    if (directoryOnly) {
      line = line.substring(0, line.length - 1);
      if (line.endsWith(r'\')) line = line.substring(0, line.length - 1);
    }
    if (!anchored && !line.contains('/') && line != '**') line = '**/$line';
    if (line.endsWith('/**')) line = '$line/*';

    final program = _PatternProgram(check);
    try {
      final expression = _GlobParser(line, allowUnclosed: ignoreFile).parse();
      return _Glob._(negative, directoryOnly, program, expression(program, 0));
    } on _PatternError catch (error) {
      throw FormatException(error.message);
    }
  }

  /// In explicit overrides, non-matching files are ignored if the override
  /// was positive. Non-matching directories still defer to local ignores.
  bool? overrideIgnored(String path, bool directory) {
    if (rawMatch(path, directory)) return negative;
    return !directory && !negative ? true : null;
  }

  bool rawMatch(String path, bool directory) {
    if (directoryOnly && !directory) return false;
    // Globset works over path bytes: '?' consumes one byte, not a Dart
    // code unit or Unicode scalar. Reuse the bounded Thompson instructions
    // without creating line, capture, or regex objects for each candidate.
    var frontier = <int>[_entry];
    final visited = List<bool>.filled(_program.ops.length, false);
    final bytes = utf8.encode(path);
    for (var index = 0; index <= bytes.length; index++) {
      if ((index & 0xff) == 0) _program.check();
      final atEnd = index == bytes.length;
      final next = <int>[];
      final explored = <int>[];
      while (frontier.isNotEmpty) {
        final state = frontier.removeLast();
        if (visited[state]) continue;
        visited[state] = true;
        explored.add(state);
        switch (_program.ops[state]) {
          case _Accept():
            if (atEnd) return true;
          case _Split(:final first, :final second):
            frontier
              ..add(first)
              ..add(second);
          case _Consume(:final matches, next: final following):
            if (!atEnd && matches(bytes[index])) next.add(following);
          case _Assert():
            throw StateError('A glob cannot contain regex assertions');
        }
      }
      if (next.isEmpty) return false;
      for (final state in explored) {
        visited[state] = false;
      }
      frontier = next;
    }
    return false;
  }
}

final class _GlobParser {
  _GlobParser(this.source, {required this.allowUnclosed})
    : chars = source.runes.toList();

  final String source;
  final List<int> chars;
  final bool allowUnclosed;
  int index = 0;
  bool _foundUnclosed = false;

  static const _slash = 0x2f;
  static final _separator = _consume((byte) => byte == _slash);
  static final _anyNonSeparator = _consume((byte) => byte != _slash);
  static final _wild = _repeat(_anyNonSeparator, 0, null, true);
  // Globset's recursive . does not consume LF, unlike [^/] above.
  static final _recursive = _repeat(_consume((b) => b != 10), 0, null, true);
  static final _prefix = _alternatives([
    _repeat(_separator, 0, 1, true),
    _sequence([_recursive, _separator]),
  ]);
  static final _between = _alternatives([
    _separator,
    _sequence([_separator, _recursive, _separator]),
  ]);
  static final _suffix = _sequence([_separator, _recursive]);

  _Build parse() => source == '**' ? _recursive : _branch(0);

  _Build _branch(int depth) {
    final terms = <_Build>[];
    while (index < chars.length) {
      final char = chars[index];
      if (depth > 0 && (char == 0x2c || char == 0x7d)) break;
      index++;
      switch (char) {
        case _slash:
          terms.add(_separator);
        case 0x5c:
          if (index == chars.length) {
            throw const FormatException('Trailing escape');
          }
          terms.add(_literal(chars[index++]));
        case 0x3f:
          terms.add(_anyNonSeparator);
        case 0x2a:
          final stars = index;
          while (index < chars.length && chars[index] == 0x2a) {
            index++;
          }
          final following = index < chars.length ? chars[index] : null;
          final atBranchEnd =
              following == null ||
              depth > 0 && (following == 0x2c || following == 0x7d);
          if (index - stars == 1 &&
              (following == _slash || atBranchEnd) &&
              terms.isEmpty) {
            terms.add(_prefix);
            if (following == _slash) index++;
          } else if (index - stars == 1 &&
              (following == _slash || atBranchEnd) &&
              (terms.last == _separator ||
                  terms.last == _prefix ||
                  terms.last == _between ||
                  terms.last == _suffix)) {
            // Adjacent recursive components are folded by globset's token
            // parser rather than requiring another directory separator.
            final prior = terms.removeLast();
            terms.add(
              prior == _prefix || prior == _suffix
                  ? prior
                  : following == _slash
                  ? _between
                  : _suffix,
            );
            if (following == _slash) index++;
          } else {
            terms.add(_wild);
          }
        case 0x5b:
          terms.add(_foundUnclosed ? _literal(char) : _class());
        case 0x7b:
          if (depth >= 100) {
            throw const FormatException('Too many nested brace alternatives');
          }
          final branches = <_Build>[];
          while (true) {
            final option = _branch(depth + 1);
            if (option != _empty) branches.add(option);
            if (index == chars.length) {
              throw const FormatException('Unclosed brace alternative');
            }
            if (chars[index++] == 0x7d) break;
          }
          if (branches.isNotEmpty) terms.add(_alternatives(branches));
        case 0x7d:
          throw const FormatException('Unexpected }');
        default:
          terms.add(_literal(char));
      }
    }
    return _sequence(terms);
  }

  _Build _literal(int rune) => _sequence([
    for (final byte in utf8.encode(String.fromCharCode(rune)))
      _consume((value) => value == byte),
  ]);

  _Build _class() {
    final afterOpening = index;
    final negated =
        index < chars.length && (chars[index] == 0x21 || chars[index] == 0x5e);
    if (negated) index++;
    final included = List<bool>.filled(256, false);
    var first = true;
    var inRange = false;
    final ranges = <(int, int)>[];
    void include(int start, int end) {
      if (start > end) throw const FormatException('Invalid character range');
      final lo = utf8.encode(String.fromCharCode(start));
      final hi = utf8.encode(String.fromCharCode(end));
      if (start == end) {
        for (final byte in lo) {
          included[byte] = true;
        }
        return;
      }
      if (lo.last > hi.first) {
        throw const FormatException('Invalid character range');
      }
      for (final byte in [...lo.take(lo.length - 1), ...hi.skip(1)]) {
        included[byte] = true;
      }
      for (var byte = lo.last; byte <= hi.first; byte++) {
        included[byte] = true;
      }
    }

    while (index < chars.length) {
      final char = chars[index++];
      if (char == 0x5d && !first) {
        if (inRange) ranges.add((0x2d, 0x2d));
        for (final (low, high) in ranges) {
          include(low, high);
        }
        return _consume((byte) => byte != _slash && included[byte] != negated);
      }
      if (char == 0x2d && !first && !inRange) {
        inRange = true;
      } else if (inRange) {
        final (low, _) = ranges.removeLast();
        if (low > char) throw const FormatException('Invalid character range');
        ranges.add((low, char));
        inRange = false;
      } else {
        final posix = char == 0x5b ? _takePosix() : null;
        if (posix == null) {
          ranges.add((char, char));
        } else {
          for (var i = 0; i < posix.bounds.length; i += 2) {
            ranges.add((posix.bounds[i], posix.bounds[i + 1] - 1));
          }
        }
      }
      first = false;
    }
    if (!allowUnclosed) throw const FormatException('Unclosed character class');
    index = afterOpening;
    _foundUnclosed = true;
    return _literal(0x5b);
  }

  // globset/glob.rs:1033–1134. Unlike regex, globset recognizes twelve
  // ASCII classes and no inner negation. A complete but unknown class
  // spelling is consumed and represented by the literal opening bracket.
  _RuneSet? _takePosix() {
    if (index == chars.length || chars[index] != 0x3a) return null;
    final start = index + 1;
    var end = start;
    while (end < chars.length &&
        end - start < 8 &&
        chars[end] >= 0x61 &&
        chars[end] <= 0x7a) {
      end++;
    }
    if (end + 1 >= chars.length ||
        chars[end] != 0x3a ||
        chars[end + 1] != 0x5d) {
      return null;
    }
    index = end + 2;
    final name = String.fromCharCodes(chars.getRange(start, end));
    return name == 'ascii' || name == 'word' ? null : _asciiClasses[name];
  }
}
