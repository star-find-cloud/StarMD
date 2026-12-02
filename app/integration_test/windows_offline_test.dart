import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows secondary click edits the targeted table header cell', (
    tester,
  ) async {
    final workspace = await IsolatedWorkspace.create();
    addTearDown(workspace.dispose);
    final store = workspace.store;
    const original = '| A | B |\r\n| --- | --- |\r\n| x | y |';
    await store.import('table.md', utf8.encode(original));
    await tester.pumpWidget(StarMdApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('table.md').first);
    await tester.pumpAndSettle();
    final surface = find.byType(LiveDocumentEditor);
    final c = tester.widget<LiveDocumentEditor>(surface).controller;
    final rect = tester.getRect(surface);
    for (final (en, zh, expected) in [
      (
        'Insert row above',
        '向上添加一行',
        '|  |  |\r\n| --- | --- |\r\n| A | B |\r\n| x | y |',
      ),
      (
        'Insert row below',
        '向下添加一行',
        '| A | B |\r\n| --- | --- |\r\n|  |  |\r\n| x | y |',
      ),
      (
        'Insert column to the left',
        '向左添加一列',
        '| A |  | B |\r\n| --- | --- | --- |\r\n| x |  | y |',
      ),
      (
        'Insert column to the right',
        '向右添加一列',
        '| A | B |  |\r\n| --- | --- | --- |\r\n| x | y |  |',
      ),
      ('Delete this row', '删除该行', '| x | y |\r\n| --- | --- |'),
      ('Delete this column', '删除该列', '| A |\r\n| --- |\r\n| x |'),
    ]) {
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.down(rect.topLeft + Offset(rect.width * .75, 23));
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
      final action = find.byWidgetPredicate(
        (w) => w is Text && [en, zh].contains(w.data),
      );
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(c.source.session.text, expected, reason: en);
      final save = find.byWidgetPredicate(
        (w) => w is Text && ['Save', '保存'].contains(w.data),
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect((await store.open('table.md')).text, expected);
      c.input.command(const live.Undo());
      await tester.pumpAndSettle();
      expect(c.source.session.text, original);
    }
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Windows native workspace, editor, safe save and Git index', (
    tester,
  ) async {
    final workspace = (await filesChannel.invokeMethod<String>('root'))!;
    expect(workspace, endsWith(r'\StarMD\workspace'));
    // Reading the native root is allowed; tests must never create or write it.
    final isolated = await IsolatedWorkspace.create();
    addTearDown(isolated.dispose);
    final store = isolated.store;
    final root = store.root;
    const original = '# Windows\r\n中文\r\n';
    final path = await store.import('测试.md', [
      239,
      187,
      191,
      ...utf8.encode(original),
    ]);
    await tester.pumpWidget(StarMdApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text(path).first);
    await tester.pumpAndSettle();
    final surface = find.byType(LiveDocumentEditor);
    expect(surface, findsOneWidget);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.down(tester.getTopLeft(surface) + const Offset(24, 24));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
    Finder label(String en, String zh) =>
        find.byWidgetPredicate((w) => w is Text && [en, zh].contains(w.data));
    expect(label('Table', '表格'), findsOneWidget);
    expect(label('Quote', '引用'), findsOneWidget);
    await tester.tap(label('Code block', '代码块'));
    await tester.pumpAndSettle();
    final languageField = tester.widget<EditableText>(
      find.byType(EditableText),
    );
    expect(languageField.focusNode.hasPrimaryFocus, isTrue);
    await tester.tap(find.text('JavaScript'));
    await tester.pumpAndSettle();
    await tester.tap(label('Save', '保存'));
    await tester.pumpAndSettle();
    final doc = await store.open(path);
    expect(doc.hasBom, isTrue);
    expect(doc.text, contains('```javascript\r\n\r\n```'));
    expect(doc.text, contains('中文\r\n'));
    final git = RepositoryService(store);
    await git.execute(RepositoryCommand.init);
    await git.execute(RepositoryCommand.stage, path: path);
    doc.edit('${doc.text}worktree only');
    await store.save(doc);
    final result = await git.execute(
      RepositoryCommand.commit,
      name: 'StarMD Test',
      email: 'test@example.invalid',
      message: 'desktop offline',
    );
    expect(result.history, hasLength(1));
    expect(result.unstaged, contains(path));
    final committed = await Process.run('git', [
      '-C',
      root.path,
      'show',
      'HEAD:$path',
    ], stdoutEncoding: utf8);
    expect(committed.exitCode, 0);
    expect(committed.stdout, contains('```'));
    expect(committed.stdout, isNot(contains('worktree only')));
    await tester.pumpWidget(const SizedBox());
  });
}
