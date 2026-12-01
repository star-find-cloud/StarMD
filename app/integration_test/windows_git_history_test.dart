import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('new Windows Debug process displays persisted Git history', (
    tester,
  ) async {
    expect(Platform.isWindows, isTrue);
    final evidence = Platform.environment['STARMDS_EVIDENCE']!;
    final previous = jsonDecode(
      await File('$evidence/git-ui-process.json').readAsString(),
    );
    expect(previous['processId'], isNot(pid));
    final root = p.normalize(
      await File('$evidence/git-restart-target.txt').readAsString(),
    );
    expect(p.basename(root), 'workspace');
    expect(p.basename(p.dirname(root)), startsWith('starmd-test-'));
    expect(p.isWithin(Directory.systemTemp.absolute.path, root), isTrue);
    final directory = Directory(root);
    addTearDown(() => directory.parent.delete(recursive: true));
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      StarMdApp(store: DocumentStore(directory, WorkspaceQueue())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Git'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('History'), 180);
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.textContaining('UI index snapshot'), findsOneWidget);
    final result = await Process.run('git', [
      '-C',
      root,
      'show',
      'HEAD:offline.md',
    ]);
    expect(result.exitCode, 0);
    expect(result.stdout, 'snapshot A\r\n');
    expect(await File('$root/offline.md').readAsString(), 'worktree B\r\n');
    await File('$evidence/git-restart-result.json').writeAsString(
      jsonEncode({
        'platform': 'windows',
        'mode': 'debug',
        'processId': pid,
        'historyRestored': true,
        'headSnapshot': 'A',
        'worktreeSnapshot': 'B',
      }),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
