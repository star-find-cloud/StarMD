import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('手机四页导航、Git 教程与目录初始化后首次提交', (tester) async {
    final platformRoot = await platformWorkspaceRoot();
    await DocumentStore(platformRoot, WorkspaceQueue()).resolveDirectory('');
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    if (!tester.testTextInput.isRegistered) {
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
    }
    final local = DocumentStore(
      Directory(await fixture.store.root.resolveSymbolicLinks()),
      fixture.store.queue,
    );
    final manager = WorkspaceManager(local);
    final notes = await Directory('${local.root.parent.path}/notes').create();
    final store = await manager.openDirectory(notes.path);
    await store.import('hello.md', utf8.encode('# 手机端验收\n'));
    await manager.select('local');

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    Future<void> waitFor(Finder target) async {
      final deadline = DateTime.now().add(const Duration(seconds: 12));
      while (target.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(target, findsWidgets);
    }

    Future<void> capture(String name) async {
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('android-ui-$name');
    }

    await tester.pumpWidget(StarMdApp(store: local));
    await tester.pumpAndSettle();
    await binding.convertFlutterSurfaceToImage();
    await capture('md');
    for (final tab in ['AI', '我的', 'Git']) {
      await tap(find.text(tab).last);
      if (tab != 'Git') await capture(tab == 'AI' ? 'ai' : 'settings');
    }
    final picker = find.byKey(const ValueKey('git-workspace-picker'));
    await tap(picker);
    await tap(find.text('notes'));
    await waitFor(find.descendant(of: picker, matching: find.text('notes')));
    expect(find.text('Init'), findsOneWidget);
    expect(find.text('Commit'), findsNothing);
    await capture('folder');
    await tap(find.byTooltip('Git 教程'));
    await waitFor(find.text('保存文档并暂存改动'));
    await capture('tutorial');
    await tester.scrollUntilVisible(find.text('与远程仓库同步'), 120);
    final back = MaterialLocalizations.of(tester.element(find.text('Git 教程')))
        .backButtonTooltip;
    await tap(find.byTooltip(back));
    await tap(find.text('Init'));
    expect(find.textContaining(notes.path), findsOneWidget);
    expect(find.text('远程仓库地址（可选）'), findsOneWidget);
    await capture('init');
    await tap(find.text('确认'));
    await waitFor(find.text('notes / main'));
    expect(find.text('Init'), findsNothing);
    await capture('repository');
    await tap(find.text('Add'));
    await tap(
      find.descendant(
        of: find.byKey(const ValueKey('unstaged:hello.md')),
        matching: find.text('Add'),
      ),
    );
    await waitFor(find.byKey(const ValueKey('staged:hello.md')));
    await tap(find.byTooltip(back));
    await tap(find.text('Commit'));
    final fields = find.byType(TextField);
    await waitFor(fields);
    await tester.enterText(fields.at(0), 'Mobile UI');
    await tester.enterText(fields.at(1), 'mobile@example.invalid');
    await tester.enterText(fields.at(2), 'First mobile commit');
    await tap(find.text('确认'));
    await tester.pumpAndSettle();
    final snapshot = await RepositoryService(store)
        .execute(RepositoryCommand.status);
    expect(snapshot.history.single, contains('First mobile commit'));
    expect(snapshot.staged, isEmpty);
    await tester.scrollUntilVisible(find.text('提交历史'), 120);
    await tap(find.text('提交历史'));
    await waitFor(find.textContaining('First mobile commit'));
    await capture('history');
    await tester.pumpWidget(const SizedBox());
  });
}
