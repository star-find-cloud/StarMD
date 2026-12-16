// Host single-line matching subset for the pinned ripgrep tool boundary.
// RegExp is used only for isolated Unicode character predicates, never to
// interpret the model's expression with a different syntax or backtracking.
part of 'opencode_file_search.dart';

typedef _Span = ({int start, int end});
typedef _RuneTest = bool Function(int rune);
typedef _PositionTest = bool Function(_SearchLine line, int position);
typedef _Build = int Function(_PatternProgram program, int next);
typedef _Thread = ({int instruction, int start});

// rg's default compiled-program cap (observed: 104857600 bytes). The VM
// estimates 64 B per Dart instruction including list storage. This is an
// approximation of memory pressure, not a promised Rust compile-size match.
const _patternMemoryBudget = 100 * 1024 * 1024;
const _maxPatternInstructions = _patternMemoryBudget ~/ 64;
const _maxNesting = 249; // rg inserts a surrounding group into its 250 limit.

final class _PatternError implements Exception {
  const _PatternError(this.message, {this.unsupported = false});
  final String message;
  final bool unsupported;
}

sealed class _Instruction {}

final class _Accept extends _Instruction {}

final class _Consume extends _Instruction {
  _Consume(this.matches, this.next);
  final _RuneTest matches;
  final int next;
}

final class _Assert extends _Instruction {
  _Assert(this.matches, this.next);
  final _PositionTest matches;
  final int next;
}

final class _Split extends _Instruction {
  _Split(this.first, this.second);
  int first, second;
}

final class _PatternProgram {
  _PatternProgram(this.check);
  final void Function() check;
  final ops = <_Instruction>[_Accept()];

  int emit(_Instruction op) {
    if (ops.length >= _maxPatternInstructions) {
      throw const _PatternError(
        'compiled pattern is too large',
        unsupported: true,
      );
    }
    if ((ops.length & 0xfff) == 0) check();
    ops.add(op);
    return ops.length - 1;
  }
}

int _empty(_PatternProgram _, int next) => next;

_Build _sequence(List<_Build> atoms) {
  final terms = atoms.where((atom) => atom != _empty).toList();
  if (terms.isEmpty) return _empty;
  return (program, next) {
    for (final atom in terms.reversed) {
      next = atom(program, next);
    }
    return next;
  };
}

_Build _alternatives(List<_Build> alternatives) {
  if (alternatives.every((term) => term == _empty)) return _empty;
  return (program, next) {
    var found = alternatives.last(program, next);
    for (var i = alternatives.length - 2; i >= 0; i--) {
      found = program.emit(_Split(alternatives[i](program, next), found));
    }
    return found;
  };
}

_Build _consume(_RuneTest test) =>
    (program, next) => program.emit(_Consume(test, next));

_Build _assert(_PositionTest test) =>
    (program, next) => program.emit(_Assert(test, next));

_Build _repeat(_Build atom, int min, int? max, bool greedy) {
  if (atom == _empty || max == 0) return _empty;
  return (program, next) {
    if (max == null) {
      final fork = _Split(next, next);
      final loop = program.emit(fork);
      final more = atom(program, loop);
      if (greedy) {
        fork.first = more;
      } else {
        fork.second = more;
      }
      next = loop;
    } else {
      for (var i = min; i < max; i++) {
        final more = atom(program, next);
        next = program.emit(greedy ? _Split(more, next) : _Split(next, more));
      }
    }
    for (var i = 0; i < min; i++) {
      next = atom(program, next);
    }
    return next;
  };
}

final class _SearchPattern {
  _SearchPattern(
    String pattern, {
    required bool literal,
    required bool caseSensitive,
    required void Function() check,
  }) {
    check();
    final runes = pattern.runes.toList();
    if (runes.contains(10)) {
      throw const _PatternError(
        'multi-line patterns are not supported',
        unsupported: true,
      );
    }
    final expression = literal
        ? _sequence([
            for (final rune in runes)
              _consume(_literalRune(rune, caseSensitive)),
          ])
        : _SearchParser(
            runes,
            caseSensitive: caseSensitive,
            check: check,
          ).parse();
    final program = _PatternProgram(check);
    _start = expression(program, 0);
    _ops = program.ops;
    check();
  }

  late final List<_Instruction> _ops;
  late final int _start;

