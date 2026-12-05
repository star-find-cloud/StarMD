import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/wiki/wiki_workspace.dart';

import '../test/support/isolated_workspace.dart';
import '../test/support/wiki_clones.dart';
import '../test/wiki_workspace_test.dart' show wikiTestGit;

/// Invoke twice with the same unique marker name in the OS temporary directory.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const token = String.fromEnvironment('WIKI_RESTART_TOKEN');
  const phase = String.fromEnvironment('WIKI_RESTART_PHASE');
  test(
    'recover published result across two Windows runner processes',
    () async {
      expect(RegExp(r'^[a-zA-Z0-9-]{1,80}$').hasMatch(token), isTrue);
      final marker = File(
        p.join(Directory.systemTemp.path, 'starmd-wiki-restart-$token'),
      );
      if (phase == 'prepare') {
        await marker.create(exclusive: true);
        final f = await IsolatedWorkspace.create();
        final pair = await divergentWiki(f.store, f.container);
        final review = await pair.ours.prepare();
        final lock = File(p.join(f.store.root.path, '.git', 'index.lock'));
        await lock.create(exclusive: true);
        try {
          await expectLater(
            pair.ours.apply(review, {
              'rule': review.plan.conflicts['rule']!.theirs,
            }),
            throwsA(anything),
          );
        } finally {
          await lock.delete();
          await review.cancel();
        }
        expect(await pair.ours.pending, isTrue);
        expect(await wikiTestGit(f.store.root, ['ls-files', '-u']), isNotEmpty);
        await marker.writeAsString(f.store.root.path, flush: true);
      } else {
        expect(phase, 'recover');
        final f = await IsolatedWorkspace.resume(await marker.readAsString());
        final ws = WikiWorkspace(
          f.store,
          Directory(p.join(f.container.path, 'private')),
        );
        expect(await ws.pending, isTrue);
        await ws.recover();
        expect(await ws.pending, isFalse);
        expect((await ws.relations()).single.claim, 'theirs');
        expect(await wikiTestGit(f.store.root, ['ls-files', '-u']), isEmpty);
        await f.dispose();
        await marker.delete();
      }
    },
    skip: token.isEmpty,
  );
}
