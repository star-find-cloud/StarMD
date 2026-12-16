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
    void Function()? check,
  }) => globOpenCodeFiles(
    absolutePath: path(target),
    workspaceRoot: root.path,
    pattern: pattern,
    limit: limit,
    hidden: hidden,
    canAccess: access ?? (_) => true,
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
  }) => grepOpenCodeFiles(
    absolutePath: path(target),
    workspaceRoot: root.path,
    pattern: pattern,
    include: include,
    limit: limit,
    literal: literal,
    caseSensitive: caseSensitive,
    canAccess: access ?? (_) => true,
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
      (await grep('^first')).error?['message'],
      contains('General regex requires a compatible search backend'),
    );
    expect(
      (await grep('text', include: '[x')).error?['message'],
      contains('Invalid glob in include'),
    );
  });

  test(
    'search accepts empty patterns with upstream file and byte semantics',
    () async {
      await put('positions.txt', '前\n');
      expect(_hits(await glob('')).single['path'], 'positions.txt');
      final hit = _hits(await grep('', target: 'positions.txt')).single;
      expect(hit['submatches'], [
        for (var i = 0; i <= 3; i++) {'text': '', 'start': i, 'end': i},
      ]);
    },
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
    expect(_paths(_hits(narrowed)), {'ignored.md', 'show.txt'});
    expect(visited, isNot(contains('private/deep.txt')));

    expect(
      _hits(await glob('*', access: visible)).map((hit) => hit['path']),
      unorderedEquals(['ignored.md', 'show.txt']),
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
