import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/reference_audit.dart';

const resolved = ReferenceStatus.resolved;
const missing = ReferenceStatus.missing;
const ambiguous = ReferenceStatus.ambiguous;
const unverified = ReferenceStatus.unverified;

ReferenceAudit _run(String source, {int units = 65536}) {
  final audit = ReferenceAudit(source, segmentUnits: units, maxSegments: 2048);
  while (audit.readNext()) {}
  expect(audit.allRead, isTrue);
  expect(audit.complete, isFalse);
  audit.summarize();
  expect(audit.complete, isTrue);
  expect(audit.pendingCount, 0);
  return audit;
}

List<ReferenceStatus> _statuses(ReferenceAudit audit) =>
    audit.findings.map((item) => item.status).toList();

void main() {
  test(
    'B4-01 links wait for distant definitions, duplicate IDs invalidate both',
    () {
      const intro = '# 概览\r\n[安装](#install) [旧版](#legacy) [帮助][help]\r\n';
      const middle = '## 安装\n<a id="install"></a>\n';
      const tail = '## 附录\r[help]: #install';
      for (final duplicate in [false, true]) {
        final text = '$intro$middle${duplicate ? middle : ""}$tail';
        final audit = ReferenceAudit(text, segmentUnits: intro.length);
        expect(audit.readNext(), isTrue);
        expect(audit.pendingCount, 3);
        expect(_statuses(audit), List.filled(3, ReferenceStatus.pending));
        expect(audit.summarize, throwsStateError);
        while (audit.readNext()) {}
        expect(audit.complete, isFalse);
        expect(audit.pendingCount, 3);
        audit.summarize();
        audit.summarize();
        final status = duplicate ? ambiguous : resolved;
        expect(_statuses(audit), [status, missing, status]);
        expect(audit.findings.map((e) => e.line), [2, 2, 2]);
        expect(audit.findings.map((e) => e.target), [
          '#install',
          '#legacy',
          '[help] → #install',
        ]);
        expect(audit.findings.clear, throwsUnsupportedError);
        expect(audit.covered.clear, throwsUnsupportedError);
      }
    },
  );

  test(
    'B4-02 tail and overlapping pages leave a concrete hole until filled',
    () {
      const start = '[link](#ok)\n';
      const middle = '<a id="ok">\n';
      const tail = 'REF=alpha\nID=alpha';
      const source = '$start$middle$tail';
      final audit = ReferenceAudit(source, segmentUnits: tail.length);
      expect(audit.readRange(0, start.length), isTrue);
      expect(audit.readRange(3, start.length), isFalse);
      expect(
        audit.readRange(source.length - tail.length, source.length),
        isTrue,
      );
      expect(audit.gaps, [
        (start: start.length, end: start.length + middle.length),
      ]);
      expect(audit.coveredUnits, start.length + tail.length);
      expect(audit.repeatedUnits, start.length - 3);
      expect(audit.summarize, throwsStateError);
      expect(audit.nextOffset, start.length);
      expect(
        audit.readRange(start.length - 1, start.length + middle.length + 1),
        isTrue,
      );
      expect(audit.gaps, isEmpty);
      expect(audit.coveredUnits, source.length);
      expect(audit.repeatedUnits, start.length - 1);
      expect(audit.complete, isFalse);
      expect(_statuses(audit), [
        ReferenceStatus.pending,
        ReferenceStatus.pending,
      ]);
      audit.summarize();
      expect(_statuses(audit), [resolved, resolved]);
    },
  );

  test(
    'B4-04 no progress consumes a segment and cannot reset the total limit',
    () {
      final audit = ReferenceAudit(
        'a📝\r\nbcd',
        segmentUnits: 2,
        maxSegments: 3,
      );
      expect(() => audit.readRange(0, 2), throwsArgumentError);
      expect(() => audit.readRange(3, 4), throwsArgumentError);
      expect(() => audit.readRange(0, 3), throwsArgumentError);
      expect(audit.segments, 0);
      expect(audit.readNext(), isTrue);
      expect(audit.nextOffset, 1);
      expect(audit.readRange(0, 1), isFalse);
      expect(audit.readNext(), isTrue);
      expect(audit.nextOffset, 3);
      expect(audit.exhausted, isTrue);
      expect(audit.readNext(), isFalse);
      expect(audit.readRange(3, 5), isFalse);
      expect(audit.segments, 3);
      expect(audit.gaps, [(start: 3, end: 8)]);
      expect(audit.summarize, throwsStateError);
      expect(_run('').findings, isEmpty);
    },
  );

  test(
    'B4 split tokens, Unicode slugs, fences, inline code and external links',
    () {
      const source = '''# 章节 📝
[中文](#%E7%AB%A0%E8%8A%82) [FAQ](#read-me)
Read Me
======
````md
# fake
```
[noise](#broken) REF=bad
````
~~~
ID=bad
~~~
`[code](#fake)` [really](#fake) REF=bad
[web](https://example.invalid) [other](other.md#section)
[ref][ Foo   bar ] [again][] [missing][unknown]
[foo bar]: <#named>
[again]: #named
[AGAIN]: #else
<a name='named'></a>
[malformed](#%ZZ)''';
      for (final units in [2, 3, 7, 31, 64, 2048]) {
        final audit = _run(source.replaceAll('\n', '\r\n'), units: units);
        expect(_statuses(audit), [
          resolved,
          resolved,
          missing,
          missing,
          unverified,
          unverified,
          resolved,
          ambiguous,
          missing,
          unverified,
        ]);
        expect(audit.findings.map((item) => item.line), [
          2,
          2,
          13,
          13,
          14,
          14,
          15,
          15,
          15,
          20,
        ]);
        expect(audit.repeatedUnits, 0);
      }
    },
  );

  test(
    'B4 REF and ID match, conflict and duplicate across long lines and pages',
    () {
      final random = Random(86);
      for (final offset in [2045, 4094, 8190, 65534]) {
        final value = random.nextInt(1000000);
        final source =
            '${'文' * offset}REF=$value [x](#anchor)\r\n'
            '${'x' * (offset + 1)}<a id="anchor"></a>\r\n';
        for (final (suffix, expected) in [
          ('ID=$value', resolved),
          ('ID=${value + 1}', missing),
          ('ID=$value\nID=$value', ambiguous),
        ]) {
          expect(_statuses(_run(source + suffix, units: 2048)), [
            expected,
            resolved,
          ]);
        }
      }
    },
  );

  for (final size in [32768, 235140, 786432]) {
    test('B4 local audit $size UTF-16 units, no duplicate reads', () {
      final key = Random(size).nextInt(1000000);
      final head =
          '# Overview\nREF=$key [target](#topic-$key) [bad](#absent)\n';
      final middle = '\n## Topic $key\n';
      final tail = '\nID=$key\n';
      final fill = size - head.length - middle.length - tail.length;
      final source =
          '$head${'x' * (fill ~/ 2)}$middle${'y' * (fill - fill ~/ 2)}$tail';
      expect(source.length, size);
      final watch = Stopwatch()..start();
      final audit = _run(source);
      watch.stop();
      expect(audit.segments, (size / audit.segmentUnits).ceil());
      expect(audit.coveredUnits, size);
      expect(audit.repeatedUnits, 0);
      expect(_statuses(audit), [resolved, resolved, missing]);
      // Synthetic host metrics only.
      // ignore: avoid_print
      print(
        'B4 units=$size segments=${audit.segments} repeated=${audit.repeatedUnits} '
        'elapsedUs=${watch.elapsedMicroseconds} processPeakRssBytes=${ProcessInfo.maxRss}',
      );
    });
  }
}
