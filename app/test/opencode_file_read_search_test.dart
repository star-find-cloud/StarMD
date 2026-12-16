import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/opencode_file_read.dart';
import 'package:starmd/ai/file_tools/opencode_file_search.dart';
import 'package:starmd/ai/session/session_runner.dart';

typedef _Map = Map<String, Object?>;

_Map _page(SessionLocalToolResult result) {
  expect(result.error, isNull);
  return result.output!.value! as _Map;
}

List<_Map> _hits(SessionLocalToolResult result) {
  expect(result.error, isNull);
  return (result.output!.value! as List).cast<_Map>();
}

String _text(SessionLocalToolResult result) =>
    result.content.single['text']! as String;

Set<Object?> _paths(List<_Map> matches) =>
    matches.map((match) => (match['entry']! as _Map)['path']).toSet();

void main() {
  late Directory root;
  String path(String name) => p.joinAll([root.path, ...name.split('/')]);

  setUp(
    () async => root = await Directory.systemTemp.createTemp('host-tools-'),
  );
  tearDown(() async => root.delete(recursive: true));

  Future<File> put(String name, String value) async {
    final file = File(path(name));
    await file.parent.create(recursive: true);
    return file.writeAsString(value);
  }

  Future<SessionLocalToolResult> read(
    String name, {
    int? offset,
    int? limit,
    FutureOr<bool> Function(String)? access,
    void Function()? check,
  }) => readOpenCodeFile(
    absolutePath: path(name),
    resource: name,
    canAccess: access ?? (_) => true,
    offset: offset,
    limit: limit,
    check: check,
  );

  Future<SessionLocalToolResult> glob(
    String pattern, {
    String target = '',
    int? limit,
    bool hidden = false,
    FutureOr<bool> Function(String)? access,
    FutureOr<bool> Function(String)? ancestorIgnore,
    FutureOr<bool> Function(String)? ancestorGit,
    void Function()? check,
  }) => globOpenCodeFiles(
    absolutePath: path(target),
    workspaceRoot: root.path,
    pattern: pattern,
    limit: limit,
    hidden: hidden,
    canAccess: access ?? (_) => true,
    canReadAncestorIgnore: ancestorIgnore,
    canInspectAncestorGitFolder: ancestorGit,
    check: check,
  );

  Future<SessionLocalToolResult> grep(
    String pattern, {
    String target = '',
    String? include,
    int? limit,
    bool literal = false,
    bool caseSensitive = true,
    FutureOr<bool> Function(String)? access,
    FutureOr<bool> Function(String)? ancestorIgnore,
    FutureOr<bool> Function(String)? ancestorGit,
  }) => grepOpenCodeFiles(
    absolutePath: path(target),
    workspaceRoot: root.path,
    pattern: pattern,
    include: include,
    limit: limit,
    literal: literal,
    caseSensitive: caseSensitive,
    canAccess: access ?? (_) => true,
    canReadAncestorIgnore: ancestorIgnore,
    canInspectAncestorGitFolder: ancestorGit,
  );

  // read-filesystem.ts: whole-file content differs from normalized page lines.
  test(
    'read preserves whole-file newlines and paginates CRLF and blank lines',
    () async {
      await put('doc.md', '\uFEFFa\r\nb\n\r\n');
      final whole = await read('doc.md');
      expect(_page(whole), {
        'type': 'text',
        'offset': 1,
        'content': 'a\r\nb\n\r\n',
      });
      expect(_text(whole), endsWith('1: a\r\n2: b\n3: \r'));
      expect(_page(await read('doc.md', offset: 0, limit: 1)), {
        'type': 'text',
        'offset': 1,
        'content': 'a',
        'next': 2,
      });
      final blank = await read('doc.md', offset: -1);
      expect(_page(blank), {'type': 'text', 'offset': 3, 'content': ''});
      expect(_text(blank), endsWith('3: '));

      final tail = await read('doc.md', offset: 900, limit: 2);
      expect(_page(tail), {'type': 'text', 'offset': 2, 'content': 'b\n'});
      expect(
        _text(tail),
        contains('offset 900 is past the end; the file has 3 lines'),
      );
    },
  );

  test('read has separate 2000-line and UTF-8 byte boundaries', () async {
    await put('many.md', List.filled(2001, 'n').join('\n'));
    final lines = await read('many.md', limit: 5000);
    expect(_page(lines)['next'], 2001);
    expect((_page(lines)['content']! as String).split('\n'), hasLength(2000));
    expect(lines.metadata, {'truncated': true});

    final wide = List.filled(11000, '前').join();
    await put('wide.md', '$wide\n$wide\ntail');
    final page = await read('wide.md');
    expect(_page(page), {
      'type': 'text',
      'offset': 1,
      'content': wide,
      'next': 2,
    });
    expect(_page(await read('wide.md', offset: 2)), {
      'type': 'text',
      'offset': 2,
      'content': '$wide\ntail',
    });
  });

  test(
    'read previews oversized lines without splitting a pair and resumes',
    () async {
      final line =
          '${List.filled(1999, 'a').join()}${List.filled(80000, '🐉').join()}';
      await put('big.md', '$line\ntail 1\r\ntail 2');
      final head = await read('big.md');
      expect(_page(head), {
        'type': 'text',
        'offset': 1,
        'content': '',
        'next': 2,
      });
      final rendered = _text(head).split('\n');
      expect(rendered[1], contains('only its first 2,000 characters'));
      expect(rendered[2], List.filled(1999, 'a').join());
      expect(_page(await read('big.md', offset: -2)), {
        'type': 'text',
        'offset': 2,
        'content': 'tail 1\ntail 2',
      });
      expect(_page(await read('big.md', offset: 100)), {
        'type': 'text',
        'offset': 2,
        'content': 'tail 1\ntail 2',
      });
    },
  );

  test(
    'read does not scan an unbounded next line once a page is full',
    () async {
      final remainder = List.filled(2 * 1024 * 1024, 'x').join();
      await put('long-next.md', 'first\n$remainder');
      var checks = 0;
      final page = await read('long-next.md', limit: 1, check: () => checks++);
      expect(_page(page), {
        'type': 'text',
        'offset': 1,
        'content': 'first',
        'next': 2,
      });
      expect(checks, lessThan(12));
    },
  );

  test(
    'read sorts and pages visible directory entries, handles bad targets',
    () async {
      await put('dir/zFolder/inside.txt', 'inside');
      await put('dir/AFolder/inside.txt', 'inside');
      await put('dir/b.md', 'b');
      await put('dir/A.txt', 'a');
      await put('dir/private.txt', 'sensitive');
      final inspected = <String>[];
      final folder = await read(
        'dir',
        limit: 3,
        access: (target) async {
          inspected.add(p.basename(target));
          return !target.endsWith('private.txt');
        },
      );
      expect(inspected, containsAll(['dir', 'private.txt', 'b.md']));
      expect(_page(folder), {
        'type': 'directory',
        'entries': ['AFolder${p.separator}', 'zFolder${p.separator}', 'A.txt'],
        'next': 4,
      });
      expect(_text(folder), isNot(contains('private')));
      expect(
        (await read('dir', offset: -1)).error?['message'],
        contains('negative offset only works for files'),
      );
      expect(
        (await read('dir', limit: 0)).error?['message'],
        'Limit must be a positive integer',
      );
      expect(
        (await read('absent')).error?['message'],
        contains('File not found'),
      );
      expect(
        (await read('absent', access: (_) => false)).error?['type'],
        'permission.rejected',
      );
      await File(path('binary')).writeAsBytes([65, 0, 66]);
      expect(
        (await read('binary')).error?['message'],
        contains('Cannot read binary'),
      );
      await File(path('scan')).writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10]);
      expect(
        (await read('scan')).error?['message'],
        contains('Media read is not available'),
      );
    },
  );

  // tool-search.test.ts: 78–176 glob file paths, order/cap, no missing-path lie.
  test(
    'glob covers braces and rooted/recursive paths, omits hidden by default',
    () async {
      await put('x.md', '');
      await put('.hidden.md', '');
      await put('src/a.md', '');
      await put('src/deep/b.txt', '');
      await put('not-src/src/deep/c.md', '');
      await put('src/b.json', '');
      final braces = await glob('src/**/*.{md,txt}');
      expect(
        _hits(braces).map((hit) => hit['path']),
        unorderedEquals(['src/a.md', 'src/deep/b.txt']),
      );
      expect(_text(braces), contains(path('src/a.md')));
      expect(
        _hits(await glob('**/*.md')).map((hit) => hit['path']),
        unorderedEquals(['x.md', 'src/a.md', 'not-src/src/deep/c.md']),
      );
      expect(
        _hits(await glob('**/*.md', hidden: true)).map((hit) => hit['path']),
        contains('.hidden.md'),
      );
      expect(
        _hits(await glob('**/*.txt', target: 'src')).single['path'],
        'src/deep/b.txt',
      );
      expect(_text(await glob('absent*')), 'No files found');
      expect((await glob('[abc')).error?['message'], contains('Invalid glob'));
      expect(
        (await glob('*', target: 'x.md')).error?['message'],
        contains('not a directory'),
      );
      expect(
        (await glob('*', target: 'missing')).error?['message'],
        contains('does not exist'),
      );
    },
  );

  test('glob reads a sentinel for default and custom truncation', () async {
    for (var i = 0; i < 101; i++) {
      await put('item$i.md', '');
    }
    final defaults = await glob('*.md');
    expect(_hits(defaults), hasLength(100));
    expect(defaults.metadata, {'count': 100, 'truncated': true});
    expect(_text(defaults), contains('showing first 100 results'));
    final custom = await glob('*.md', limit: 3);
    expect(
      _hits(custom).map((hit) => hit['path']),
      orderedEquals(_hits(defaults).take(3).map((hit) => hit['path'])),
    );
    expect(custom.metadata, {'count': 3, 'truncated': true});
  });

  // ripgrep.ts: RawMatch to durable output retains UTF-8 coordinates.
  test('grep returns per-line byte coordinates, case, fixed text and explicit files', () async {
    final file = '前X Need.le and need.LE\n';
    await put('src/utf8.txt', '\uFEFFfirst Need.le\r\n$file');
    await put('.hidden.md', 'need.LE\n');
    await put('ignore.json', 'Need.le');
    final result = await grep(
      'need.le',
      include: '*.{md,txt}',
      literal: true,
      caseSensitive: false,
    );
    expect(_paths(_hits(result)), {'src/utf8.txt', '.hidden.md'});
    final matches = _hits(result)
        .where((match) => (match['entry']! as _Map)['path'] == 'src/utf8.txt')
        .toList();
    expect(matches.first['offset'], 0);
    expect(matches.first['text'], 'first Need.le\r\n');
    final second = matches.last;
    expect(second['line'], 2);
    expect(second['offset'], utf8.encode('first Need.le\r\n').length);
    expect(second['text'], file);
    final start = utf8.encode('前X ').length;
    expect(second['submatches'], [
      {'text': 'Need.le', 'start': start, 'end': start + 7},
      {'text': 'need.LE', 'start': start + 12, 'end': start + 19},
    ]);

    final explicit = await grep(
      'Need.le',
      target: 'src/utf8.txt',
      include: '*.md',
      literal: true,
      limit: 1,
    );
    expect(_hits(explicit), hasLength(1));
    expect(explicit.metadata, {'matches': 1, 'truncated': true});
    expect(_text(explicit), contains('showing first 1 results'));
    expect(_text(await grep('missing')), 'No matches found');
    expect(
      (await grep('text', include: '[x')).error?['message'],
      contains('Invalid glob in include'),
    );
  });

  test(
    'glob may be empty but grep rejects an empty query before I/O',
    () async {
      await put('positions.txt', '前\n');
      expect(_hits(await glob('')).single['path'], 'positions.txt');
      final rejected = await grep(
        '',
        access: (_) => fail('empty grep must not inspect a path'),
      );
      expect(rejected.error?['message'], contains('empty'));
    },
  );

  test(
    'Rust-compatible search uses line anchors and Unicode digit/space classes',
    () async {
      await put(
        'more/pattern.txt',
        'alpha 12\nalpha\t١٢\nalpha 20\nalpha 8\r\nalpha 7𐒠\nxalpha 10\n',
      );
      final result = await grep(r'^alpha\s+\d+$');
      final hits = _hits(result);
      expect(hits.map((e) => e['line']), [1, 2, 3, 5]);
      expect(hits.map((e) => e['offset']), [0, 9, 20, 39]);
      expect(
        hits
            .expand((e) => (e['submatches']! as List).cast<_Map>())
            .map((e) => e['end']),
        [8, 10, 9, 11],
      );
    },
  );

  test(
    'Rust invalid syntax remains a tool error, not another regex dialect',
    () async {
      await put('patterns.txt', 'ALPHA 10 and beta 42\nother 123\n');
      final result = await grep(r'\b(?i:al(pha)|beta)\s+\d{2}\b');
      expect(_hits(result).single['submatches'], [
        {'text': 'ALPHA 10', 'start': 0, 'end': 8},
        {'text': 'beta 42', 'start': 13, 'end': 20},
      ]);
      for (final invalid in [
        r'(?<=ALPHA)\s+',
        r'(a)\1',
        r'\d{2,1}',
        r'[',
        r'\q',
      ]) {
        expect(
          (await grep(invalid)).error?['message'],
          contains('Invalid regex pattern'),
          reason: invalid,
        );
      }
    },
  );

  test(
    'Rust native named groups validate names but expose only full matches',
    () async {
      await put('test.txt', 'alpha β10\n');
      final hit = _hits(await grep(r'(?P<label>alpha) (?<數字>β\d+)')).single;
      expect(hit['submatches'], [
        {'text': 'alpha β10', 'start': 0, 'end': 10},
      ]);
      for (final invalid in [
        r'(?P<a>alpha)(?<a>beta)',
        r'(?<1name>alpha)',
        r'(?i-i:alpha)',
        r'(?i-:alpha)',
      ]) {
        expect(
          (await grep(invalid)).error?['message'],
          contains('Invalid regex pattern'),
          reason: invalid,
        );
      }
    },
  );

  test(
    'grep continues through mixed bytes and uses raw byte coordinates',
    () async {
      await File(path('malformed.txt')).writeAsBytes([
        0xff,
        ...utf8.encode('前xx needle'),
        0xfe,
        ...utf8.encode(' and needle\nbad'),
        0xfe,
        ...utf8.encode(' skip\nneedle\n'),
      ]);
      await put('normal.txt', 'needle\n');
      final all = _hits(await grep('needle'));
      expect(_paths(all), {'malformed.txt', 'normal.txt'});
      final mixed = all
          .where((e) => (e['entry']! as _Map)['path'] == 'malformed.txt')
          .toList();
      expect(mixed.map((e) => e['offset']), [0, 36]);
      expect(mixed.first['text'], '�前xx needle� and needle\n');
      expect(mixed.first['submatches'], [
        {'text': 'needle', 'start': 7, 'end': 13},
        {'text': 'needle', 'start': 19, 'end': 25},
      ]);
    },
  );

  test(
    'UTF-16 BOM files are searched with transcoded UTF-8 coordinates',
    () async {
      const before = '前 intro\r\n';
      const content = '${before}alpha 42𐒠\nfollowing\n';
      for (final little in [true, false]) {
        final name = little ? 'le.txt' : 'be.txt';
        await File(path(name)).writeAsBytes([
          if (little) ...[0xff, 0xfe] else ...[0xfe, 0xff],
          for (final unit in content.codeUnits)
            if (little) ...[
              unit & 255,
              unit >> 8,
            ] else ...[
              unit >> 8,
              unit & 255,
            ],
        ]);
      }
      final result = _hits(await grep(r'^alpha\s+\d+$'));
      expect(_paths(result), {'le.txt', 'be.txt'});
      for (final match in result) {
        expect(match['line'], 2);
        expect(match['offset'], utf8.encode(before).length);
        expect(match['text'], 'alpha 42𐒠\n');
        expect(match['submatches'], [
          {'text': 'alpha 42𐒠', 'start': 0, 'end': 12},
        ]);
      }
      final explicit = _hits(await grep(r'^alpha\s+\d+$', target: 'le.txt'));
      expect(explicit, [
        result.singleWhere(
          (match) => (match['entry']! as _Map)['path'] == 'le.txt',
        ),
      ]);
    },
  );

  test(
    'explicit binary can match raw NUL lines while the directory skips it',
    () async {
      await File(path('raw.bin'))
          .writeAsBytes([97, 0, ...utf8.encode('needle\n')]);
      await put('plain.txt', 'needle\n');
      final explicit = _hits(await grep('needle', target: 'raw.bin')).single;
      expect(explicit['text'], 'a\u0000needle\n');
      expect(explicit['submatches'], [
        {'text': 'needle', 'start': 2, 'end': 8},
      ]);
      expect(_paths(_hits(await grep('needle'))), {'plain.txt'});
    },
  );

  test('a malformed ignore rule does not hide valid subsequent rules or abort search', () async {
    await put('.ignore', '[unclosed\n*.skip\n');
    await put('ignored.skip', 'needle');
    await put('indexed.txt', 'needle');
    expect(_paths(_hits(await grep('needle'))), {'indexed.txt'});
  });

  test(
    'directory grep keeps rows emitted before a late binary chunk',
    () async {
      final bytes = <int>[
        ...utf8.encode('needle\n'),
        for (var i = 0; i < 90000; i++) ...[120, 10],
        ...utf8.encode('near needle\u0000\nneedle\n'),
      ];
      await File(path('late-nul.txt')).writeAsBytes(bytes);
      final directory = _hits(await grep('needle'));
      expect(directory.map((hit) => (hit['line'], hit['offset'])), [(1, 0)]);
      final explicit = _hits(await grep('needle', target: 'late-nul.txt'));
      expect(explicit.map((hit) => (hit['line'], hit['offset'])), [
        (1, 0),
        (90002, 180007),
        (90003, 180020),
      ]);
    },
  );

  test('ignore files parse valid rules across BOM and damaged lines', () async {
    await File(path('.ignore')).writeAsBytes([
      ...utf8.encode('\uFEFFfirst.md\n'),
      0xff,
      10,
      ...utf8.encode('last.md\r\n\uFEFFbom.md\n[unclosed.md\n'),
    ]);
    for (final name in [
      'first.md',
      'last.md',
      'bom.md',
      '\uFEFFbom.md',
      '[unclosed.md',
    ]) {
      await put(name, 'needle');
    }
    expect(_paths(_hits(await grep('needle'))), {'bom.md'});
    expect(_hits(await glob('')).map((entry) => entry['path']), ['bom.md']);
  });

  test(
    'grep accepts large counted repetitions within the compiled size budget',
    () async {
      final run = List.filled(1300, 'a').join();
      await put('repeat.txt', '$run!\n');
      final hit = _hits(await grep(r'^a{1300}!$')).single;
      expect((hit['submatches']! as List).single, {
        'text': '$run!',
        'start': 0,
        'end': 1301,
      });
    },
  );

  test(
    'never expands repeated empty native regex atoms into busy work',
    () async {
      await put('empty-prefix.txt', 'alpha\n');
      final zeroWidth = _hits(
        await grep(r'(?:(?:a{0}){1000000}){1000000}alpha'),
      );
      expect(zeroWidth.single['submatches'], [
        {'text': 'alpha', 'start': 0, 'end': 5},
      ]);
    },
  );

  test('nullable repeats retain leftmost branch priority', () async {
    await put('ordered.txt', 'aaaa\n');
    for (final repeat in ['+', '*', '{1,4}', '{2,}']) {
      final match = _hits(
        await grep(
          r'^(?:\b{start-half}|(?u:.))'
          '$repeat'
          'a',
        ),
      ).single;
      expect(match['submatches'], [
        {'text': 'a', 'start': 0, 'end': 1},
      ], reason: repeat);
    }
  });

  test('CRLF mode and absolute anchors preserve upstream row and span distinctions', () async {
    await put('anchors.txt', 'a\rb\r\nword\nword');
    Future<List<List<Object?>>> grepSpans(String expression) async => [
      for (final hit in _hits(await grep(expression, target: 'anchors.txt')))
        [
          hit['line'],
          [
            for (final span in (hit['submatches']! as List).cast<_Map>())
              (span['start'], span['end']),
          ],
        ],
    ];

    expect(await grepSpans(r'(?R)^.*$'), [
      [
        1,
        [(0, 1), (2, 3), (4, 4)],
      ],
      [
        2,
        [(0, 4)],
      ],
      [
        3,
        [(0, 4)],
      ],
    ]);
    expect(await grepSpans(r'\Aword\z'), [
      [2, []],
      [3, []],
    ]);
    expect(await grepSpans(r'(?-m)^word$'), await grepSpans(r'\Aword\z'));
    expect(await grepSpans(r'\z'), [
      [
        1,
        [(4, 4)],
      ],
      [
        2,
        [(4, 4)],
      ],
      [3, []],
    ]);
    expect(await grepSpans(r'[a\n]'), [
      [
        1,
        [(0, 1)],
      ],
    ]);
    expect(await grepSpans(r'[^\n]'), [
      for (var line = 1; line <= 3; line++)
        [
          line,
          [(0, 1), (1, 2), (2, 3), (3, 4)],
        ],
    ]);
  });

  test(
    'grep preserves leftmost alternation, greed, lazy repeats and byte classes',
    () async {
      await put('groups.txt', 'abab ab π 12\n');
      final first = _hits(await grep(r'(?:ab|abab)')).single;
      expect((first['submatches']! as List).map((e) => (e as _Map)['text']), [
        'ab',
        'ab',
        'ab',
      ]);
      final greedy = _hits(await grep(r'(?:ab){1,2}')).single;
      expect((greedy['submatches']! as List).map((e) => (e as _Map)['text']), [
        'abab',
        'ab',
      ]);
      final lazy = _hits(await grep(r'(?:ab){1,2}?')).single;
      expect((lazy['submatches']! as List).map((e) => (e as _Map)['text']), [
        'ab',
        'ab',
        'ab',
      ]);
      final alpha = _hits(await grep(r'\p{Greek} [1-3]{2}')).single;
      expect((alpha['submatches']! as List).single, {
        'text': 'π 12',
        'start': 8,
        'end': 13,
      });
      expect(_hits(await grep(r'(?-u:\xFF)')), isEmpty);
    },
  );

  test(
    'Unicode regex never consumes damaged bytes as a replacement rune',
    () async {
      await File(
        path('malformed.txt'),
      ).writeAsBytes([...utf8.encode('x'), 0xff, ...utf8.encode('alpha 42\n')]);
      final hit = _hits(await grep(r'alpha\s+\d+$')).single;
      expect((hit['submatches']! as List).single, {
        'text': 'alpha 42',
        'start': 2,
        'end': 10,
      });
      expect(_hits(await grep(r'^x.alpha')), isEmpty);
      expect(_hits(await grep('�', literal: true)), isEmpty);
      final dot = _hits(await grep(r'.')).single;
      expect((dot['submatches']! as List).map((e) => (e as _Map)['start']), [
        0,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
        9,
      ]);
    },
  );

  test(
    'ordinary folders honor .ignore and .rgignore, not .gitignore',
    () async {
      await put('.gitignore', 'notes.md\n');
      await put('.ignore', 'general.txt\n');
      await put('.rgignore', 'rg-only.txt\n');
      await put('notes.md', 'needle');
      await put('general.txt', 'needle');
      await put('rg-only.txt', 'needle');
      await put('ordinary.md', 'needle');
      expect(_paths(_hits(await grep('needle'))), {'notes.md', 'ordinary.md'});
      expect(
        _hits(await glob('!*.does-not-exist')).map((entry) => entry['path']),
        unorderedEquals(['notes.md', 'ordinary.md']),
      );
    },
  );

  test(
    'a nested Git marker resets outer Git rules but not ordinary ignore rules',
    () async {
      await put('.git/HEAD', 'ref: refs/heads/main\n');
      await Directory(path('.git/objects')).create();
      await Directory(path('.git/refs')).create();
      await put('.gitignore', 'outer-only.md\npruned/\n');
      await put('.ignore', 'ordinary-skip.md\n');
      await put('outside/outer-only.md', 'needle');
      await put('inside/.git/HEAD', 'ref: refs/heads/main\n');
      await Directory(path('inside/.git/objects')).create();
      await Directory(path('inside/.git/refs')).create();
      await put('inside/.gitignore', 'inner-only.md\n');
      await put('inside/outer-only.md', 'needle');
      await put('inside/ordinary-skip.md', 'needle');
      await put('inside/inner-only.md', 'needle');
      await put('pruned/.git/HEAD', 'ref: refs/heads/main\n');
      await put('pruned/outer-only.md', 'needle');

      expect(_paths(_hits(await grep('needle'))), {'inside/outer-only.md'});
      expect(
        _paths(
          _hits(
            await grep('needle', target: 'inside', ancestorIgnore: (_) => true),
          ),
        ),
        {'inside/outer-only.md'},
      );
      expect(
        _paths(
          _hits(
            await grep('needle', target: 'pruned', ancestorIgnore: (_) => true),
          ),
        ),
        {'pruned/outer-only.md'},
      );
    },
  );

  test(
    'a linked-worktree .git file activates rules without following its gitdir',
    () async {
      final outside = await Directory.systemTemp.createTemp('gitdir-oracle-');
      addTearDown(() => outside.delete(recursive: true));
      await File(p.join(outside.path, 'HEAD'))
          .writeAsString('ref: refs/heads/main\n');
      await Directory(p.join(outside.path, 'objects')).create();
      await Directory(p.join(outside.path, 'refs')).create();
      await put('.gitignore', 'outer.md\n');
      final gitdir = outside.path;
      await put('linked/.git', 'gitdir: $gitdir\n');
      await put('linked/.gitignore', 'worktree.md\n');
      await put('linked/outer.md', 'needle');
      await put('linked/worktree.md', 'needle');
      await put('linked/visible.md', 'needle');

      final candidates = <String>{};
      final result = await grep(
        'needle',
        target: 'linked',
        ancestorIgnore: (candidate) {
          candidates.add(candidate);
          return true;
        },
      );
      expect(_paths(_hits(result)), {'linked/outer.md', 'linked/visible.md'});
      expect(
        candidates.every((candidate) => p.isWithin(root.path, candidate)),
        isTrue,
      );
      expect(candidates, isNot(contains(path('.git'))));
    },
  );

  test(
    'nested searches use only authorized in-workspace ancestor ignore rules',
    () async {
      await put('.git/HEAD', 'ref: refs/heads/main\n');
      await put('.gitignore', '*.hidden\n');
      await put('nested/.ignore', '!keep.hidden\n*.other\n');
      await put('nested/src/secret.hidden', 'needle');
      await put('nested/src/keep.hidden', 'needle');
      await put('nested/src/visible.txt', 'needle');
      await put('nested/src/second.other', 'needle');
      final candidates = <String>{};
      bool onlyRoot(String absolute) {
        candidates.add(absolute);
        return p.equals(absolute, path('.gitignore'));
      }

      final rootOnly = await grep(
        'needle',
        target: 'nested/src',
        ancestorIgnore: onlyRoot,
        ancestorGit: (_) => true,
      );
      expect(_paths(_hits(rootOnly)), {
        'nested/src/visible.txt',
        'nested/src/second.other',
      });
      expect(
        candidates,
        containsAll([path('.gitignore'), path('nested/.ignore')]),
      );
      expect(
        candidates.every((absolute) => p.isWithin(root.path, absolute)),
        isTrue,
      );

      bool allowBoth(String absolute) =>
          p.equals(absolute, path('.gitignore')) ||
          p.equals(absolute, path('nested/.ignore'));
      expect(
        _paths(
          _hits(
            await grep(
              'needle',
              target: 'nested/src',
              ancestorIgnore: allowBoth,
              ancestorGit: (_) => true,
            ),
          ),
        ),
        {'nested/src/keep.hidden', 'nested/src/visible.txt'},
      );
      expect(_paths(_hits(await grep('needle', target: 'nested/src'))), {
        'nested/src/secret.hidden',
        'nested/src/keep.hidden',
        'nested/src/second.other',
        'nested/src/visible.txt',
      });
      final onlyNegatedGlob = await glob(
        '!*.nothing',
        target: 'nested/src',
        ancestorIgnore: allowBoth,
        ancestorGit: (_) => true,
      );
      expect(
        _hits(onlyNegatedGlob).map((e) => e['path']),
        unorderedEquals(['nested/src/keep.hidden', 'nested/src/visible.txt']),
      );
    },
  );

  for (final marker in ['none', 'gitdir file', 'directory']) {
    test(
      'keeps Git membership across denied ancestor metadata: $marker',
      () async {
        await put('.git/HEAD', 'ref: refs/heads/main\n');
        await put('.gitignore', 'outer.md\n');
        await put('.ignore', 'ordinary.md\n');
        await put('middle/.gitignore', 'denied.md\n');
        await put('middle/.ignore', 'also-denied.md\n');
        if (marker == 'gitdir file') {
          await put('middle/.git', 'gitdir: ../../not-in-the-workspace\n');
        } else if (marker == 'directory') {
          await put('middle/.git/HEAD', 'ref: refs/heads/main\n');
        }
        await put('middle/src/.gitignore', 'local.md\n');
        for (final name in [
          'outer.md',
          'ordinary.md',
          'denied.md',
          'also-denied.md',
          'local.md',
        ]) {
          await put('middle/src/$name', 'needle');
        }

        final probed = <String>{};
        bool probe(String directory) {
          probed.add(directory);
          return p.equals(directory, root.path);
        }

        final granted = <String>{};
        bool allowsRule(String candidate) {
          if (!p.equals(p.dirname(candidate), root.path)) return false;
          granted.add(candidate);
          return true;
        }

        final matches = await grep(
          'needle',
          target: 'middle/src',
          ancestorIgnore: allowsRule,
          ancestorGit: probe,
        );
        final paths = await glob(
          '!*.nothing',
          target: 'middle/src',
          ancestorIgnore: allowsRule,
          ancestorGit: probe,
        );
        final expected = {
          'middle/src/outer.md',
          'middle/src/denied.md',
          'middle/src/also-denied.md',
        };
        expect(
          {
            'grep': _paths(_hits(matches)),
            'glob': _hits(paths).map((entry) => entry['path']).toSet(),
          },
          {'grep': expected, 'glob': expected},
        );
        expect(probed, {root.path, path('middle')});
        expect(granted, {
          path('.gitignore'),
          path('.ignore'),
          path('.rgignore'),
        });
      },
    );
  }

  test(
    'an unreadable ancestor marker cannot establish unknown Git membership',
    () async {
      await put('middle/.git', 'gitdir: ../../not-in-the-workspace\n');
      await put('middle/src/.gitignore', 'local.md\n');
      await put('middle/src/local.md', 'needle');

      final matches = await grep(
        'needle',
        target: 'middle/src',
        ancestorIgnore: (_) => false,
        ancestorGit: (directory) => p.equals(directory, root.path),
      );
      final paths = await glob(
        '!*.nothing',
        target: 'middle/src',
        ancestorIgnore: (_) => false,
        ancestorGit: (directory) => p.equals(directory, root.path),
      );
      expect(_paths(_hits(matches)), {'middle/src/local.md'});
      expect(_hits(paths).map((entry) => entry['path']), [
        'middle/src/local.md',
      ]);
    },
  );

  test('ancestor Git metadata must be independently approved', () async {
    await put('.git/HEAD', 'ref: refs/heads/main\n');
    await put('.gitignore', 'outer.md\n');
    await put('.ignore', 'ordinary.md\n');
    await put('middle/src/.gitignore', 'local.md\n');
    for (final name in ['outer.md', 'ordinary.md', 'local.md']) {
      await put('middle/src/$name', 'needle');
    }

    final probes = <String>{};
    final result = await grep(
      'needle',
      target: 'middle/src',
      ancestorIgnore: (_) => true,
      ancestorGit: (folder) {
        probes.add(folder);
        return p.equals(folder, root.path);
      },
    );
    expect(probes, {root.path, path('middle')});
    expect(_paths(_hits(result)), {'middle/src/outer.md'});

    final approved = await grep(
      'needle',
      target: 'middle/src',
      ancestorIgnore: (_) => true,
      ancestorGit: (_) => true,
    );
    expect(_paths(_hits(approved)), isEmpty);

    final noParentRules = await grep(
      'needle',
      target: 'middle/src',
      ancestorIgnore: (_) => false,
      ancestorGit: (_) => true,
    );
    expect(_paths(_hits(noParentRules)), {
      'middle/src/outer.md',
      'middle/src/ordinary.md',
    });
  });

  test(
    'a symlink cannot activate Git ignores in a searched ordinary folder',
    () async {
      final outside = await Directory.systemTemp.createTemp(
        'outside-git-marker-',
      );
      addTearDown(() => outside.delete(recursive: true));
      await Link(path('.git')).create(outside.path);
      await put('.gitignore', 'notes.md\n');
      await put('notes.md', 'needle');
      expect(_paths(_hits(await grep('needle'))), {'notes.md'});
    },
    skip: Platform.isWindows
        ? 'Creating symlinks may require developer mode or elevated privileges.'
        : false,
  );

  test(
    'grep previews around the match and caps submatches/model bytes',
    () async {
      final before = List.filled(3000, '前').join();
      final repeats = List.filled(110, ' needle').join();
      await put('count.txt', '$before$repeats\n');
      final found = await grep('needle', target: 'count.txt');
      final hit = _hits(found).single;
      final preview = hit['text']! as String;
      final matches = hit['submatches']! as List;
      expect(preview, startsWith('...'));
      expect(preview, contains('needle'));
      expect(matches, hasLength(100));
      expect((matches.first as _Map)['start'], utf8.encode(before).length + 1);
      expect(_text(found), contains('100+ matches, showing the first'));

      final many = List.filled(
        30,
        '${List.filled(999, '前').join()}needle\n',
      ).join();
      await put('budget.txt', many);
      final bounded = await grep('needle', target: 'budget.txt');
      expect(_hits(bounded), hasLength(30));
      expect(bounded.metadata, {'matches': 30, 'truncated': true});
      expect(utf8.encode(_text(bounded)).length, lessThanOrEqualTo(50 * 1024));
    },
  );

  test('search local ignore overrides cannot override hard scope', () async {
    await put('.gitignore', '*.md\nskip/\n');
    await put('.git/object.txt', 'needle');
    await put('ignored.md', 'needle');
    await put('skip/deep.txt', 'needle');
    await put('private/deep.txt', 'needle');
    await put('private.txt', 'needle');
    await put('show.txt', 'needle');
    final visited = <String>[];
    bool visible(String target) {
      final rel = p.split(p.relative(target, from: root.path)).join('/');
      visited.add(rel);
      return rel != 'private' && rel != 'private.txt';
    }

    final unrestricted = await grep('needle', access: visible);
    expect(_paths(_hits(unrestricted)), {'show.txt'});
    final narrowed = await grep('needle', include: '*', access: visible);
    expect(_paths(_hits(narrowed)), {
      'ignored.md',
      'skip/deep.txt',
      'show.txt',
    });
    expect(visited, isNot(contains('private/deep.txt')));

    expect(
      _hits(await glob('*', access: visible)).map((hit) => hit['path']),
      unorderedEquals(['ignored.md', 'skip/deep.txt', 'show.txt']),
    );
    final denied = await grep('needle', access: (_) => false);
    expect(denied.error?['type'], 'permission.rejected');
    final noIgnoreRead = await grep(
      'needle',
      access: (name) => !name.endsWith('.gitignore'),
    );
    expect(noIgnoreRead.error?['message'], contains('cannot read'));
  });

  test(
    'glob overrides distinguish matched directories from unmatched ones',
    () async {
      await put('.ignore', 'ignored/\nnested/a.md\n');
      await put('ignored/deep.md', 'needle');
      await put('nested/a.md', 'needle');
      await put('nested/deep.md', 'needle');
      await put('show.md', 'needle');
      Set<Object?> paths(SessionLocalToolResult result) =>
          _hits(result).map((entry) => entry['path']).toSet();

      expect(paths(await glob('*.md')), {
        'nested/a.md',
        'nested/deep.md',
        'show.md',
      });
      expect(paths(await glob('ignored')), isEmpty);
      expect(paths(await glob('ignored/**')), isEmpty);
      expect(paths(await glob('*')), contains('ignored/deep.md'));
      expect(paths(await glob('!nested/')), {'show.md'});
      expect(_paths(_hits(await grep('needle', include: '!nested/'))), {
        'show.md',
      });
    },
  );

  test(
    'POSIX path classes are ASCII in glob, grep include and ignores',
    () async {
      for (final name in ['A', 'g', 'e', '7', '!', '_', ' ', 'é', '中', '[']) {
        await put('$name.md', 'needle\n');
      }
      final names = <String, Set<String>>{
        'alnum': {'A', 'g', 'e', '7'},
        'alpha': {'A', 'g', 'e'},
        'blank': {' '},
        'cntrl': {},
        'digit': {'7'},
        'graph': {'A', 'g', 'e', '7', '!', '_', '['},
        'lower': {'g', 'e'},
        'print': {'A', 'g', 'e', '7', '!', '_', ' ', '['},
        'punct': {'!', '_', '['},
        'space': {' '},
        'upper': {'A'},
        'xdigit': {'A', 'e', '7'},
      };
      Set<Object?> listed(SessionLocalToolResult result) =>
          _hits(result).map((entry) => entry['path']).toSet();
      for (final item in names.entries) {
        final pattern = '[[:${item.key}:]].md';
        final expected = {for (final name in item.value) '$name.md'};
        expect(listed(await glob(pattern)), expected, reason: pattern);
        expect(
          _paths(_hits(await grep('needle', include: pattern))),
          expected,
          reason: pattern,
        );
      }
      expect(listed(await glob('[[:alpha:][:digit:]_].md')), {
        'A.md',
        'g.md',
        'e.md',
        '7.md',
        '_.md',
      });
      expect(listed(await glob('[^[:alnum:]].md')), {
        '!.md',
        '_.md',
        ' .md',
        '[.md',
      });
      expect(listed(await glob('[[:digit:]-A].md')), {'7.md', 'A.md'});
      expect(listed(await glob('[[:word:]].md')), {'[.md'});

      await put('.ignore', '[[:alpha:]].md\n');
      final remaining = {
        '7.md',
        '!.md',
        '_.md',
        ' .md',
        'é.md',
        '中.md',
        '[.md',
      };
      expect(listed(await glob('')), remaining);
      expect(_paths(_hits(await grep('needle'))), remaining);
    },
  );

  test('filename globs use globset byte and recursion semantics', () async {
    await put('one/a.md', '');
    await put('one/b.md', '');
    await put('one/deep/a.md', '');
    await put('one/中.md', '');
    await put('one/😀.md', '');
    await put('one/ab.md', '');
    await put('one/deep/ab.md', '');
    Set<Object?> paths(SessionLocalToolResult result) =>
        _hits(result).map((entry) => entry['path']).toSet();

    expect(paths(await glob('one/?.md')), {'one/a.md', 'one/b.md'});
    expect(paths(await glob('one/???.md')), {'one/中.md'});
    expect(paths(await glob('one/????.md')), {'one/😀.md'});
    expect(paths(await glob('one/a**.md')), {'one/a.md', 'one/ab.md'});
    expect(paths(await glob('one/{,a}b.md')), {'one/ab.md'});
    expect(paths(await glob('one/**/a.md')), {'one/a.md', 'one/deep/a.md'});
    expect(paths(await glob('one/**/**/a.md')), {'one/a.md', 'one/deep/a.md'});
    expect(paths(await glob('one/**/**')), paths(await glob('one/**')));
    expect(paths(await glob('# comment')), paths(await glob('')));
  });

  test(
    'an authorized .jj marker makes nested local Git ignores effective',
    () async {
      await put('.git/reference', '');
      await put('.gitignore', 'outer.md\n');
      await put('nested/.jj/repo', '');
      await put('nested/.gitignore', 'inside.md\n');
      await put('nested/inside.md', 'needle');
      await put('nested/outer.md', 'needle');
      expect(_paths(_hits(await grep('needle'))), {'nested/outer.md'});
      expect(_hits(await glob('')).map((entry) => entry['path']), [
        'nested/outer.md',
      ]);
    },
  );

  test(
    'search skips and read rejects symlinks, even when the scope allows their names',
    () async {
      final outside = await Directory.systemTemp.createTemp('host-links-');
      addTearDown(() => outside.delete(recursive: true));
      final external = await File(p.join(outside.path, 'outside.txt'))
          .writeAsString('needle');
      await put('show.txt', 'needle');
      await Link(path('file-link.txt')).create(external.path);
      await Link(path('dir-link')).create(outside.path);
      final visited = <String>[];
      bool visible(String target) {
        visited.add(p.basename(target));
        return true;
      }

      expect(_paths(_hits(await grep('needle', access: visible))), {
        'show.txt',
      });
      expect(
        _hits(await glob('*', access: visible)).map((hit) => hit['path']),
        ['show.txt'],
      );
      expect(visited, isNot(contains('dir-link')));
      expect(visited, isNot(contains('file-link.txt')));
      expect(
        (await read('file-link.txt')).error?['message'],
        contains('not a file or directory'),
      );
      expect(
        (await grep('needle', target: 'file-link.txt')).error?['message'],
        contains('not a file or directory'),
      );
    },
    skip: Platform.isWindows
        ? 'Creating symlinks may require developer mode or elevated privileges.'
        : false,
  );

  test(
    'search and read recheck cancellation across asynchronous authorization',
    () async {
      await put('ordinary.txt', 'needle');
      final requested = StateError('fixture cancelled');
      var abort = false;
      void check() {
        if (abort) throw requested;
      }

      Future<bool> authorize(String target) async {
        abort = true;
        return true;
      }

      await expectLater(
        glob('*.txt', access: authorize, check: check),
        throwsA(same(requested)),
      );
      abort = false;
      await expectLater(
        read('ordinary.txt', access: authorize, check: check),
        throwsA(same(requested)),
      );
    },
  );
}