  Iterable<_Span> matches(_SearchLine line, void Function() check) sync* {
    var from = 0;
    int? previousEnd;
    while (from <= line.runes.length) {
      final result = _find(line, from, check);
      if (result == null) break;
      final empty = result.start == result.end;
      from = empty ? result.end + 1 : result.end;
      // Rust's iterator skips empty matches immediately after a prior match.
      if (empty && result.end == previousEnd) continue;
      previousEnd = result.end;
      yield result;
    }
  }

  _Span? _find(_SearchLine line, int from, void Function() check) {
    var active = <_Thread>[];
    var seen = <int>{};
    var next = <_Thread>[];
    var nextSeen = <int>{};
    _Span? best;
    void accept(int start, int end) => best = (start: start, end: end);

    for (var pos = from; pos <= line.runes.length; pos++) {
      if ((pos & 255) == 0) check();
      // Earlier starts and alternatives have priority. After an accept only
      // still-live higher priority threads may replace its result.
      if (best == null) {
        _enqueue(active, seen, _start, pos, pos, line, accept);
      }
      if (pos == line.runes.length) return best;
      next.clear();
      nextSeen.clear();
      final rune = line.runes[pos];
      for (final thread in active) {
        final op = _ops[thread.instruction] as _Consume;
        if (rune >= 0 &&
            op.matches(rune) &&
            _enqueue(
              next,
              nextSeen,
              op.next,
              thread.start,
              pos + 1,
              line,
              accept,
            )) {
          break;
        }
      }
      if (next.isEmpty && best != null) return best;
      final previous = active;
      final previousSeen = seen;
      active = next;
      seen = nextSeen;
      next = previous;
      nextSeen = previousSeen;
    }
    return best;
  }

  bool _enqueue(
    List<_Thread> threads,
    Set<int> seen,
    int instruction,
    int start,
    int position,
    _SearchLine line,
    void Function(int, int) accept,
  ) {
    if (_ops[instruction] is _Consume) {
      if (seen.add(instruction)) {
        threads.add((instruction: instruction, start: start));
      }
      return false;
    }
    final pending = [instruction];
    while (pending.isNotEmpty) {
      final ip = pending.removeLast();
      if (!seen.add(ip)) continue;
      switch (_ops[ip]) {
        case _Accept():
          accept(start, position);
          return true;
        case _Consume():
          threads.add((instruction: ip, start: start));
        case _Assert(:final matches, :final next):
          if (matches(line, position)) pending.add(next);
        case _Split(:final first, :final second):
          pending
            ..add(second)
            ..add(first);
      }
    }
    return false;
  }
}

const _ignoreCase = 1;
const _dotAll = 2;
const _ungreedy = 4;
const _crlf = 8;

final class _SearchParser {
  _SearchParser(this.source, {required bool caseSensitive, required this.check})
    : flags = caseSensitive ? 0 : _ignoreCase;

  final List<int> source;
  final void Function() check;
  int position = 0;
  int flags;
  int depth = 0;
  final _captureNames = <String>{};
  bool get sensitive => flags & _ignoreCase == 0;
  int get peek => position < source.length ? source[position] : -1;

  int _next() {
    final char = source[position++];
    if ((position & 0xff) == 0) check();
    return char;
  }

  bool eat(int char) {
    if (peek != char) return false;
    _next();
    return true;
  }

  Never invalid(String message) => throw _PatternError(message);
  Never unavailable(String message) =>
      throw _PatternError(message, unsupported: true);

  _Build parse() {
    final result = _choice();
    if (position != source.length) invalid('unexpected closing parenthesis');
    return result;
  }

  _Build _choice() {
    final choices = <_Build>[];
    do {
      final atoms = <_Build>[];
      while (peek >= 0 && peek != 0x29 && peek != 0x7c) {
        final atom = _atom();
        if (atom != null) atoms.add(_quantifiers(atom));
      }
      choices.add(_sequence(atoms));
    } while (eat(0x7c));
    return choices.length == 1 ? choices.single : _alternatives(choices);
  }

  _Build? _atom() {
    final char = _next();
    return switch (char) {
      0x28 => _group(),
      0x5b => _consume(_class()),
      0x5c => _escape(),
      0x2e => _consume(
        flags & _dotAll == 0 ? (rune) => rune != 10 : (_) => true,
      ),
      0x5e => _assert((_, pos) => pos == 0),
      0x24 => _assert(_endOfLine(flags & _crlf != 0)),
      0x2a ||
      0x2b ||
      0x3f ||
      0x7b => invalid('repetition has no preceding expression'),
      _ => _consume(_literalRune(char, sensitive)),
    };
  }

