// Ordered Thompson matcher for the pinned ripgrep single-line boundary.
// Compiled Rust-syntax classes use Unicode 16 scalars or raw scoped bytes.
part of 'opencode_file_search.dart';

typedef _Span = ({int start, int end});
typedef _RuneTest = bool Function(int rune);
typedef _PositionTest = bool Function(
  _SearchLine line,
  int position,
  bool reporting,
);
typedef _Build = int Function(_PatternProgram program, int next);
typedef _Thread = ({int instruction, int start, int pending});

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
  _Consume(this.matches, this.next, {required this.unicode});
  final _RuneTest matches;
  final int next;
  final bool unicode;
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

_Build _consume(_RuneTest test, {bool unicode = true}) =>
    (program, next) => program.emit(_Consume(test, next, unicode: unicode));

_Build _assert(_PositionTest test) =>
    (program, next) => program.emit(_Assert(test, next));

_Build _repeat(_Build atom, int min, int? max, bool greedy) {
  if (atom == _empty || max == 0) return _empty;
  return (program, end) {
    _Split choice(int consume, int exit) =>
        greedy ? _Split(consume, exit) : _Split(exit, consume);
    var next = end;
    var prefix = min;
    if (max == null) {
      // Match the pinned Thompson compiler's c_at_least. Reuse the last
      // mandatory atom when looping. For * the equivalent (x+)? shape also
      // preserves leftmost priority when the atom can match without input.
      final fork = choice(end, end);
      final loop = program.emit(fork);
      final more = atom(program, loop);
      if (greedy) {
        fork.first = more;
      } else {
        fork.second = more;
      }
      next = min == 0 ? program.emit(choice(more, end)) : more;
      if (prefix > 0) prefix--;
    } else {
      for (var i = min; i < max; i++) {
        final more = atom(program, next);
        next = program.emit(choice(more, end));
      }
    }
    for (var i = 0; i < prefix; i++) {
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
    if (literal && runes.any((rune) => rune == 0 || rune == 10)) {
      throw const _PatternError(
        'literal pattern contains a NUL or line terminator',
      );
    }
    final parser = literal
        ? null
        : _SearchParser(runes, caseSensitive: caseSensitive, check: check);
    final expression =
        parser?.parse() ??
        _sequence([
          for (final rune in runes) _consume(_literalRune(rune, caseSensitive)),
        ]);
    _absoluteStart = parser?.absoluteStart ?? false;
    _crlfLook = parser?.crlfLook ?? false;
    final program = _PatternProgram(check);
    _start = expression(program, 0);
    _ops = program.ops;
    check();
  }

  late final List<_Instruction> _ops;
  late final int _start;
  late final bool _absoluteStart;
  late final bool _crlfLook;

  /// A line may be selected even when no spans can be reported for it.
  /// Ripgrep's printer re-evaluates with preceding bytes still in context,
  /// unlike line-candidate matching. It caps the context at the row's end
  /// with the terminator trimmed; offsets at the untrimmed row end are omitted.
  List<_Span>? spansForLine(
    _SearchLine line, {
    required void Function() check,
    required int limit,
  }) {
    // ripgrep 16.0.0 crates/printer/src/{json.rs:626–657,util.rs:511–535}.
    final after = line.lengthBytes + (line.terminated ? 1 : 0);
    final hasPrefix = _absoluteStart && !line.startsReportingBuffer;
    final clipsCrlf = _crlfLook && line.hasTrailingCrlf;
    final candidates = _matches(line, check, reporting: false);
    if (hasPrefix || clipsCrlf) {
      if (candidates.isEmpty) return null;
      return _matches(
        line,
        check,
        reporting: true,
      ).takeWhile((span) => span.start < after).take(limit).toList();
    }
    final iterator = candidates.iterator;
    if (!iterator.moveNext()) return null;
    final spans = <_Span>[];
    do {
      if (iterator.current.start >= after) break;
      spans.add(iterator.current);
    } while (spans.length < limit && iterator.moveNext());
    return spans;
  }

  Iterable<_Span> _matches(
    _SearchLine line,
    void Function() check, {
    required bool reporting,
  }) sync* {
    var from = 0;
    int? previousEnd;
    while (from <= line.lengthBytes) {
      final result = _find(line, from, check, reporting: reporting);
      if (result == null) break;
      final empty = result.start == result.end;
      from = empty ? result.end + 1 : result.end;
      // Rust's byte iterator skips empty matches right after a prior match.
      if (empty && result.end == previousEnd) continue;
      previousEnd = result.end;
      yield result;
    }
  }

  _Span? _find(
    _SearchLine line,
    int from,
    void Function() check, {
    required bool reporting,
  }) {
    var active = <_Thread>[];
    var seen = <int>{};
    var next = <_Thread>[];
    var nextSeen = <int>{};
    var runeIndex = line._atOrAfter(from);
    _Span? best;
    void accept(int start, int end) => best = (start: start, end: end);

    for (var pos = from; pos <= line.lengthBytes; pos++) {
      if ((pos & 255) == 0) check();
      // Earlier starts and alternatives have priority. After an accept only
      // still-live higher priority threads may replace its result.
      if (best == null) {
        _enqueue(active, seen, _start, pos, pos, line, reporting, accept);
      }
      if (pos == line.lengthBytes) return best;
      next.clear();
      nextSeen.clear();
      while (line.offsets[runeIndex] < pos) {
        runeIndex++;
      }
      final startsRune = line.offsets[runeIndex] == pos;
      final rune = startsRune ? line.runes[runeIndex] : -1;
      final byte = line.byteAt(pos);
      for (final thread in active) {
        var nextInstruction = thread.instruction;
        var remaining = thread.pending;
        if (remaining == 0) {
          final op = _ops[thread.instruction] as _Consume;
          final value = op.unicode ? rune : byte;
          if (value < 0 || !op.matches(value)) continue;
          nextInstruction = op.next;
          remaining = op.unicode ? line.offsets[runeIndex + 1] - pos : 1;
        }
        // A successfully matched scalar takes 1–4 ordered byte transitions.
        // The pending state competes with raw-byte alternatives at the same
        // priority, rather than letting faster byte branches win incorrectly.
        if (remaining > 1) {
          final pending = remaining - 1;
          if (nextSeen.add((nextInstruction << 2) | pending)) {
            next.add((
              instruction: nextInstruction,
              start: thread.start,
              pending: pending,
            ));
          }
        } else if (_enqueue(
          next,
          nextSeen,
          nextInstruction,
          thread.start,
          pos + 1,
          line,
          reporting,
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
    bool reporting,
    void Function(int, int) accept,
  ) {
    if (_ops[instruction] is _Consume) {
      if (seen.add(instruction << 2)) {
        threads.add((instruction: instruction, start: start, pending: 0));
      }
      return false;
    }
    final pending = [instruction];
    while (pending.isNotEmpty) {
      final ip = pending.removeLast();
      if (!seen.add(ip << 2)) continue;
      switch (_ops[ip]) {
        case _Accept():
          accept(start, position);
          return true;
        case _Consume():
          threads.add((instruction: ip, start: start, pending: 0));
        case _Assert(:final matches, :final next):
          if (matches(line, position, reporting)) pending.add(next);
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
const _lineAnchors = 2;
const _ungreedy = 4;
const _crlf = 8;
const _extended = 16;
const _unicodeMode = 32;
const _dotAll = 64;

enum _Boundary { word, notWord, start, end, startHalf, endHalf }

typedef _LiteralAtom = ({int rune, bool rawByte});

final class _SearchParser {
  _SearchParser(this.source, {required bool caseSensitive, required this.check})
    : flags = _unicodeMode | _lineAnchors | (caseSensitive ? 0 : _ignoreCase);

  final List<int> source;
  final void Function() check;
  int position = 0;
  int flags;
  int depth = 0;
  bool _commentAteEnd = false;
  bool absoluteStart = false;
  bool crlfLook = false;
  final _captureNames = <String>{};
  bool get sensitive => flags & _ignoreCase == 0;
  bool get unicode => flags & _unicodeMode != 0;
  int get _raw => position < source.length ? source[position] : -1;

  int get peek {
    if (flags & _extended != 0) _skipTrivia();
    return _raw;
  }

  int _next() {
    final char = source[position++];
    if ((position & 0xff) == 0) check();
    return char;
  }

  void _skipTrivia() {
    while (_raw >= 0) {
      if (_unicodeSpace.contains(_raw)) {
        _next();
      } else if (_raw == 0x23) {
        while (_raw >= 0 && _raw != 10) {
          _next();
        }
        if (_raw < 0) _commentAteEnd = true;
      } else {
        return;
      }
    }
  }

  bool _eatRaw(int char) {
    if (_raw != char) return false;
    _next();
    return true;
  }

  bool eat(int char) {
    if (peek != char) return false;
    return _eatRaw(char);
  }

  Never invalid(String message) => throw _PatternError(message);

  _Build parse() {
    final result = _choice();
    if (_commentAteEnd) {
      invalid('extended-mode comment leaves the enclosing group unclosed');
    }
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
      0x5b => _consume(_topClass().contains, unicode: unicode),
      0x5c => _escape(),
      0x2e => _dot(),
      0x5e => _startOfLine(),
      0x24 => _endOfLine(),
      0x2a ||
      0x2b ||
      0x3f ||
      0x7b => invalid('repetition has no preceding expression'),
      _ => _literal((rune: char, rawByte: false)),
    };
  }

  _Build? _group() {
    final savedFlags = flags;
    if (eat(0x3f) && !_eatRaw(0x3a)) {
      if (_raw == 0x3d ||
          _raw == 0x21 ||
          _raw == 0x3c &&
              position + 1 < source.length &&
              (source[position + 1] == 0x3d || source[position + 1] == 0x21)) {
        invalid('lookaround is not supported by Rust regular expressions');
      }
      if (_eatRaw(0x50)) {
        if (!_eatRaw(0x3c)) invalid('invalid capture group');
        _captureName();
      } else if (_eatRaw(0x3c)) {
        _captureName();
      } else {
        var nextFlags = flags;
        var turnedOff = false;
        var offFlag = false;
        final used = <int>{};
        while (_raw != 0x3a && _raw != 0x29 && _raw >= 0) {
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
            0x6d => _lineAnchors,
            0x75 => _unicodeMode,
            0x78 => _extended,
            _ => invalid('unrecognized regex flag'),
          };
          nextFlags = turnedOff ? nextFlags & ~bit : nextFlags | bit;
        }
        if (used.isEmpty) invalid('empty regex flags');
        if (turnedOff && !offFlag) invalid('dangling flag negation');
        if (_eatRaw(0x29)) {
          flags = nextFlags;
          return null;
        }
        if (!_eatRaw(0x3a)) invalid('unclosed regex flag group');
        flags = nextFlags;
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
    if (_raw != 0x5f && !_alphabetic(_raw)) {
      invalid('invalid capture group character');
    }
    _next();
    while (_raw >= 0 && _raw != 0x3e) {
      if (!_alphabetic(_raw) &&
          !_numberCharacter(_raw) &&
          ![0x5f, 0x2e, 0x5b, 0x5d].contains(_raw)) {
        invalid('invalid capture group character');
      }
      _next();
    }
    final name = String.fromCharCodes(source.getRange(start, position));
    if (!_eatRaw(0x3e)) invalid('unclosed capture group name');
    if (!_captureNames.add(name)) invalid('duplicate capture group name');
  }

  int? _number() {
    while (_unicodeSpace.contains(_raw)) {
      _next();
    }
    var value = 0;
    var digits = 0;
    while (peek >= 0x30 && peek <= 0x39) {
      value = value * 10 + _next() - 0x30;
      if (value > 0xffffffff) invalid('decimal literal invalid');
      digits++;
    }
    while (_unicodeSpace.contains(_raw)) {
      _next();
    }
    return digits == 0 ? null : value;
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
    final code = _raw;
    if (code < 0) invalid('trailing escape');
    if (code == 0x41 || code == 0x7a) {
      _next();
      return code == 0x41
          ? _absoluteStartAssert()
          : _assert((line, pos, _) => pos == line.lengthBytes);
    }
    if (code == 0x62 || code == 0x42 || code == 0x3c || code == 0x3e) {
      _next();
      var kind = switch (code) {
        0x62 => _Boundary.word,
        0x42 => _Boundary.notWord,
        0x3c => _Boundary.start,
        _ => _Boundary.end,
      };
      final opening = position;
      if (code == 0x62 && _eatRaw(0x7b)) {
        while (_unicodeSpace.contains(_raw)) {
          _next();
        }
        // A decimal brace following \\b is a repetition, not a name.
        if (_raw >= 0x30 && _raw <= 0x39) {
          position = opening;
          return _assert(_boundary(kind, unicode));
        }
        final name = <int>[];
        while (peek >= 0 && peek != 0x7d) {
          name.add(_next());
        }
        if (!eat(0x7d)) invalid('unclosed word boundary');
        kind = switch (String.fromCharCodes(name)) {
          'start' => _Boundary.start,
          'end' => _Boundary.end,
          'start-half' => _Boundary.startHalf,
          'end-half' => _Boundary.endHalf,
          _ => invalid('unrecognized word boundary'),
        };
      }
      return _assert(_boundary(kind, unicode));
    }
    final term = _escapedTerm();
    return term.literal != null
        ? _literal(term.literal!)
        : _consume(term.set!.contains, unicode: unicode);
  }

  _Build _dot() {
    final excludesCr = flags & _crlf != 0 && flags & _dotAll == 0;
    return _consume(
      excludesCr ? (rune) => rune != 10 && rune != 13 : (rune) => rune != 10,
      unicode: unicode,
    );
  }

  _Build _startOfLine() {
    if (flags & _lineAnchors == 0) return _absoluteStartAssert();
    if (flags & _crlf == 0) return _assert((_, pos, _) => pos == 0);
    crlfLook = true;
    return _assert(
      (line, pos, reporting) =>
          pos == 0 ||
          (reporting || pos != line.lengthBytes || !line.hasTrailingCrlf) &&
              line.byteAt(pos - 1) == 13,
    );
  }

  _Build _endOfLine() {
    if (flags & (_lineAnchors | _crlf) != (_lineAnchors | _crlf)) {
      return _assert((line, pos, _) => pos == line.lengthBytes);
    }
    crlfLook = true;
    return _assert(
      (line, pos, reporting) => pos == line.lengthBytes
          ? reporting || !line.hasTrailingCrlf
          : line.byteAt(pos) == 13,
    );
  }

  _Build _absoluteStartAssert() {
    absoluteStart = true;
    return _assert(
      (line, pos, reporting) =>
          pos == 0 && (!reporting || line.startsReportingBuffer),
    );
  }

  _RuneSet _topClass() {
    final set = _class();
    // The Rust HIR simplifies a singleton class to a literal. The line
    // search builder rejects a literal LF/NUL but permits multi-member sets
    // containing them (LF cannot be consumed by this line scanner).
    if (set.bounds.length == 2 &&
        set.bounds.last == set.bounds.first + 1 &&
        (set.bounds.first == 0 || set.bounds.first == 10)) {
      invalid('regex contains a NUL or line terminator');
    }
    return set;
  }

  _Build _literal(_LiteralAtom value) {
    final rune = value.rune;
    if (rune == 10 || rune == 0) {
      invalid('regex contains a NUL or line terminator');
    }
    if (unicode || value.rawByte || rune <= 0x7f) {
      return _consume(
        _literalRune(rune, sensitive, unicode: unicode),
        unicode: unicode,
      );
    }
    // In -u a verbatim or Unicode escape still denotes its UTF-8 sequence;
    // only the fixed two-digit x escape is a raw byte.
    return _sequence([
      for (final byte in utf8.encode(String.fromCharCode(rune)))
        _consume(_literalRune(byte, true, unicode: false), unicode: false),
    ]);
  }

  _RuneSet _fold(_RuneSet set) =>
      sensitive ? set : set.folded(unicode: unicode);

  _RuneSet _class() {
    if (++depth > _maxNesting) {
      invalid('character-class nesting limit exceeded');
    }
    final negate = eat(0x5e);
    var group = _emptySet;
    var precededByDash = false;
    while (eat(0x2d)) {
      group = _RuneSet.range(0x2d, 0x2d);
      precededByDash = true;
    }
    if (!precededByDash && eat(0x5d)) group = _RuneSet.range(0x5d, 0x5d);
    var left = _emptySet;
    var operation = _ClassOp.union;
    while (peek >= 0 && peek != 0x5d) {
      if (position + 1 < source.length && peek == source[position + 1]) {
        final next = switch (peek) {
          0x26 => _ClassOp.intersection,
          0x2d => _ClassOp.difference,
          0x7e => _ClassOp.symmetricDifference,
          _ => null,
        };
        if (next != null) {
          _next();
          _next();
          left = left.combine(_fold(group), operation);
          operation = next;
          group = _emptySet;
          continue;
        }
      }
      if (eat(0x5b)) {
        group = group.union(_maybePosix() ?? _class());
        continue;
      }
      final start = _classTerm();
      if (peek == 0x2d) {
        final dash = position;
        _next();
        if (peek == 0x5d || peek == 0x2d || peek < 0) {
          position = dash;
        } else {
          final end = _classTerm();
          final first = start.literal;
          final last = end.literal;
          if (first == null || last == null || first.rune > last.rune) {
            invalid('invalid character-class range');
          }
          final low = _classRune(first);
          final high = _classRune(last);
          if (!unicode && low > high) invalid('invalid byte class range');
          group = group.union(_RuneSet.range(low, high));
          continue;
        }
      }
      if (start.literal case final literal?) {
        final code = _classRune(literal);
        group = group.union(_RuneSet.range(code, code));
      } else {
        group = group.union(start.set!);
      }
    }
    if (!eat(0x5d)) invalid('unclosed character class');
    depth--;
    final settled = left.combine(_fold(group), operation);
    return negate ? settled.negate(unicode: unicode) : settled;
  }

  int _classRune(_LiteralAtom term) {
    if (!unicode && !term.rawByte && term.rune > 0x7f) {
      invalid('Unicode scalar not allowed in byte-mode character class');
    }
    return term.rune;
  }

  _RuneSet? _maybePosix() {
    final opening = position;
    if (!_eatRaw(0x3a)) return null;
    final negate = _eatRaw(0x5e);
    final start = position;
    while (_raw >= 0x61 && _raw <= 0x7a) {
      _next();
    }
    final set =
        _asciiClasses[String.fromCharCodes(source.getRange(start, position))];
    if (set == null || !_eatRaw(0x3a) || !_eatRaw(0x5d)) {
      // Rust treats an unknown ASCII class as ordinary nested class syntax.
      position = opening;
      return null;
    }
    final folded = _fold(set);
    return negate ? folded.negate(unicode: unicode) : folded;
  }

  ({_LiteralAtom? literal, _RuneSet? set}) _classTerm() {
    if (eat(0x5c)) return _escapedTerm(inClass: true);
    if (peek < 0) invalid('unclosed character class');
    return (literal: (rune: _next(), rawByte: false), set: null);
  }

  ({_LiteralAtom? literal, _RuneSet? set}) _escapedTerm({
    bool inClass = false,
  }) {
    if (_raw < 0) invalid('trailing escape');
    final code = _next();
    if (code == 0x70 || code == 0x50) {
      if (!unicode) invalid('Unicode property used with Unicode mode disabled');
      return (literal: null, set: _unicodeClass(code == 0x50));
    }
    final shortcuts = switch (code) {
      0x64 || 0x44 => unicode ? _unicodeDigit : _asciiDigit,
      0x73 || 0x53 => unicode ? _unicodeSpace : _asciiSpace,
      0x77 || 0x57 => unicode ? _unicodeWord : _asciiWord,
      _ => null,
    };
    if (shortcuts != null) {
      final set = _fold(shortcuts);
      return (
        literal: null,
        set: code < 0x61 ? set.negate(unicode: unicode) : set,
      );
    }
    if (code == 0x78 || code == 0x75 || code == 0x55) {
      return (literal: _hexRune(code), set: null);
    }
    final literal = switch (code) {
      0x61 => 7,
      0x66 => 12,
      0x74 => 9,
      0x76 => 11,
      0x72 => 13,
      0x6e => 10,
      >= 0x30 && <= 0x39 => invalid(
        'backreferences and octal escapes are not supported by Rust regex',
      ),
      // regex-syntax::is_escapeable_character: ASCII punctuation and
      // whitespace are escapable, except the special boundaries below.
      _
          when code < 0x80 &&
              !(code >= 0x41 && code <= 0x5a) &&
              !(code >= 0x61 && code <= 0x7a) &&
              code != 0x3c &&
              code != 0x3e =>
        code,
      _ => invalid(
        inClass
            ? 'invalid character-class escape'
            : 'unrecognized escape sequence',
      ),
    };
    return (literal: (rune: literal, rawByte: false), set: null);
  }

  _LiteralAtom _hexRune(int code) {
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
    return (rune: rune, rawByte: !braced && code == 0x78);
  }

  _RuneSet _unicodeClass(bool negated) {
    final chars = <int>[];
    if (eat(0x7b)) {
      while (peek >= 0 && peek != 0x7d) {
        chars.add(_next());
      }
      if (!eat(0x7d) || chars.isEmpty) invalid('invalid Unicode property');
    } else {
      if (peek < 0) invalid('missing Unicode property');
      chars.add(_next());
    }
    final raw = String.fromCharCodes(chars);
    final int split;
    final int width;
    if (raw.contains('!=')) {
      split = raw.indexOf('!=');
      width = 2;
      negated = !negated;
    } else if (raw.contains(':')) {
      split = raw.indexOf(':');
      width = 1;
    } else {
      split = raw.indexOf('=');
      width = 1;
    }
    final set = split < 0
        ? _unicodePropertySet(raw, null)
        : _unicodePropertySet(
            raw.substring(0, split),
            raw.substring(split + width),
          );
    if (set == null) invalid('unknown Unicode property or value "$raw"');
    final folded = _fold(set);
    return negated ? folded.negate(unicode: true) : folded;
  }
}

_PositionTest _boundary(_Boundary kind, bool unicode) => (line, index, _) {
  final bool before;
  final bool after;
  if (unicode) {
    final next = line._atOrAfter(index);
    final boundary = line.offsets[next] == index;
    before =
        boundary && next > 0 && _unicodeWord.contains(line.runes[next - 1]);
    after =
        boundary &&
        next < line.runes.length &&
        _unicodeWord.contains(line.runes[next]);
    // Unicode negative/half boundaries cannot match inside a valid UTF-8
    // scalar or beside a malformed required side of the assertion.
    if ((kind == _Boundary.notWord || kind == _Boundary.startHalf) &&
        (!boundary || next > 0 && line.runes[next - 1] < 0)) {
      return false;
    }
    if ((kind == _Boundary.notWord || kind == _Boundary.endHalf) &&
        (!boundary || next < line.runes.length && line.runes[next] < 0)) {
      return false;
    }
  } else {
    before = index > 0 && _asciiWord.contains(line.byteAt(index - 1));
    after = index < line.lengthBytes && _asciiWord.contains(line.byteAt(index));
  }
  return switch (kind) {
    _Boundary.word => before != after,
    _Boundary.notWord => before == after,
    _Boundary.start => !before && after,
    _Boundary.end => before && !after,
    _Boundary.startHalf => !before,
    _Boundary.endHalf => !after,
  };
};

/// Keep original byte boundaries on malformed UTF-8, displaying a maximal
/// invalid prefix as U+FFFD but never matching it as that actual character.
final class _SearchLine {
  _SearchLine(
    this._bytes, {
    required bool firstLine,
    required this.startsReportingBuffer,
    required this.terminated,
    required void Function() check,
  }) {
    final bytes = _bytes;
    final initialBom =
        firstLine &&
        bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf;
    _prefix = initialBom ? 3 : 0;
    final prefix = _prefix;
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

  final Uint8List _bytes;
  final bool startsReportingBuffer, terminated;
  late final int _prefix;
  final runes = <int>[];
  final offsets = <int>[];
  int get lengthBytes => offsets.last;
  bool get hasTrailingCrlf =>
      terminated && lengthBytes > 0 && byteAt(lengthBytes - 1) == 13;

  int byteAt(int index) => _bytes[_prefix + index];

  int _atOrAfter(int byte) {
    var lo = 0;
    var hi = offsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >>> 1;
      if (offsets[mid] < byte) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  String text(int start, int end) => String.fromCharCodes(
    runes.getRange(start, end).map((value) => value < 0 ? 0xfffd : value),
  );

  String textBytes(int start, int end) {
    final bytes = Uint8List.sublistView(_bytes, _prefix + start, _prefix + end);
    final shown = utf8.decode(bytes, allowMalformed: true);
    // Dart strips a BOM from each separate decode; rg only strips the
    // physical stream BOM, not an ordinary matched U+FEFF.
    return bytes.length >= 3 &&
            bytes[0] == 0xef &&
            bytes[1] == 0xbb &&
            bytes[2] == 0xbf
        ? '\uFEFF$shown'
        : shown;
  }

  int unitsBeforeByte(int byte) {
    final cut = _atOrAfter(byte);
    // For a split valid scalar, the upstream Unicode preview begins before
    // that scalar. Raw byte coordinates still point into its actual middle.
    final end = offsets[cut] == byte ? cut : cut - 1;
    var units = 0;
    for (var i = 0; i < end; i++) {
      units += runes[i] > 0xffff ? 2 : 1;
    }
    return units;
  }
}
