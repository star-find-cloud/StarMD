import 'dart:convert' as convert;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/opencode_file_search.dart';

typedef _Json = Map<String, Object?>;

enum _Encoding {
  utf8,
  utf8Bom,
  utf16LeBom,
  utf16BeBom;

  List<int> encode(String text) => switch (this) {
    utf8 => convert.utf8.encode(text),
    utf8Bom => [0xef, 0xbb, 0xbf, ...convert.utf8.encode(text)],
    utf16LeBom => [
      0xff,
      0xfe,
      for (final unit in text.codeUnits) ...[unit & 0xff, unit >> 8],
    ],
    utf16BeBom => [
      0xfe,
      0xff,
      for (final unit in text.codeUnits) ...[unit >> 8, unit & 0xff],
    ],
  };
}

_Json _span(String text, int start, int end) => {
  'text': text,
  'start': start,
  'end': end,
};

_Json _row(int line, int offset, String text, List<_Json> spans) => {
  'entry': {'path': 'doc.txt', 'type': 'file'},
  'line': line,
  'offset': offset,
  'text': text,
  'submatches': spans,
};

// Expected byte offsets and spans were checked against the official rg
// 16.0.0 executable (rev 669cb4c755) on an explicit file, not piped stdin.
// Pinned grep-searcher line_buffer.rs publishes complete lines first, then
// rolls a trailing partial line to position zero at EOF on the decoded path.
void main() {
  late Directory root;
  late File input;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd-bom-anchor-');
    input = File(p.join(root.path, 'doc.txt'));
  });
  tearDown(() => root.delete(recursive: true));

  Future<List<_Json>> grep(String pattern, {bool directory = false}) async {
    final result = await grepOpenCodeFiles(
      absolutePath: directory ? root.path : input.path,
      workspaceRoot: root.path,
      pattern: pattern,
      canAccess: (candidate) =>
          p.equals(candidate, input.path) ||
          (directory && p.equals(candidate, root.path)),
    );
    expect(result.error, isNull, reason: pattern);
    return (result.output!.value! as List).cast<_Json>();
  }

  final word = [_span('word', 0, 4)];
  final or = [_span('or', 1, 3)];

  for (final encoding in [
    _Encoding.utf8Bom,
    _Encoding.utf16LeBom,
    _Encoding.utf16BeBom,
  ]) {
    test(
      'absolute spans restart only on the unterminated decoded row: $encoding',
      () async {
        await input.writeAsBytes(encoding.encode('é\nword\nword'));
        expect(await grep(r'\Aword\z'), [
          _row(2, 3, 'word\n', []),
          _row(3, 8, 'word', word),
        ]);
        expect(await grep(r'(?-m)^word$', directory: true), [
          _row(2, 3, 'word\n', []),
          _row(3, 8, 'word', word),
        ]);
        expect(await grep(r'\Aword\z|or'), [
          _row(2, 3, 'word\n', or),
          _row(3, 8, 'word', word),
        ]);
        expect(await grep(r'^word$'), [
          _row(2, 3, 'word\n', word),
          _row(3, 8, 'word', word),
        ]);
        expect(await grep(r'\z'), [
          _row(1, 0, 'é\n', [_span('', 2, 2)]),
          _row(2, 3, 'word\n', [_span('', 4, 4)]),
          _row(3, 8, 'word', []),
        ]);
      },
    );
  }

  test(
    'unterminated ordinary input and BOM input ending in LF retain context',
    () async {
      await input.writeAsBytes(_Encoding.utf8.encode('é\nword\nword'));
      expect(await grep(r'\Aword\z'), [
        _row(2, 3, 'word\n', []),
        _row(3, 8, 'word', []),
      ]);
      expect(await grep(r'\Aword\z|or'), [
        _row(2, 3, 'word\n', or),
        _row(3, 8, 'word', or),
      ]);

      await input.writeAsBytes(_Encoding.utf8Bom.encode('word\nword\nword\n'));
      expect(await grep(r'\Aword\z'), [
        _row(1, 0, 'word\n', word),
        _row(2, 5, 'word\n', []),
        _row(3, 10, 'word\n', []),
      ]);
    },
  );

  test(
    'an interior U+FEFF stays content and does not select the decoded path',
    () async {
      const pattern = r'\A\u{FEFF}word\z';
      const text = '\uFEFFword';
      final full = [_span(text, 0, 7)];
      await input.writeAsBytes(_Encoding.utf8.encode('é\n$text'));
      expect(await grep(pattern), [_row(2, 3, text, [])]);
      expect(await grep(r'^\u{FEFF}word$'), [_row(2, 3, text, full)]);

      await input.writeAsBytes(_Encoding.utf8Bom.encode('é\n$text'));
      expect(await grep(pattern), [_row(2, 3, text, full)]);
      expect(await grep(r'\u{FEFF}'), [
        _row(2, 3, text, [_span('\uFEFF', 0, 3)]),
      ]);
    },
  );
  test('a stripped BOM alone cannot produce a phantom EOF row', () async {
    for (final encoding in [
      _Encoding.utf8Bom,
      _Encoding.utf16LeBom,
      _Encoding.utf16BeBom,
    ]) {
      await input.writeAsBytes(encoding.encode(''));
      expect(await grep(r'^$'), isEmpty, reason: '$encoding');
      await input.writeAsBytes(encoding.encode('\n'));
      expect(await grep(r'^$'), [
        _row(1, 0, '\n', [_span('', 0, 0)]),
      ], reason: '$encoding');
    }
  });

  test(
    'a following UTF-8 BOM is real content, not a phantom EOF row',
    () async {
      await input.writeAsBytes(_Encoding.utf8Bom.encode('\uFEFF'));
      expect(await grep(r'^$'), isEmpty);
      expect(await grep(r'\u{FEFF}'), [
        _row(1, 0, '\uFEFF', [_span('\uFEFF', 0, 3)]),
      ]);
    },
  );
}
