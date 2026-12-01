import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('formal Android offline file save stage and commit', (
    tester,
  ) async {
    final workspace = await filesChannel.invokeMethod<String>('root');
    final root = Directory('$workspace/acceptance');
    if (await root.exists()) await root.delete(recursive: true);
    await root.create();
    final store = DocumentStore(root, WorkspaceQueue());
    await store.import('offline.md', [
      239,
      187,
      191,
      ...utf8.encode('# 离线\r\nA  \n📝'),
    ]);
    final session = await store.open('offline.md');
    await store.save(session);
    session.edit(session.text.replaceFirst('A', 'staged A'));
    await store.save(session);
    final git = RepositoryService(store);
    await git.execute(RepositoryCommand.init);
    await git.execute(RepositoryCommand.stage, path: 'offline.md');
    session.edit(session.text.replaceFirst('staged A', 'worktree B'));
    await store.save(session);
    final state = await git.execute(
      RepositoryCommand.commit,
      name: 'Acceptance',
      email: 'acceptance@example.invalid',
      message: 'offline index snapshot',
    );
    expect(state.staged, isEmpty);
    expect(state.unstaged, ['offline.md']);
    expect(state.history, hasLength(1));
    final reopened = await store.open('offline.md');
    expect(reopened.text, contains('worktree B'));
    await tester.pumpWidget(StarMdApp(store: store));
    await tester.pumpAndSettle();
    expect(find.text('MD'), findsOneWidget);
  });
}
