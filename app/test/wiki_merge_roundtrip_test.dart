import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_merge.dart';
import 'package:starmd/wiki/wiki_store.dart';

import 'wiki_history_test.dart' show rule;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all 64 three-way row combinations converge through a second sync', () async {
    final dir = Directory.systemTemp.createTempSync('wiki-roundtrip');
    addTearDown(() => dir.deleteSync(recursive: true));
    final local = WikiHistory(
      await WikiStore.open(File('${dir.path}/local'), create: true),
    );
    addTearDown(local.store.close);
    final initial = <String, WikiRelation?>{};
    final left = <String, WikiRelation?>{};
    final right = <String, WikiRelation?>{};
    final decisions = <String, WikiRelation?>{};
    final expected = <String, String>{};
    const values = [null, 'one', 'two', 'three'];
    for (final base in values) {
      for (final ours in values) {
        for (final theirs in values) {
          final id = 'r${initial.length}';
          initial[id] = base == null ? null : rule(id, base);
          left[id] = ours == null ? null : rule(id, ours);
          right[id] = theirs == null ? null : rule(id, theirs);

          String? selected;
          if (ours == theirs || base == theirs) {
            selected = ours;
          } else if (base == ours) {
            selected = theirs;
          } else {
            // Exercise both deletion and an explicit third value as a resolution.
            selected = decisions.length.isEven ? null : 'reviewed';
            decisions[id] = selected == null ? null : rule(id, selected);
          }
          if (selected != null) expected[id] = selected;
        }
      }
    }
    local.write(local.head, initial);
    final peerFile = File('${dir.path}/peer');
    await local.store.snapshot(peerFile);
    final peer = WikiHistory(await WikiStore.open(peerFile, writable: true));
    addTearDown(peer.store.close);
    local.write(local.head, left);
    peer.write(peer.head, right);
    final plan = prepareWikiMerge(local, peer);
    expect(plan.conflicts.keys, unorderedEquals(decisions.keys));
    for (final entry in plan.conflicts.entries) {
      expect(entry.value.base?.claim, initial[entry.key]?.claim);
      expect(entry.value.ours?.claim, left[entry.key]?.claim);
      expect(entry.value.theirs?.claim, right[entry.key]?.claim);
    }
    plan.finish(local, peer, decisions);
    Map<String, String> claims(WikiHistory history) =>
        history.store.relations.map((id, row) => MapEntry(id, row.claim));
    expect(claims(local), expected);

    // The old peer made a new, unrelated edit before receiving the resolution.
    peer.write(peer.head, {'late': rule('late', 'offline')});
    final reverse = prepareWikiMerge(peer, local);
    expect(reverse.conflicts, isEmpty);
    reverse.finish(peer, local, {});
    expected['late'] = 'offline';
    expect(claims(peer), expected);
    final receive = prepareWikiMerge(local, peer);
    expect(receive.conflicts, isEmpty);
    receive.finish(local, peer, {});
    expect(claims(local), expected);
    final tip = local.head;
    expect(prepareWikiMerge(local, peer).finish(local, peer, {}), tip);
    // Alternating syncs with no edits must also converge in revision identity.
    final peerTip = prepareWikiMerge(peer, local).finish(peer, local, {});
    expect(peerTip, tip);
  });
}
