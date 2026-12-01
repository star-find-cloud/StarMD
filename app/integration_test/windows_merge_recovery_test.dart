import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/merge/merge_session.dart';

import '../test/support/isolated_workspace.dart';
import '../test/support/merge_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('merge draft and history survive a new Windows Debug process', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final evidence = Platform.environment['STARMDS_EVIDENCE']!;
      final marker = File('$evidence/merge-restart-target.json');
      final phase = Platform.environment['STARMDS_MERGE_PHASE'];
      expect(phase, anyOf('write', 'read'));
      if (phase == 'write') {
        final f = MergeFixture(await IsolatedWorkspace.create());
        await f.diverge();
        final service = f.service;
        await service.start(await service.plan());
        final doc = await service.open((await service.files()).single);
        for (var i = 0; i < doc.session.blocks.length; i++) {
          if (doc.session.blocks[i].conflict) {
            doc.session.resolve(i, Resolution.theirsFirst);
          }
        }
        await service.backup(doc);
        await marker.writeAsString(
          jsonEncode({
            'root': f.root,
            'ours': f.ours,
            'theirs': f.theirs,
            'result': doc.session.finish(),
            'disk': doc.snapshot.disk,
            'pid': pid,
          }),
          flush: true,
        );
      } else {
        final saved =
            jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
        expect(pid, isNot(saved['pid']));
        final f = MergeFixture(
          await IsolatedWorkspace.resume(saved['root'] as String),
        );
        try {
          final service = f.service;
          final doc = await service.open((await service.files()).single);
          expect(doc.session.finish(), saved['result']);
          expect(doc.session.canUndo, true);
          expect(
            base64Encode(await File('${f.root}/a.md').readAsBytes()),
            saved['disk'],
          );
          doc.session.undo();
          expect(doc.session.unresolved, 1);
          doc.session.redo();
          await service.apply(doc);
          final id = await service.commit(
            await service.commitPlan(),
            'Synthetic',
            'test@example.invalid',
            'restored merge',
          );
          final parents = await f.git([
            'rev-list',
            '--parents',
            '-n',
            '1',
            'HEAD',
          ]);
          expect(parents, '$id ${saved['ours']} ${saved['theirs']}');
          await f.git(['fsck', '--full']);
          await File('$evidence/merge-restart-result.json').writeAsString(
            jsonEncode({
              'writePid': saved['pid'],
              'readPid': pid,
              'parents': parents,
              'indexUnmerged': await f.git(['ls-files', '-u']),
              'resultBytes': await File('${f.root}/a.md').readAsBytes(),
              'fsck': 'passed',
            }),
          );
        } finally {
          await f.workspace.dispose();
        }
      }
    });
  });
}