  _Build? _group() {
    final savedFlags = flags;
    if (eat(0x3f) && !eat(0x3a)) {
      if (peek == 0x3d ||
          peek == 0x21 ||
          peek == 0x3c &&
              position + 1 < source.length &&
              (source[position + 1] == 0x3d || source[position + 1] == 0x21)) {
        invalid('lookaround is not supported by Rust regular expressions');
      }
      if (eat(0x50)) {
        if (!eat(0x3c)) invalid('invalid capture group');
        _captureName();
      } else if (eat(0x3c)) {
        _captureName();
      } else {
        bool turnedOff = false;
        var offFlag = false;
        final used = <int>{};
        while (peek != 0x3a && peek != 0x29 && peek >= 0) {
          final flag = _next();
          if (flag == 0x2d) {
            if (turnedOff) invalid('repeated flag negation');
            turnedOff = true;
            continue;
          }
          if (!used.add(flag)) invalid('duplicate regex flag');
          if (turnedOff) offFlag = true;
          final bit = switch (flag) {
            0x69 => _ignoreCase,
            0x73 => _dotAll,
            0x55 => _ungreedy,
            0x52 => _crlf,
            0x6d => 0, // Input is already split on LF.
            0x75 when !turnedOff => 0,
            0x75 => unavailable('byte-mode expressions (Unicode disabled)'),
            0x78 => unavailable('extended whitespace and comment mode'),
            _ => invalid('unrecognized regex flag'),
          };
          flags = turnedOff ? flags & ~bit : flags | bit;
        }
        if (used.isEmpty) invalid('empty regex flags');
        if (turnedOff && !offFlag) invalid('dangling flag negation');
        if (eat(0x29)) return null;
        if (!eat(0x3a)) invalid('unclosed regex flag group');
      }
    }

    if (++depth > _maxNesting) invalid('group nesting limit exceeded');
    final result = _choice();
    depth--;
    if (!eat(0x29)) invalid('unclosed group');
    flags = savedFlags;
    return result;
  }

  void _captureName() {
    final start = position;
    if (peek != 0x5f && !_alphabetic(peek)) {
      invalid('invalid capture group character');
    }
    _next();
    while (peek >= 0 && peek != 0x3e) {
      if (!_alphabetic(peek) &&
          !_numberCharacter(peek) &&
          ![0x5f, 0x2e, 0x5b, 0x5d].contains(peek)) {
        invalid('invalid capture group character');
      }
      _next();
    }
    final name = String.fromCharCodes(source.getRange(start, position));
    if (!eat(0x3e)) invalid('unclosed capture group name');
    if (!_captureNames.add(name)) invalid('duplicate capture group name');
  }

  int? _number() {
    var value = 0;
    final start = position;
    while (peek >= 0x30 && peek <= 0x39) {
      value = value * 10 + _next() - 0x30;
      if (value > 0xffffffff) invalid('decimal literal invalid');
    }
    return position == start ? null : value;
  }

  _Build _quantifiers(_Build atom) {
    var nesting = depth;
    while (true) {
      final int min;
      final int? max;
      if (eat(0x2a)) {
        min = 0;
        max = null;
      } else if (eat(0x2b)) {
        min = 1;
        max = null;
      } else if (eat(0x3f)) {
        min = 0;
        max = 1;
      } else if (eat(0x7b)) {
        min = _number() ?? invalid('invalid repetition count');
        max = eat(0x2c) ? _number() : min;
        if (!eat(0x7d)) invalid('unclosed repetition count');
        if (max != null && max < min) invalid('invalid repetition count range');
      } else {
        return atom;
      }
      if (++nesting > _maxNesting) invalid('expression nesting limit exceeded');
      atom = _repeat(atom, min, max, eat(0x3f) == (flags & _ungreedy != 0));
    }
  }

  _Build _escape() {
    final code = peek;
    if (code == 0x41 || code == 0x7a || code == 0x62 || code == 0x42) {
      _next();
      if ((code == 0x62 || code == 0x42) && peek == 0x7b) {
        unavailable('specialized word boundaries');
      }
      return _assert(switch (code) {
        0x41 => (_, pos) => pos == 0,
        0x7a => (line, pos) => pos == line.runes.length,
        _ => (line, pos) => _boundary(line, pos) == (code == 0x62),
      });
    }
    return _consume(_escapedRune().test);
  }

