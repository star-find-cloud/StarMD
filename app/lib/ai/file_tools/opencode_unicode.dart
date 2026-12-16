import 'opencode_unicode_data.dart';

/// A canonical-equivalence key for filename comparison. Comparing NFD keys
/// is equivalent to comparing NFC keys; a filesystem path is never rewritten
/// until a unique actual directory entry has been identified and authorized.
String openCodeCanonicalUnicode(String value) {
  final result = <int>[];

  void add(int rune) {
    if (rune >= 0xac00 && rune < 0xd7a4) {
      // Hangul canonical decomposition is algorithmic (UAX #15, §3.12).
      final index = rune - 0xac00;
      result.add(0x1100 + index ~/ 588);
      result.add(0x1161 + (index % 588) ~/ 28);
      if (index % 28 != 0) result.add(0x11a7 + index % 28);
      return;
    }
    if (unicodeCanonicalDecomposition[rune] case final mapped?) {
      for (final point in mapped) {
        add(point);
      }
      return;
    }
    final order = unicodeCanonicalClasses[rune] ?? 0;
    var position = result.length;
    if (order != 0) {
      while (position > 0 &&
          (unicodeCanonicalClasses[result[position - 1]] ?? 0) > order) {
        position--;
      }
    }
    result.insert(position, rune);
  }

  for (final rune in value.runes) {
    add(rune);
  }
  return String.fromCharCodes(result);
}
