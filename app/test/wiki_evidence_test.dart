import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/wiki/wiki_evidence.dart';
import 'package:starmd/wiki/wiki_store.dart';

void main() {
  test(
    'exact paragraph, heading, offsets, duplicates and semantic exception',
    () {
      const source = '# 规则\r\n\r\n📝规则\r\n三回合\r\n\r\n# 其他\n\n📝规则\r\n三回合';
      final blocks = wikiParagraphs(source).toList();
      expect(blocks.length, 2);
      expect(
        wikiParagraphs(source.replaceAll('\r\n', '\n')).first.digest,
        blocks.first.digest,
      );
      final first = blocks.first;
      final row = WikiRelation(
        'x',
        '药剂',
        'a.md',
        first.digest,
        '三回合',
        headingPath: first.heading,
      );
      expect(source.substring(first.start, first.end), '📝规则\r\n三回合');
      expect(locateWikiEvidence(row, source).status, WikiLocation.located);
      expect(
        locateWikiEvidence(row, source.replaceFirst('三回合', '五回合')).status,
        WikiLocation.missing,
      );
      expect(
        locateWikiEvidence(row, '$source\n\n# 规则\n\n📝规则\r\n三回合').status,
        WikiLocation.ambiguous,
      );
      expect(
        locateWikiEvidence(row, '$source\n\n竞技场一回合').status,
        WikiLocation.located,
      );
    },
  );
}
