// Character classes and simple Unicode folding for the Dart Thompson matcher.
// Source: regex 1.13.2 regex-syntax/src/{ast/parse,hir/translate,unicode}.rs.
part of 'opencode_file_search.dart';

enum _ClassOp { intersection, difference, symmetricDifference, union }

/// Ordered half-open interval boundaries; an odd number of boundaries below
/// or at a scalar means it is in the set. Operations work on intervals rather
/// than expanding a Unicode property to individual characters.
final class _RuneSet {
  const _RuneSet(this.bounds);

  factory _RuneSet.range(int first, int last) =>
      _RuneSet(<int>[first, last + 1]);

  final List<int> bounds;

  bool contains(int point) {
    var lo = 0;
    var hi = bounds.length;
    while (lo < hi) {
      final mid = (lo + hi) >>> 1;
      if (bounds[mid] <= point) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo.isOdd;
  }

  _RuneSet combine(_RuneSet other, _ClassOp operation) {
    final results = <int>[];
    final right = other.bounds;
    var a = 0;
    var b = 0;
    var old = false;
    while (a < bounds.length || b < right.length) {
      final next = a >= bounds.length
          ? right[b]
          : b >= right.length
          ? bounds[a]
          : math.min(bounds[a], right[b]);
      if (a < bounds.length && bounds[a] == next) a++;
      if (b < right.length && right[b] == next) b++;
      final value = switch (operation) {
        _ClassOp.intersection => a.isOdd && b.isOdd,
        _ClassOp.difference => a.isOdd && b.isEven,
        _ClassOp.symmetricDifference => a.isOdd != b.isOdd,
        _ClassOp.union => a.isOdd || b.isOdd,
      };
      if (value != old) results.add(next);
      old = value;
    }
    return _RuneSet(results);
  }

  _RuneSet union(_RuneSet other) => combine(other, _ClassOp.union);

  _RuneSet negate({required bool unicode}) =>
      (unicode ? _scalarAlphabet : _byteAlphabet).combine(
        this,
        _ClassOp.difference,
      );

  _RuneSet folded({required bool unicode}) {
    final extras = <int>[];
    if (unicode) {
      for (final group in _foldGroups) {
        if (group.any(contains)) {
          extras.addAll(group.where((r) => !contains(r)));
        }
      }
    } else {
      for (var upper = 0x41; upper <= 0x5a; upper++) {
        final lower = upper + 0x20;
        if (contains(upper) != contains(lower)) {
          extras.add(contains(upper) ? lower : upper);
        }
      }
    }
    if (extras.isEmpty) return this;
    extras.sort();
    final additions = <int>[];
    for (final rune in extras) {
      if (additions.isNotEmpty && rune == additions.last) {
        additions[additions.length - 1] = rune + 1;
      } else {
        additions.addAll([rune, rune + 1]);
      }
    }
    return union(_RuneSet(additions));
  }
}

const _emptySet = _RuneSet([]);
const _scalarAlphabet = _RuneSet([0, 0xd800, 0xe000, 0x110000]);
const _byteAlphabet = _RuneSet([0, 256]);

/// Unsigned LEB128, verified by the build-time generator; never model data.
Iterable<int> _unicodeTableInts(String encoded) sync* {
  var current = 0;
  var shift = 0;
  for (final byte in base64.decode(encoded)) {
    current |= (byte & 0x7f) << shift;
    if (byte & 0x80 == 0) {
      yield current;
      current = 0;
      shift = 0;
    } else {
      shift += 7;
    }
  }
}

final _unicodeSetCache = <int, _RuneSet>{};

_RuneSet? _namedRuneSet(String key) {
  final index = _unicodeSearchNames[key];
  if (index == null) return null;
  return _unicodeSetCache.putIfAbsent(index, () {
    var end = 0;
    final bounds = [
      for (final delta in _unicodeTableInts(_unicodeSearchRanges[index]))
        end += delta,
    ];
    return _RuneSet(bounds);
  });
}

List<List<int>> _searchFoldGroups() {
  final values = _unicodeTableInts(_unicodeSearchSimpleFold).iterator;
  final groups = <List<int>>[];
  while (values.moveNext()) {
    groups.add([
      for (var i = values.current; i > 0; i--)
        if (values.moveNext()) values.current,
    ]);
  }
  return groups;
}

final _foldGroups = _searchFoldGroups();
final _foldEquivalents = {
  for (final group in _foldGroups)
    for (final rune in group) rune: group,
};

_RuneTest _literalRune(int rune, bool sensitive, {bool unicode = true}) {
  if (sensitive) return (candidate) => candidate == rune;
  if (unicode) {
    final alternatives = _foldEquivalents[rune];
    return alternatives == null
        ? (candidate) => candidate == rune
        : alternatives.contains;
  }
  final other = rune >= 0x41 && rune <= 0x5a
      ? rune + 0x20
      : rune >= 0x61 && rune <= 0x7a
      ? rune - 0x20
      : rune;
  return (candidate) => candidate == rune || candidate == other;
}

// regex-syntax/src/unicode.rs:841–883. UAX44 loose ASCII matching removes
// spaces, underscores, dashes, and an initial "is" (except alias "isc").
String _normalizeProperty(String raw) {
  final prefixed = raw.length >= 2 && raw.substring(0, 2).toLowerCase() == 'is';
  final name = String.fromCharCodes([
    for (final c in raw.codeUnits.skip(prefixed ? 2 : 0))
      if (c <= 0x7f && c != 0x20 && c != 0x2d && c != 0x5f)
        c >= 0x41 && c <= 0x5a ? c + 0x20 : c,
  ]);
  return prefixed && name == 'c' ? 'isc' : name;
}

_RuneSet? _unicodePropertySet(String name, String? value) {
  final normalized = _normalizeProperty(name);
  final property = _unicodeSearchProperties[normalized];
  if (value != null) {
    if (property == null) return null;
    final code = _normalizeProperty(value);
    return _namedRuneSet('$property:$code');
  }
  if (property != null &&
      normalized != 'cf' &&
      normalized != 'sc' &&
      normalized != 'lc') {
    return _namedRuneSet('bool:$property');
  }
  return _namedRuneSet('gc:$normalized') ?? _namedRuneSet('sc:$normalized');
}

final _alphabetic = _namedRuneSet('bool:alpha')!.contains;
final _numberCharacter = _namedRuneSet('gc:n')!.contains;
final _unicodeDigit = _namedRuneSet('gc:nd')!;
final _unicodeSpace = _namedRuneSet('bool:wspace')!;
final _unicodeWord = _namedRuneSet('bool:alpha')!
    .union(_namedRuneSet('bool:joinc')!)
    .union(_unicodeDigit)
    .union(_namedRuneSet('gc:m')!)
    .union(_namedRuneSet('gc:pc')!);

const _asciiDigit = _RuneSet([0x30, 0x3a]);
const _asciiSpace = _RuneSet([0x09, 0x0e, 0x20, 0x21]);
const _asciiWord = _RuneSet([0x30, 0x3a, 0x41, 0x5b, 0x5f, 0x60, 0x61, 0x7b]);

// regex-syntax/src/ast/mod.rs ClassAsciiKind. POSIX classes never use Unicode
// properties; if Unicode case-insensitivity is on their members still fold.
const _asciiClasses = <String, _RuneSet>{
  'alnum': _RuneSet([0x30, 0x3a, 0x41, 0x5b, 0x61, 0x7b]),
  'alpha': _RuneSet([0x41, 0x5b, 0x61, 0x7b]),
  'ascii': _RuneSet([0, 128]),
  'blank': _RuneSet([0x09, 0x0a, 0x20, 0x21]),
  'cntrl': _RuneSet([0, 32, 127, 128]),
  'digit': _asciiDigit,
  'graph': _RuneSet([33, 127]),
  'lower': _RuneSet([0x61, 0x7b]),
  'print': _RuneSet([32, 127]),
  'punct': _RuneSet([33, 48, 58, 65, 91, 97, 123, 127]),
  'space': _asciiSpace,
  'upper': _RuneSet([0x41, 0x5b]),
  'word': _asciiWord,
  'xdigit': _RuneSet([0x30, 0x3a, 0x41, 0x47, 0x61, 0x67]),
};
