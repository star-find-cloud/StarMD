import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/wiki/wiki_store.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';
import 'wiki_workspace_test.dart' show wikiTestGit;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('missing revision falls back to the unique Git base and preserves the source blob', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final clones = await divergentWiki(fixture.store, fixture.container);
    final local = fixture.store.root, remote = clones.peer.documents.root;
    await wikiTestGit(local, ['merge', '--abort']);
    final file = File('${remote.path}/$wikiSnapshotPath');
    final db = sqlite3.open(file.path);
    try {
      db.execute('PRAGMA foreign_keys=OFF');
      db.execute('DELETE FROM wiki_revisions WHERE first_parent IS NULL');
    } finally {
      db.close();
    }
    final original = await file.readAsBytes();
    await wikiTestGit(remote, ['commit', '-am', 'partial old history']);
    await wikiTestGit(local, ['fetch', remote.path, 'main']);
    await wikiTestGit(local, ['merge', 'FETCH_HEAD'], conflict: true);
    final review = await clones.ours.prepare();
    expect(review.plan.usedSnapshot, isTrue);
    expect(review.plan.conflicts['rule']!.base!.claim, 'base');
    await clones.ours.apply(review, {
      'rule': review.plan.conflicts['rule']!.theirs,
    });
    expect((await clones.ours.relations()).single.claim, 'theirs');
    expect(await file.readAsBytes(), original);
  });
}
