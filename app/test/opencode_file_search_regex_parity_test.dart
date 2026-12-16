import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/file_tools/opencode_file_search.dart';
import 'package:starmd/ai/session/session_runner.dart';

typedef _Json = Map<String, Object?>;

_Json _span(String text, int start, int end) => {
  'text': text,
  'start': start,
  'end': end,
};

List<_Json> _hits(SessionLocalToolResult result, String pattern) {
  expect(result.error, isNull, reason: pattern);
  return (result.output!.value! as List).cast<_Json>();
}

// Public grep contract, not parser internals. Verified with the official rg
// 16.0.0 x64 Linux release archive, matching the SHA-256 in OpenCode v2.5.0
// packages/core/src/ripgrep/release.ts (PLATFORM["x64-linux"]).
// packages/core/src/ripgrep.ts:269–283 uses:
//   --no-config --json --hidden --no-messages [--fixed-strings]
//   [--ignore-case] --glob=!**/.git/** -- PATTERN FILE
// The oracle ran in a temporary development fixture only. These tests use
// real host files and the Dart entry point, with no CLI/runtime dependency.
void main() {
  late Directory root;
  late File fixture;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd-grep-parity-');
    fixture = File('${root.path}${Platform.pathSeparator}fixture.txt');
  });

  tearDown(() => root.delete(recursive: true));

  Future<SessionLocalToolResult> grep(
    String pattern, {
    bool caseSensitive = true,
    bool literal = false,
    FutureOr<bool> Function(String)? access,
  }) => grepOpenCodeFiles(
    absolutePath: fixture.path,
    workspaceRoot: root.path,
    pattern: pattern,
    caseSensitive: caseSensitive,
    literal: literal,
    canAccess: access ?? (path) => path == fixture.path,
  );

  Future<void> expectSpans(
    String pattern,
    String body,
    List<_Json> spans, {
    bool caseSensitive = true,
    bool literal = false,
  }) async {
    await fixture.writeAsString('$body\n');
    final result = await grep(
      pattern,
      caseSensitive: caseSensitive,
      literal: literal,
    );
    expect(_hits(result, pattern), [
      {
        'entry': {'path': 'fixture.txt', 'type': 'file'},
        'line': 1,
        'offset': 0,
        'text': '$body\n',
        'submatches': spans,
      },
    ], reason: pattern);
  }

  test('Unicode script, aliases and properties report UTF-8 spans', () async {
    await expectSpans(r'\p{Han}+', 'A诗🐉漢字한國かな', [
      _span('诗', 1, 4),
      _span('漢字', 8, 14),
      _span('國', 17, 20),
    ]);
    await expectSpans(r'\p{IsHan}', '字α', [_span('字', 0, 3)]);
    await expectSpans(r'\p{sc=Han}+\p{Script_Extensions=Hira}', 'A子あ字ア汉々', [
      _span('子あ', 1, 7),
    ]);
    await expectSpans(r'\p{Greek}+\p{Nd}+', 'éαβ٢β23Ω', [
      _span('αβ٢', 2, 8),
      _span('β23', 8, 12),
    ]);
    await expectSpans(r'\pL+\P{ASCII}', 'Abα! Ω9 一🐉', [
      _span('Abα', 0, 4),
      _span('一🐉', 10, 17),
    ]);
  });

  test('ASCII POSIX classes support nested Rust set algebra', () async {
    await expectSpans(r'[[:alpha:]&&[a-z]--[aeiou]]+', 'a bc E β 3 kxy', [
      _span('bc', 2, 4),
      _span('kxy', 12, 15),
    ]);
    await expectSpans(r'[a-g~~b-h]+', 'abceghx', [
      _span('a', 0, 1),
      _span('h', 5, 6),
    ]);
    await expectSpans(r'[[:^digit:]&&[[:alnum:]]]+', 'A9 z4 α_1 x', [
      _span('A', 0, 1),
      _span('z', 3, 4),
      _span('x', 11, 12),
    ]);
    await expectSpans(r'[a-c[x-z]]+', 'a bcdxyz e', [
      _span('a', 0, 1),
      _span('bc', 2, 4),
      _span('xyz', 5, 8),
    ]);
  });

  test(
    'expanded mode handles class spacing, escapes and inline comments',
    () async {
      const pattern = r'(?x) ^ [ A - C ] \x{20}  5  [[:digit:]]  $';
      await fixture.writeAsString('B 52\nB 5\nB 5٤\n');
      final result = await grep(pattern);
      expect(_hits(result, pattern).map((hit) => hit['submatches']), [
        [_span('B 52', 0, 4)],
      ]);
      await expectSpans(r'(?x) ^ a\ b(?-x: #) [\#] $', 'a b ##', [
        _span('a b ##', 0, 6),
      ]);
      await expectSpans('(?x)^a # ignored\n b\$', 'ab', [_span('ab', 0, 2)]);
    },
  );

  test('all hexadecimal escape widths retain Unicode bytes', () async {
    await expectSpans(r'\x41\x{00e9}\u0062\u{1f409}\U00004E2D', '排 Aéb🐉中 X', [
      _span('Aéb🐉中', 4, 15),
    ]);
  });

  test('directional word boundaries work in Unicode and ASCII', () async {
    await expectSpans(r'\b{start}(?:élan|汉字)\b{end}', '🙂élan 汉字_ 汉字 élan9', [
      _span('élan', 4, 9),
      _span('汉字', 18, 24),
    ]);
    await expectSpans(
      r'\b{start-half}élan|élan\b{end-half}',
      ' élan élan9 7élan ',
      [_span('élan', 1, 6), _span('élan', 7, 12), _span('élan', 15, 20)],
    );
    await expectSpans(r'(?-u:\b{start}[a-z]+\b{end})', '文本abc无 xyz élan', [
      _span('abc', 6, 9),
      _span('xyz', 13, 16),
      _span('lan', 19, 22),
    ]);
  });

  test('default grep never turns a lowercase pattern into smartcase', () async {
    await expectSpans('needle', 'needle Needle NEEDLE ㄱneedle', [
      _span('needle', 0, 6),
      _span('needle', 24, 30),
    ]);
    await expectSpans('Needle', 'needle Needle NEEDLE', [
      _span('needle', 0, 6),
      _span('Needle', 7, 13),
      _span('NEEDLE', 14, 20),
    ], caseSensitive: false);
    await expectSpans(r'(?i:kelvin)', 'Kelvin Kelvin KELVIN', [
      _span('Kelvin', 0, 6),
      _span('Kelvin', 7, 15),
      _span('KELVIN', 16, 22),
    ]);
    await expectSpans(r'\p{Han}', r'前 \p{Han}', [
      _span(r'\p{Han}', 4, 11),
    ], literal: true);
  });

  test('disabled Unicode mode can address raw and split UTF-8 bytes', () async {
    await fixture.writeAsBytes([0x78, 0xff, 0x79, 0x0a]);
    const raw = r'(?-u:\xFF)';
    final rawResult = _hits(await grep(raw), raw).single;
    expect(rawResult['text'], 'x�y\n');
    expect(rawResult['submatches'], [_span('�', 1, 2)]);

    const bytes = r'(?-u:.)';
    await expectSpans(bytes, 'é', [_span('�', 0, 1), _span('�', 1, 2)]);

    await expectSpans(r'(?-u:\xC3\xA9)\p{Greek}', 'éα!', [_span('éα', 0, 4)]);
    await expectSpans(r'\p{Greek}|(?-u:\xA9)', 'éα!', [
      _span('�', 1, 2),
      _span('α', 2, 4),
    ]);
    // A slower Unicode branch must keep its priority across two byte steps.
    await expectSpans(r'\p{Greek}|(?-u:.)', 'α', [_span('α', 0, 2)]);
    await expectSpans(r'(?-u:.)|\p{Greek}', 'α', [
      _span('�', 0, 1),
      _span('�', 1, 2),
    ]);
    // Unicode look assertions must not treat a partial scalar as non-word.
    await expectSpans(r'(?-u:.)\B', 'éα!', [
      _span('�', 1, 2),
      _span('!', 4, 5),
    ]);
    await expectSpans(r'(?-u:.)\b{start-half}', 'éα!', [_span('!', 4, 5)]);
    await expectSpans(r'(?-u:.)\b{end-half}', 'éα!', [
      _span('�', 3, 4),
      _span('!', 4, 5),
    ]);
  });

  test(
    'illegal Rust and line grep forms fail before opening the file',
    () async {
      await fixture.writeAsString('abc\n');
      for (final pattern in [
        r'\p{No_Such_Property}',
        // These UCD names do not have an exposed set in regex-syntax 0.8.12.
        r'\p{Unknown}',
        r'\p{sc=Unknown}',
        r'\p{scx=Unknown}',
        r'\p{gcb=Other}',
        r'\p{wb=Other}',
        r'\p{sb=Other}',
        r'\p{gc=Cs}',
        r'\x{110000}',
        r'\uD800',
        r'\b{foo}',
        r'[z-a]',
        r'(a)\1',
        r'(?<=a)b',
        r'\n',
        r'\x{0}',
        r'(?x)^a# unclosed generated group',
      ]) {
        final result = await grep(
          pattern,
          access: (_) => fail('Invalid pattern inspected the path: $pattern'),
        );
        expect(result.output, isNull, reason: pattern);
        expect(result.error?['type'], 'tool.execution', reason: pattern);
        expect(
          result.error?['message'],
          contains('Invalid regex pattern'),
          reason: pattern,
        );
      }
    },
  );

  test(
    'seeded tagged corpus checks line/byte coords without an executable oracle',
    () async {
      final rng = Random(0x53544152);
      final expected = <_Json>[];
      final text = StringBuffer();
      const pattern = r'\b[[:alpha:]&&[a-z]]{2}[0-9]{1,2}\b';
      var offset = 0;
      for (var line = 1; line <= 48; line++) {
        final raw = StringBuffer();
        final spans = <_Json>[];
        var byte = 0;
        void append(String token, {bool matched = false}) {
          final end = byte + utf8.encode(token).length;
          if (matched) spans.add(_span(token, byte, end));
          raw.write(token);
          byte = end;
        }

        append('第🐉│ ');
        for (var i = 0, size = rng.nextInt(8) + 1; i < size; i++) {
          final token = 'ab${rng.nextInt(100)}';
          switch (rng.nextInt(5)) {
            case 0:
              append(token, matched: true);
            case 1:
              append('_$token');
            case 2:
              append('$token漢');
            case 3:
              append('AB${rng.nextInt(100)}');
            case 4:
              append('ab١٢');
          }
          append(' │ ');
        }
        append('\n');
        if (spans.isNotEmpty) {
          expected.add({
            'entry': {'path': 'fixture.txt', 'type': 'file'},
            'line': line,
            'offset': offset,
            'text': raw.toString(),
            'submatches': spans,
          });
        }
        text.write(raw);
        offset += byte;
      }
      expect(expected.length, greaterThan(20));
      await fixture.writeAsString(text.toString());
      expect(_hits(await grep(pattern), pattern), expected);
    },
  );
}