  _RuneTest _class() {
    final negate = eat(0x5e);
    final tests = <_RuneTest>[];
    var closed = false;
    while (peek >= 0) {
      if (tests.isNotEmpty && eat(0x5d)) {
        closed = true;
        break;
      }
      if (peek == 0x5b) unavailable('nested or POSIX character classes');
      if (position + 1 < source.length &&
          peek == source[position + 1] &&
          [0x26, 0x2d, 0x7e].contains(peek)) {
        unavailable('character-class set operators');
      }
      final start = _classTerm();
      if (peek == 0x2d &&
          position + 1 < source.length &&
          source[position + 1] != 0x5d) {
        if (source[position + 1] == 0x2d) {
          unavailable('character-class subtraction');
        }
        _next();
        final end = _classTerm();
        if (start.rune == null || end.rune == null || start.rune! > end.rune!) {
          invalid('invalid character-class range');
        }
        tests.add(_rangeRune(start.rune!, end.rune!, sensitive));
      } else {
        tests.add(start.test);
      }
    }
    if (!closed) invalid('unclosed character class');
    return (rune) => tests.any((test) => test(rune)) != negate;
  }

  ({int? rune, _RuneTest test}) _classTerm() {
    if (eat(0x5c)) return _escapedRune(inClass: true);
    final code = _next();
    return (rune: code, test: _literalRune(code, sensitive));
  }

  ({int? rune, _RuneTest test}) _escapedRune({bool inClass = false}) {
    if (peek < 0) invalid('trailing escape');
    final code = _next();
    final _RuneTest? shared = switch (code) {
      0x64 || 0x44 => _digit,
      0x73 || 0x53 => _space,
      0x77 || 0x57 => _word,
      0x70 || 0x50 => _unicodeProperty(),
      _ => null,
    };
    if (shared != null) {
      return (rune: null, test: (rune) => shared(rune) == (code >= 0x61));
    }
    final literal = switch (code) {
      0x61 => 7,
      0x66 => 12,
      0x74 => 9,
      0x76 => 11,
      0x72 => 13,
      0x6e => unavailable('matching a line terminator needs multi-line search'),
      0x78 || 0x75 || 0x55 => _hexRune(code),
      >= 0x30 && <= 0x39 => invalid(
        'backreferences and octal escapes are not supported by Rust regex',
      ),
      _ when r'\.^$*+?()[]{}|-#&~ '.runes.contains(code) => code,
      _ => invalid(
        inClass
            ? 'invalid character-class escape'
            : 'unrecognized escape sequence',
      ),
    };
    return (rune: literal, test: _literalRune(literal, sensitive));
  }

  int _hexRune(int code) {
    final braced = eat(0x7b);
    final width = switch (code) {
      0x78 => 2,
      0x75 => 4,
      _ => 8,
    };
    var count = 0;
    var rune = 0;
    while (braced ? peek != 0x7d : count < width) {
      final hex = switch (peek) {
        >= 0x30 && <= 0x39 => peek - 0x30,
        >= 0x41 && <= 0x46 => peek - 0x41 + 10,
        >= 0x61 && <= 0x66 => peek - 0x61 + 10,
        _ => invalid('invalid hexadecimal escape'),
      };
      _next();
      count++;
      rune = rune * 16 + hex;
      if (rune > 0x10ffff) invalid('invalid Unicode scalar');
    }
    if (braced && (!eat(0x7d) || count == 0) ||
        rune >= 0xd800 && rune <= 0xdfff) {
      invalid('invalid Unicode scalar');
    }
    if (rune == 10) {
      unavailable('matching a line terminator needs multi-line search');
    }
    return rune;
  }

  _RuneTest _unicodeProperty() {
    final name = <int>[];
    if (eat(0x7b)) {
      while (peek >= 0 && peek != 0x7d) {
        name.add(_next());
      }
      if (!eat(0x7d) || name.isEmpty) invalid('invalid Unicode property');
    } else {
      if (peek < 0) invalid('missing Unicode property');
      name.add(_next());
    }
    final raw = String.fromCharCodes(name);
    final safe = switch (raw) {
      'L' ||
      'Letter' ||
      'N' ||
      'Number' ||
      'Nd' ||
      'Decimal_Number' ||
      'Lu' ||
      'Uppercase_Letter' ||
      'Ll' ||
      'Lowercase_Letter' ||
      'M' ||
      'Mark' ||
      'Pc' ||
      'Connector_Punctuation' ||
      'Alphabetic' ||
      'White_Space' ||
      'Script=Greek' => raw,
      'Greek' => 'Script=Greek',
      _ => unavailable('Unicode property "$raw"'),
    };
    return _oneUnicode('\\p{$safe}', sensitive: sensitive);
  }
}

