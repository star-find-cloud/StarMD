import 'dart:convert';
import 'dart:typed_data';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/services.dart'
    show TextEditingValue, TextRange, TextSelection;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

Future<LiveDocumentController> openDocument(
  String raw, {
  bool bom = false,
}) async {
  final session = DocumentSession.fromBytes(
    'find.md',
    Uint8List.fromList([
      if (bom) ...[239, 187, 191],
      ...utf8.encode(raw),
    ]),
  );
  final source = SourceTextController(session);
  final doc = await LiveDocumentController.create(source);
  addTearDown(() {
    doc.dispose();
    source.dispose();
    session.dispose();
  });
  return doc;
}

void main() {
  test(
    'find uses unsaved text, UTF-16 offsets and literal case options',
    () async {
      final doc = await openDocument('📝 a.b\r\nA.B\rnot a match: axb');
      final source = doc.source;
      doc.input.command(live.SetSelection.caret(source.text.length));
      doc.input.command(const live.InsertText(' a.b'));
      expect(source.session.dirty, isTrue);
      final find = doc.find;
      final selection = doc.engine.selection;
      final result = (await find.scan('a.b', from: 0))!;
      expect(result.issue, isNull);
      expect(
        result.matches.map((match) => (match.start, match.end, match.text)),
        [
          (3, 6, 'a.b'),
          (7, 10, 'A.B'),
          (source.text.length - 3, source.text.length, 'a.b'),
        ],
      );
      expect(find.current?.start, 3);
      expect(find.move(-1)?.start, source.text.length - 3);
      expect(find.move(1)?.start, 3);
      expect(find.move(1)?.start, 7);
      expect(doc.engine.selection, selection);

      final sensitive = (await find.scan('a.b', caseSensitive: true))!;
      expect(sensitive.matches.map((match) => match.text), ['a.b', 'a.b']);
      final unicode = (await find.scan('📝', from: 0))!.matches.single;
      expect((unicode.start, unicode.end), (0, 2));
    },
  );

  test('only visible link labels and independent table cells match', () async {
    const raw =
        '[shown](https://example.test/hiddenneedle)\r\n\r\n'
        '| Col A | Col B |\r\n| --- | --- |\r\n| needle | needle |';
    final doc = await openDocument(raw);
    final find = doc.find;
    expect((await find.scan('hiddenneedle'))!.matches, isEmpty);
    expect((await find.scan('shown'))!.matches.single.text, 'shown');
    expect((await find.scan(r'needle.*needle', regex: true))!.matches, isEmpty);
    final result = (await find.scan('needle', from: 0))!;
    expect(result.matches, hasLength(2));
    expect(result.matches.map((match) => match.start), [
      doc.source.text.indexOf('| needle') + 2,
      doc.source.text.lastIndexOf('needle'),
    ]);

    final unsupported = find.replaceAll('line\nbreak');
    expect(unsupported.count, 0);
    expect(unsupported.issue, isNotNull);
    expect(doc.source.session.text, raw);
    expect(doc.source.session.revision, 0);

    final replaced = find.replaceOne('left|right');
    expect(replaced.count, 1);
    expect(replaced.issue, isNull);
    expect(replaced.nextOffset, isNotNull);
    expect(
      doc.source.session.text,
      raw.replaceFirst('| needle | needle |', r'| left\|right | needle |'),
    );
    final remaining = (await find.scan('needle', from: replaced.nextOffset))!;
    expect(
      remaining.matches.single.start,
      doc.source.text.lastIndexOf('needle'),
    );
    expect(find.current?.start, remaining.matches.single.start);
    final stillVisible = (await find.scan('left|right'))!.matches.single;
    expect(stillVisible.text, 'left|right');
    expect(
      doc.engine.document.projection.rows.where(
        (row) => row.kind == live.RowKind.tableCell,
      ),
      hasLength(4),
    );
  });

  test('one regex transaction preserves captures, bytes and undo', () async {
    const raw =
        'alpha-12  \r\n\r\nbeta-34\r\r```txt\r\n'
        'alpha-56\n```\r\n\r\nuntouched  ';
    final doc = await openDocument(raw, bom: true);
    final session = doc.source.session;
    final baseline = session.baselineBytes;
    final find = doc.find;
    const pattern = r'(alpha|beta)-(\d+)';
    const replacement = r'$2:$1';
    final result = (await find.scan(pattern, regex: true, from: 0))!;
    expect(result.matches.map((match) => match.text), [
      'alpha-12',
      'beta-34',
      'alpha-56',
    ]);
    expect(find.preview(replacement), '12:alpha');
    expect(session.revision, 0);
    final replaced = find.replaceAll(replacement);
    expect(replaced.count, 3);
    expect(replaced.issue, isNull);
    expect(session.revision, 1);
    expect(session.dirty, isTrue);
    expect(
      session.text,
      '12:alpha  \r\n\r\n34:beta\r\r```txt\r\n'
      '56:alpha\n```\r\n\r\nuntouched  ',
    );
    expect(session.baselineBytes, baseline);
    expect(find.undoReplacement(), isTrue);
    expect(session.revision, 2);
    expect(session.savedRevision, session.revision);
    expect(session.dirty, isFalse);
    expect(session.text, raw);
    expect(session.hasBom, isTrue);
    expect(session.baselineBytes, baseline);
    expect(find.undoReplacement(), isFalse);
  });

  test(
    'find spans visible inline markup and preserves surviving styles',
    () async {
      const raw = 'pre **boldTail** post; inline `needle`';
      final doc = await openDocument(raw);
      final find = doc.find;
      expect((await find.scan('pre bold'))!.matches.single.text, 'pre bold');
      final replaced = find.replaceOne('changed ');
      expect(replaced.count, 1);
      expect(replaced.issue, isNull);
      expect(doc.source.text, 'changed **Tail** post; inline `needle`');

      expect((await find.scan('needle'))!.matches.single.text, 'needle');
      final code = find.replaceOne('renamed');
      expect(code.count, 1);
      expect(code.issue, isNull);
      expect(doc.source.text, 'changed **Tail** post; inline `renamed`');
    },
  );

  test(
    'fallback source mode finds and replaces beyond the first page',
    () async {
      final raw = '${'0123456789 ' * 1200}late needle';
      final doc = await openDocument(raw);
      expect(doc.engine.sourceMode, isTrue);
      final find = doc.find;
      final hit = (await find.scan('late needle'))!.matches.single;
      expect(hit.start, raw.indexOf('late needle'));
      expect(hit.end, raw.length);
      expect(hit.start, greaterThan(4096));
      expect(find.replaceOne('late replacement').count, 1);
      expect(
        doc.source.text,
        raw.replaceFirst('late needle', 'late replacement'),
      );
      expect(doc.engine.sourceMode, isTrue);
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.text, raw);
      expect(doc.source.session.dirty, isFalse);
    },
  );

  test(
    'small regex replacement cannot expand beyond the writable limit',
    () async {
      final raw = 'x' * 1024;
      final doc = await openDocument(raw);
      final find = doc.find;
      expect((await find.scan(r'^(x+)$', regex: true))!.matches, hasLength(1));
      final limit = doc.engine.sourceLimit;
      final replacement = r'$&' * (limit ~/ raw.length + 1);
      expect(replacement.length, lessThan(limit));

      final result = find.replaceAll(replacement);
      expect(result.count, 0);
      expect(result.issue, isNotNull);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.revision, 0);
      expect(find.undoReplacement(), isFalse);
    },
  );

  test(
    'replacement undo never consumes typing that followed the replacement',
    () async {
      final doc = await openDocument('old');
      await doc.find.scan('old');
      expect(doc.find.replaceOne('new').count, 1);
      doc.input.command(live.SetSelection.caret(doc.source.text.length));
      doc.input.command(const live.InsertText(' typed'));
      final revision = doc.source.session.revision;
      expect(doc.find.undoReplacement(), isFalse);
      expect(doc.source.text, 'new typed');
      expect(doc.source.session.revision, revision);
      doc.input.command(const live.Undo());
      expect(doc.source.text, 'new');
      expect(doc.find.undoReplacement(), isTrue);
      expect(doc.source.text, 'old');
      doc.input.command(const live.Redo());
      expect(doc.source.text, 'new');
      expect(doc.find.undoReplacement(), isTrue);
      expect(doc.source.text, 'old');
    },
  );

  test(
    'empty regex hits and no-op replacements do not dirty the session',
    () async {
      final doc = await openDocument('same');
      final find = doc.find;
      final empty = (await find.scan(r'(?=same)', regex: true))!;
      expect(empty.matches, isEmpty);
      expect(empty.skippedEmpty, isTrue);
      expect(find.replaceAll('other').count, 0);
      expect((await find.scan('[', regex: true))!.issue, isNotNull);
      expect((await find.scan('same'))!.matches, hasLength(1));
      expect(find.replaceOne('same').count, 0);
      expect(find.replaceAll('same').count, 0);
      expect(find.undoReplacement(), isFalse);
      expect(doc.source.session.revision, 0);
      expect(doc.source.session.dirty, isFalse);
    },
  );

  test(
    'first replacement undo preserves near-limit mixed line endings',
    () async {
      final line = 'x' * 130;
      final raw = [
        'needle\r\n',
        for (var i = 0; i < 7980; i++)
          '$line${i == 3000
              ? '\r'
              : i == 6000
              ? '\n'
              : '\r\n'}',
        'needle',
      ].join();
      final logical = logicalLines(raw);
      expect(logical.length, lessThan(live.FlarkEditor.defaultSourceLimit));
      expect(logical.length + raw.length, greaterThan(2 * 1024 * 1024));
      final doc = await openDocument(raw);
      expect((await doc.find.scan('needle'))!.matches, hasLength(2));
      expect(doc.find.replaceAll('changed').count, 2);
      expect(
        doc.source.session.text == raw.replaceAll('needle', 'changed'),
        isTrue,
      );
      expect(doc.find.undoReplacement(), isTrue);
      expect(doc.source.session.text == raw, isTrue);
      expect(doc.source.session.dirty, isFalse);
    },
  );

  test(
    'replacement punctuation stays literal and match deletion keeps separators',
    () async {
      const raw = 'before\r\n\r\nneedle\r\rafter';
      final doc = await openDocument(raw);
      final find = doc.find;
      await find.scan('needle');
      expect(find.replaceOne('**literal**').count, 1);
      expect(
        (await find.scan('**literal**'))!.matches.single.text,
        '**literal**',
      );
      expect(find.replaceAll('').count, 1);
      expect(doc.source.session.text, 'before\r\n\r\n\r\rafter');
      expect(find.undoReplacement(), isTrue);
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.dirty, isFalse);
    },
  );

  test(
    'deletion cannot fuse adjacent bare CR and LF into one newline',
    () async {
      const raw = '\rneedle\n';
      final doc = await openDocument(raw);
      await doc.find.scan('needle');
      expect(doc.find.replaceAll('').count, 0);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.revision, 0);
    },
  );

  test(
    'pending results are discarded after a newer query, cancel, or edit',
    () async {
      final doc = await openDocument('first second');
      final find = doc.find;
      final superseded = find.scan('first');
      final current = find.scan('second');
      expect((await current)!.matches.single.text, 'second');
      expect(await superseded, isNull);
      expect(find.current?.text, 'second');

      final closed = find.scan('first');
      find.cancel();
      expect(await closed, isNull);
      expect(find.current, isNull);

      final stale = find.scan('first');
      doc.input.command(const live.SetSelection(0, 5));
      doc.input.command(const live.InsertText('third'));
      expect(await stale, isNull);
      expect(find.current, isNull);
      expect(find.replaceOne('should not apply').count, 0);
      expect((await find.scan('third'))!.matches.single.start, 0);
      expect(doc.source.text, 'third second');
    },
  );

  test('query and editor IME composition block replacement', () async {
    final doc = await openDocument('alpha');
    final find = doc.find;
    expect((await find.scan('alpha'))!.matches, hasLength(1));
    final paused = await find.scan('alp', composing: true);
    expect(paused?.matches ?? [], isEmpty);
    expect(find.replaceAll('beta', composing: true).count, 0);
    expect(doc.source.session.revision, 0);

    doc.input.command(const live.SetSelection.caret(5));
    doc.input.receive(
      const TextEditingValue(
        text: 'alpha拼',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 5, end: 6),
      ),
    );
    expect(doc.input.composing, isTrue);
    final composingText = doc.source.session.text;
    final composingRevision = doc.source.session.revision;
    final during = await find.scan('alpha');
    expect(during?.matches ?? [], isEmpty);
    expect(find.replaceAll('beta').count, 0);
    expect(doc.input.composing, isTrue);
    expect(doc.source.session.text, composingText);
    expect(doc.source.session.revision, composingRevision);

    doc.input.finishComposition();
    expect((await find.scan('alpha'))!.matches.single.start, 0);
  });

  for (final link in ['[old]', '[old][]']) {
    for (final batch in [false, true]) {
      test(
        '$link keeps its destination on ${batch ? 'replace all' : 'replace one'}',
        () async {
          final raw =
              '$link\r\n\r\nold elsewhere\r\n\r\n[old]: one.md\r\n[new]: two.md';
          final doc = await openDocument(raw);
          final find = doc.find;
          expect(doc.engine.document.resources.single.destination, 'one.md');
          expect((await find.scan('old', from: 0))!.matches, hasLength(2));
          final result = batch
              ? find.replaceAll('new')
              : find.replaceOne('new');
          expect(doc.engine.document.resources.single.destination, 'one.md');
          if (result.count == 0) {
            expect(result.issue, isNotNull);
            expect(doc.source.session.text, raw);
            expect(doc.source.session.revision, 0);
            expect(find.undoReplacement(), isFalse);
          } else {
            expect(result.issue, isNull);
            expect(result.count, batch ? 2 : 1);
            expect(doc.engine.document.resources.single.text, 'new');
            expect(doc.source.session.text.contains('new elsewhere'), batch);
          }
        },
      );
    }
  }

  test('inline and explicit reference link labels are editable without retargeting', () async {
    const raw =
        '[old](one.md) [old][old]\r\n\r\n[old]: one.md\r\n[new]: two.md';
    final doc = await openDocument(raw);
    final find = doc.find;
    expect((await find.scan('old'))!.matches, hasLength(2));
    expect(find.replaceAll('new').count, 2);
    expect(
      doc.source.session.text,
      '[new](one.md) [new][old]\r\n\r\n[old]: one.md\r\n[new]: two.md',
    );
    expect(
      doc.engine.document.resources.map(
        (link) => (link.text, link.destination),
      ),
      [('new', 'one.md'), ('new', 'one.md')],
    );
  });

  for (final (cluster, partial) in [
    ('a\u0301', 'a'),
    ('👍🏽', '👍'),
    ('👩‍💻', '👩'),
  ]) {
    test(
      'replace rejects part of $cluster but accepts the entire grapheme',
      () async {
        final raw = 'Begin $cluster end';
        final doc = await openDocument(raw);
        final find = doc.find;
        final hit = (await find.scan(partial))?.matches.firstOrNull;
        final position = hit == null ? 'no match' : '${hit.start}:${hit.end}';
        expect(
          find.replaceOne('done').count,
          0,
          reason: 'partial hit $position',
        );
        expect(find.replaceAll('done').count, 0);
        expect(doc.source.session.text, raw);
        expect(doc.source.session.revision, 0);
        expect(find.undoReplacement(), isFalse);

        final whole = (await find.scan(cluster))!.matches.single;
        expect(whole.end - whole.start, cluster.length);
        expect(find.replaceOne('done').count, 1);
        expect(doc.source.text, 'Begin done end');
        expect(find.undoReplacement(), isTrue);
        expect(doc.source.session.text, raw);
      },
    );
  }

  for (final fallback in [false, true]) {
    test(
      '${fallback ? 'fallback' : 'forced'} source searches raw Markdown and preserves separators',
      () async {
        final raw =
            '${fallback ? '0123456789 ' * 1200 : ''}'
            'pre **bold** [label](https://example.test/needle)\r\n\r\nkept\rintact';
        final doc = await openDocument(raw);
        final find = doc.find;
        if (!fallback) {
          expect(doc.engine.sourceMode, isFalse);
          expect((await find.scan('pre bold'))!.matches, hasLength(1));
          expect(
            (await find.scan('https://example.test/needle'))!.matches,
            isEmpty,
          );
          expect(find.current, isNull);
          final renderedPending = find.scan('pre bold');
          doc.input.sourceMode(true);
          expect(await renderedPending, isNull);
          expect(find.current, isNull);
        }
        expect(doc.engine.sourceMode, isTrue);
        expect((await find.scan('pre bold'))!.matches, isEmpty);
        final url = (await find.scan('https://example.test/needle'))!
            .matches
            .single;
        expect(
          url.start,
          doc.source.text.indexOf('https://example.test/needle'),
        );
        final linked = find.replaceOne('https://example.test/wrong');
        expect(linked.count, 0);
        expect(linked.issue, isNotNull);
        expect(doc.source.session.text, raw);
        expect(doc.source.session.revision, 0);
        final marker = (await find.scan('**bold'))!.matches.single;
        expect(marker.start, doc.source.text.indexOf('**bold'));
        expect(find.replaceOne('_raw').count, 1);
        expect(doc.source.session.text, raw.replaceFirst('**bold', '_raw'));
        expect(doc.engine.sourceMode, isTrue);
        expect(find.undoReplacement(), isTrue);
        expect(doc.source.session.text, raw);
        if (!fallback) {
          final rawResult = (await find.scan('**bold'))!;
          expect(find.current, same(rawResult.matches.single));
          doc.input.sourceMode(false);
          expect(find.current, isNull);
          expect(find.replaceOne('bad stale edit').count, 0);
          expect((await find.scan('pre bold'))!.matches, hasLength(1));
        }
      },
    );
  }

  test(
    'large template of unmatched optional captures still deletes each match',
    () async {
      final raw = '${'ab ' * 999}ab';
      final doc = await openDocument(raw);
      final find = doc.find;
      const pattern = r'(x)?a';
      final replacement = r'$1' * 2000;
      expect((await find.scan(pattern, regex: true))!.matches, hasLength(1000));
      expect(find.preview(replacement), isEmpty);
      final result = find.replaceAll(replacement);
      expect(result.count, 1000);
      expect(result.issue, isNull);
      expect(doc.source.text, '${'b ' * 999}b');
      expect(doc.source.session.revision, 1);
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.session.text, raw);
    },
  );

  test(
    'an unfinished live code fence does not expose a hidden link target',
    () async {
      const raw = '\n\n[go](secret.md)';
      final doc = await openDocument(raw);
      final find = doc.find;
      expect((await find.scan('go'))!.matches.single.text, 'go');
      final previous = find.scan('go');
      doc.input.command(const live.SetSelection.caret(0));
      for (final char in '```go'.split('')) {
        doc.input.command(live.InsertText(char));
      }
      expect(await previous, isNull);
      expect(find.current, isNull);
      expect(doc.engine.sourceMode, isFalse);
      expect(doc.engine.document.projection.rows.map((row) => row.text), [
        '```go',
        '',
        'go',
      ]);
      final revision = doc.source.session.revision;
      final result = (await find.scan('secret.md'))!;
      expect(result.matches, isEmpty);
      expect(find.replaceAll('moved.md').count, 0);
      expect(doc.source.session.text, '```go$raw');
      expect(doc.source.session.revision, revision);
      expect((await find.scan('go'))!.matches, hasLength(2));
    },
  );

  for (final fallback in [false, true]) {
    final mode = fallback ? 'fallback' : 'forced';
    final tail = fallback ? '\n\n${'p' * 5000}' : '';

    test(
      '$mode source does not transfer link ownership on Replace All',
      () async {
        final raw = 'See [x] [xx] [xxx]\n\n[x]: /one\n[xx]: /two$tail';
        final doc = await openDocument(raw);
        final find = doc.find;
        if (!fallback) doc.input.sourceMode(true);
        expect(doc.engine.sourceMode, isTrue);
        final matches = (await find.scan('x]:'))!.matches;
        expect(matches, hasLength(2));
        expect(matches.first.start, raw.indexOf('x]:'));
        expect(matches.last.start, raw.lastIndexOf('x]:'));
        final replacement = find.replaceAll('xx]:');
        expect(replacement.count, 0);
        expect(replacement.issue, isNotNull);
        expect(doc.source.session.text, raw);
        expect(doc.source.session.revision, 0);
        expect(find.undoReplacement(), isFalse);
      },
    );

    test('$mode source does not split the original table cell', () async {
      final raw = '| key | value |\r\n| --- | --- |\r\n| old | keep |$tail';
      final doc = await openDocument(raw);
      final find = doc.find;
      if (!fallback) doc.input.sourceMode(true);
      expect(doc.engine.sourceMode, isTrue);
      expect((await find.scan('old'))!.matches.single.text, 'old');
      final invalid = find.replaceOne('A|B');
      expect(invalid.count, 0);
      expect(invalid.issue, isNotNull);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.revision, 0);

      final valid = find.replaceOne(r'A\|B');
      expect(valid.count, 1);
      expect(valid.issue, isNull);
      expect(doc.source.session.text, raw.replaceFirst('old', r'A\|B'));
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.dirty, isFalse);
    });
  }

  test(
    'source edits may shift a later link and table without changing them',
    () async {
      const before = 'old intro';
      const after = 'much longer intro';
      const raw =
          '$before\r\n\r\n'
          '[label](same.md)\r\n\r\n'
          '| key | value |\r\n| --- | --- |\r\n| old | keep |';
      final doc = await openDocument(raw);
      final find = doc.find;
      List<(int, String)> cells() => doc.engine.document.projection.rows
          .where((row) => row.kind == live.RowKind.tableCell)
          .map((row) => (row.sourceStart, row.text))
          .toList();
      final originalLink = doc.engine.document.resources.single;
      final originalCells = cells();
      expect(originalCells.map((cell) => cell.$2), [
        'key',
        'value',
        'old',
        'keep',
      ]);

      doc.input.sourceMode(true);
      expect((await find.scan(before))!.matches.single.start, 0);
      expect(find.replaceOne(after).count, 1);
      expect(doc.source.session.text, raw.replaceFirst(before, after));
      doc.input.sourceMode(false);

      final shift = after.length - before.length;
      final link = doc.engine.document.resources.single;
      expect(link.start, originalLink.start + shift);
      expect(link.end, originalLink.end + shift);
      expect(link.text, originalLink.text);
      expect(link.destination, originalLink.destination);
      expect(cells(), [
        for (final (start, text) in originalCells) (start + shift, text),
      ]);
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.session.text, raw);
      expect(doc.source.session.dirty, isFalse);
      expect(doc.engine.document.resources.single.start, originalLink.start);
      expect(cells(), originalCells);
    },
  );

  test(
    'an older replacement stays undoable after 100 undone replacements',
    () async {
      final doc = await openDocument('a');
      final find = doc.find;
      await find.scan('a');
      expect(find.replaceAll('b').count, 1);
      for (var i = 0; i < 100; i++) {
        await find.scan('b');
        expect(find.replaceAll('c').count, 1, reason: 'cycle $i');
        expect(find.undoReplacement(), isTrue, reason: 'cycle $i');
        expect(doc.source.text, 'b');
      }
      // A manual edit is still not the dedicated replacement undo target.
      doc.input.command(const live.SetSelection.caret(1));
      doc.input.command(const live.InsertText('!'));
      expect(find.undoReplacement(), isFalse);
      expect(doc.source.text, 'b!');
      doc.input.command(const live.Undo());
      expect(doc.source.text, 'b');
      expect(find.undoReplacement(), isTrue);
      expect(doc.source.text, 'a');
      expect(doc.source.session.dirty, isFalse);
      doc.input.command(const live.Redo());
      expect(doc.source.text, 'b');
    },
  );
}
