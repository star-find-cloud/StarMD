import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/document_find_matcher.dart';

void main() {
  late DocumentFindMatcher matcher;
  setUp(() => matcher = DocumentFindMatcher());
  tearDown(() => matcher.cancel());

  test(
    'literal mode quotes syntax and preserves exact UTF-16 offsets',
    () async {
      final result = (await matcher.scan([
        '📝İx K.[+] K.[+]',
        'k.[+]',
      ], 'k.[+]'))!;
      expect(result.issue, isNull);
      expect(result.hits.map((hit) => (hit.run, hit.start, hit.end)), [
        (0, 5, 10),
        (0, 11, 16),
        (1, 0, 5),
      ]);
      expect(result.hits.every((hit) => hit.groups == null), isTrue);
      final sensitive = (await matcher.scan(
        ['K K k'],
        'k',
        caseSensitive: true,
      ))!;
      expect(sensitive.hits.single.start, 4);
    },
  );

  test(
    'regex matches Unicode runs separately and records nullable captures',
    () async {
      final result = (await matcher.scan(
        ['📝甲', '甲B', '甲', 'B'],
        r'(甲)(B)?',
        regex: true,
      ))!;
      expect(result.issue, isNull);
      expect(result.hits, hasLength(3));
      expect(result.hits.map((hit) => (hit.run, hit.start, hit.end)), [
        (0, 2, 3),
        (1, 0, 2),
        (2, 0, 1),
      ]);
      expect(result.hits.map((hit) => hit.groups), [
        ['甲', '甲', null],
        ['甲B', '甲', 'B'],
        ['甲', '甲', null],
      ]);
      final codePoint = (await matcher.scan(['📝甲'], '.', regex: true))!;
      expect(codePoint.hits.map((hit) => (hit.start, hit.end)), [
        (0, 2),
        (2, 3),
      ]);
      final boundary = (await matcher.scan(['a', 'b'], 'ab', regex: true))!;
      expect(boundary.hits, isEmpty);
    },
  );

  test(
    'zero-width matches are skipped without consuming visible hits',
    () async {
      final result = (await matcher.scan(['📝猫'], r'(?=.)|猫', regex: true))!;
      expect(result.issue, isNull);
      expect(result.skippedEmpty, isTrue);
      expect(result.hits, isEmpty);
      final mixed = (await matcher.scan(['📝猫'], r'猫|$', regex: true))!;
      expect(mixed.skippedEmpty, isTrue);
      expect(mixed.hits.single.start, 2);
    },
  );

  test('invalid regex and empty queries do not produce usable hits', () async {
    final invalid = (await matcher.scan(['text'], '(', regex: true))!;
    expect(invalid.issue, DocumentFindIssue.invalidPattern);
    expect(invalid.hits, isEmpty);
    final blank = (await matcher.scan(['text'], '', regex: true))!;
    expect(blank.issue, isNull);
    expect(blank.hits, isEmpty);
    expect(blank.skippedEmpty, isFalse);
  });

  test(
    'deadline can stop pathological regex without blocking caller',
    () async {
      final pending = matcher.scan(
        ['a' * 50000 + '!'],
        r'^(a+)+$',
        regex: true,
        timeout: const Duration(milliseconds: 80),
      );
      var callerRan = false;
      Timer.run(() => callerRan = true);
      final result = (await pending)!;
      expect(callerRan, isTrue);
      expect(result.issue, DocumentFindIssue.timeout);
      expect(result.hits, isEmpty);
      expect((await matcher.scan(['cat'], 'cat'))!.hits, hasLength(1));
    },
  );

  test('supersession and explicit cancel discard a pending scan', () async {
    final first = matcher.scan(['a' * 50000 + '!'], r'^(a+)+$', regex: true);
    final second = matcher.scan(['abc'], 'bc');
    expect(await first, isNull);
    expect((await second)!.hits.single.start, 1);

    final third = matcher.scan(['a' * 50000 + '!'], r'^(a+)+$', regex: true);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    matcher.cancel();
    matcher.cancel();
    expect(await third, isNull);
  });

  test(
    'rejects excess hits and capture payload without partial results',
    () async {
      final manyHits = (await matcher.scan(['x' * 100000], 'x'))!;
      expect(manyHits.issue, DocumentFindIssue.tooManyMatches);
      expect(manyHits.hits, isEmpty);
      final manySlots = (await matcher.scan(
        ['x' * 100000],
        "()(x)${'()' * 12}",
        regex: true,
      ))!;
      expect(manySlots.issue, DocumentFindIssue.tooManyMatches);
      expect(manySlots.hits, isEmpty);
      // Nested captures multiply retained text even when there is just one hit.
      final bigCapture = (await matcher.scan(
        ['a' * (1024 * 1024)],
        '((((a+))))',
        regex: true,
      ))!;
      expect(bigCapture.issue, DocumentFindIssue.tooManyMatches);
      expect(bigCapture.hits, isEmpty);
    },
  );

  test('expands the approved replacement tokens only for regex', () {
    expect(
      expandDocumentReplacement(r'$&/$0/$01/$2/$3/$99/$$/$x/$10/$', [
        'whole',
        'first',
        null,
      ]),
      r'whole/whole/first//$3/$99/$/$x/$10/$',
    );
    expect(
      expandDocumentReplacement(r'$991', List.generate(100, (i) => 'g$i')),
      'g991',
    );
    expect(expandDocumentReplacement(r'$& $$ $1', null), r'$& $$ $1');
  });

  test(
    'reuses a template for many empty captures without walking runs',
    () async {
      final hits = (await matcher.scan(
        ['a' * 1000],
        r'(x)?a',
        regex: true,
      ))!.hits;
      expect(hits, hasLength(1000));
      final repeated = DocumentReplacementTemplate(r'$1' * 2000);
      final interleaved = DocumentReplacementTemplate(r'$1$2' * 2000);
      for (final hit in hits) {
        expect(repeated.expand(hit.groups, limit: 0), '');
        expect(interleaved.expand(['a', null, null], limit: 0), '');
      }
    },
  );

  test('compiled rendering preserves token order, literal mode and limits', () {
    final template = DocumentReplacementTemplate(r'$1-$2$01$$$&-$9/$00:$x');
    expect(template.expand(['cat', 'A', null]), r'A-A$cat-$9/cat:$x');
    expect(template.expand(['fish', 'B', 'C']), r'B-CB$fish-$9/fish:$x');
    expect(template.expand(null), template.replacement);
    expect(
      template.expand(null, limit: template.replacement.length - 1),
      isNull,
    );
    expect(
      template.expand(['cat', 'A', null], limit: 17),
      r'A-A$cat-$9/cat:$x',
    );
    expect(template.expand(['cat', 'A', null], limit: 16), isNull);
    expect(DocumentReplacementTemplate(r'a$1b$1c').expand(['', null]), 'abc');
    expect(
      DocumentReplacementTemplate(r'$$').expand(['whole'], limit: 1),
      r'$',
    );

    final amplified = DocumentReplacementTemplate(r'$1' * 2000);
    final group = 'x' * 256;
    expect(amplified.expand(['match', group], limit: 511999), isNull);
    expect(amplified.expand(['match', group], limit: 512000), group * 2000);
  });
}
