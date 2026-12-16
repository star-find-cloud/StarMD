import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/file_tools/opencode_unicode.dart';

void main() {
  test(
    'NFC-equivalent keys include recursive decomposition and combining order',
    () {
      expect(
        openCodeCanonicalUnicode('Café'),
        openCodeCanonicalUnicode('Cafe\u0301'),
      );
      expect(
        openCodeCanonicalUnicode('\u01fa'),
        openCodeCanonicalUnicode('A\u030a\u0301'),
      );
      expect(openCodeCanonicalUnicode('a\u0315\u0300'), 'a\u0300\u0315');
      expect(
        openCodeCanonicalUnicode('a\u0300\u0301'),
        isNot(openCodeCanonicalUnicode('a\u0301\u0300')),
      );
    },
  );

  test(
    'Windows/Linux-independent canonical Hangul and supplementary scalars',
    () {
      expect(
        openCodeCanonicalUnicode('각.txt'),
        openCodeCanonicalUnicode('\u1100\u1161\u11a8.txt'),
      );
      expect(openCodeCanonicalUnicode('emoji 😀'), 'emoji 😀');
      expect(
        openCodeCanonicalUnicode('ﬃ'),
        isNot(openCodeCanonicalUnicode('ffi')),
      );
    },
  );
}