_PositionTest _endOfLine(bool crlf) =>
    (line, index) =>
        index == line.runes.length ||
        crlf && index + 1 == line.runes.length && line.runes[index] == 13;

bool _boundary(_SearchLine line, int index) =>
    (index > 0 && _word(line.runes[index - 1])) !=
    (index < line.runes.length && _word(line.runes[index]));

_RuneTest _oneUnicode(String source, {bool sensitive = true}) {
  final regex = RegExp(
    '^(?:$source)\$',
    unicode: true,
    caseSensitive: sensitive,
  );
  return (rune) => rune >= 0 && regex.hasMatch(String.fromCharCode(rune));
}

final _alphabetic = _oneUnicode(r'\p{Alphabetic}');
final _numberCharacter = _oneUnicode(r'\p{N}');
final _nonAsciiDigit = _oneUnicode(r'\p{Nd}');
bool _digit(int rune) =>
    rune >= 0x30 && rune <= 0x39 || rune > 0x7f && _nonAsciiDigit(rune);

final _nonAsciiWord = _oneUnicode(
  r'[\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\u200c\u200d]',
);
bool _word(int rune) =>
    _digit(rune) ||
    rune == 0x5f ||
    rune >= 0x41 && rune <= 0x5a ||
    rune >= 0x61 && rune <= 0x7a ||
    rune > 0x7f && _nonAsciiWord(rune);

bool _space(int rune) =>
    rune >= 9 && rune <= 13 ||
    rune == 0x20 ||
    rune == 0x85 ||
    rune == 0xa0 ||
    rune == 0x1680 ||
    rune >= 0x2000 && rune <= 0x200a ||
    rune == 0x2028 ||
    rune == 0x2029 ||
    rune == 0x202f ||
    rune == 0x205f ||
    rune == 0x3000;

_RuneTest _literalRune(int rune, bool sensitive) => sensitive
    ? (candidate) => candidate == rune
    : _oneUnicode(RegExp.escape(String.fromCharCode(rune)), sensitive: false);

_RuneTest _rangeRune(int first, int last, bool sensitive) {
  if (sensitive) return (candidate) => candidate >= first && candidate <= last;
  final lo = first.toRadixString(16);
  final hi = last.toRadixString(16);
  return _oneUnicode('[\\u{$lo}-\\u{$hi}]', sensitive: false);
}

/// Keep original byte boundaries on malformed UTF-8, displaying a maximal
/// invalid prefix as U+FFFD but never matching it as that actual character.
final class _SearchLine {
  _SearchLine(
    Uint8List bytes, {
    required bool firstLine,
    required void Function() check,
  }) {
    final initialBom =
        firstLine &&
        bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf;
    final prefix = initialBom ? 3 : 0;
    var i = prefix;
    while (i < bytes.length) {
      if ((runes.length & 0xff) == 0) check();
      offsets.add(i - prefix);
      final head = bytes[i++];
      if (head <= 0x7f) {
        runes.add(head);
        continue;
      }
      final width = switch (head) {
        >= 0xc2 && <= 0xdf => 2,
        >= 0xe0 && <= 0xef => 3,
        >= 0xf0 && <= 0xf4 => 4,
        _ => 0,
      };
      if (width == 0) {
        runes.add(-1);
        continue;
      }
      var rune = head & ((1 << (7 - width)) - 1);
      var consumed = 1;
      for (; consumed < width && i < bytes.length; consumed++) {
        final next = bytes[i];
        final low = consumed == 1 && head == 0xe0
            ? 0xa0
            : consumed == 1 && head == 0xf0
            ? 0x90
            : 0x80;
        final high = consumed == 1 && head == 0xed
            ? 0x9f
            : consumed == 1 && head == 0xf4
            ? 0x8f
            : 0xbf;
        if (next < low || next > high) break;
        rune = rune * 64 + (next & 63);
        i++;
      }
      runes.add(consumed == width ? rune : -1);
    }
    offsets.add(i - prefix);
  }

  final runes = <int>[];
  final offsets = <int>[];
  int get lengthBytes => offsets.last;

  String text(int start, int end) => String.fromCharCodes(
    runes.getRange(start, end).map((value) => value < 0 ? 0xfffd : value),
  );

  int unitsBefore(int index) {
    var units = 0;
    for (var i = 0; i < index; i++) {
      units += runes[i] > 0xffff ? 2 : 1;
    }
    return units;
  }
}
