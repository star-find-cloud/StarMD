import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

const _name = '幽狼设计文档.md';
const _directory = 'doc / 设计文档 / 敌怪子类设计';
const _path = 'doc/设计文档/敌怪子类设计/$_name';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  for (final brightness in Brightness.values) {
    testWidgets(
      'Git Add shows one name for an empty file in ${brightness.name} mode',
      (tester) async {
        final fixture = await _workspace(tester);
        await tester.runAsync(() async {
          await _document(fixture).create(recursive: true);
        });
        await _openChanges(tester, fixture, brightness: brightness);

        void expectEmptyFile() {
          expect(find.text(_name, findRichText: true), findsOneWidget);
          expect(find.text(_directory, findRichText: true), findsOneWidget);
          expect(find.text('New empty file'), findsOneWidget);
          _expectNoPatchMetadata();
        }

        final unstaged = _change(staged: false);
        final staged = _change(staged: true);
        await _waitFor(tester, unstaged);
        expectEmptyFile();
        await _tap(tester, _cardText(unstaged, 'Stage'));
        await _waitFor(tester, staged);
        expect(unstaged, findsNothing);
        expectEmptyFile();
        await _tap(tester, _cardText(staged, 'Unstage'));
        await _waitFor(tester, unstaged);
        expect(staged, findsNothing);
        expectEmptyFile();
      },
    );
  }

  testWidgets('Git Add previews each version and changes display options', (
    tester,
  ) async {
    const context = '## 行为特征';
    const old = '活动时间为清晨。';
    const indexed = '活动时间为黄昏。';
    const working = '活动时间为夜间。';
    final fixture = await _workspace(tester);
    final repository = RepositoryService(fixture.store);
    await tester.runAsync(() async {
      final document = await _document(fixture).create(recursive: true);
      await document.writeAsString('$context\n$old\n');
      await repository.execute(RepositoryCommand.stage, path: _path);
      await repository.execute(
        RepositoryCommand.commit,
        name: 'Test User',
        email: 'test@example.invalid',
        message: 'Baseline',
      );
      await document.writeAsString('$context\n$indexed\n');
      await repository.execute(RepositoryCommand.stage, path: _path);
      await document.writeAsString('$context\n$working\n');
    });
    await _openChanges(tester, fixture);

    final unstaged = _change(staged: false);
    final staged = _change(staged: true);
    await _waitFor(tester, unstaged);
    await _waitFor(tester, staged);
    expect(_cardText(unstaged, indexed, rich: true), findsOneWidget);
    expect(_cardText(unstaged, working, rich: true), findsOneWidget);
    expect(_cardText(unstaged, old, rich: true), findsNothing);
    expect(_cardText(staged, old, rich: true), findsOneWidget);
    expect(_cardText(staged, indexed, rich: true), findsOneWidget);
    expect(_cardText(staged, working, rich: true), findsNothing);
    for (final card in [unstaged, staged]) {
      expect(_cardText(card, context, rich: true), findsOneWidget);
      expect(_cardText(card, '+'), findsOneWidget);
      expect(_cardText(card, '−'), findsOneWidget);
      expect(_cardText(card, '+1'), findsOneWidget);
      expect(_cardText(card, '−1'), findsOneWidget);
      expect(_cardText(card, '1'), findsOneWidget);
      expect(_cardText(card, '2'), findsNWidgets(2));
    }
    _expectHighlighted(tester, _cardText(unstaged, working), '夜间');
    _expectHighlighted(tester, _cardText(unstaged, indexed), '黄昏');
    _expectNoPatchMetadata();

    final title = _cardText(unstaged, _name);
    await _tap(tester, title);
    expect(_cardText(unstaged, context, rich: true), findsNothing);
    expect(_cardText(unstaged, working, rich: true), findsNothing);
    expect(_cardText(unstaged, '+1'), findsOneWidget);
    expect(_cardText(staged, old, rich: true), findsOneWidget);
    await _tap(tester, title);
    expect(_cardText(unstaged, working, rich: true), findsOneWidget);

    final onlyChanges = find.byKey(const ValueKey('git-only-changes'));
    await _tap(tester, onlyChanges);
    expect(find.text(context, findRichText: true), findsNothing);
    expect(_cardText(unstaged, working, rich: true), findsOneWidget);
    expect(_cardText(staged, old, rich: true), findsOneWidget);
    await _tap(tester, onlyChanges);
    expect(find.text(context, findRichText: true), findsNWidgets(2));

    await _tap(tester, find.byKey(const ValueKey('git-display-options')));
    await _tap(tester, find.byKey(const ValueKey('git-line-numbers')));
    expect(_cardText(unstaged, '2'), findsNothing);
    expect(_cardText(staged, '2'), findsNothing);
    expect(_cardText(unstaged, working, rich: true), findsOneWidget);
    expect(_cardText(staged, context, rich: true), findsOneWidget);
  });
}

Future<IsolatedWorkspace> _workspace(WidgetTester tester) async {
  final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
  addTearDown(fixture.dispose);
  addTearDown(() async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  });
  await tester.runAsync(
    () => RepositoryService(fixture.store).execute(RepositoryCommand.init),
  );
  return fixture;
}

File _document(IsolatedWorkspace fixture) =>
    File('${fixture.store.root.path}/$_path');

Future<void> _openChanges(
  WidgetTester tester,
  IsolatedWorkspace fixture, {
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(
    () => tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        theme: ThemeData(brightness: brightness),
        home: Home(store: fixture.store, onLocale: (_) {}),
      ),
    ),
  );
  await _waitFor(tester, find.text('Git'));
  await _tap(tester, find.text('Git'));
  await _waitFor(tester, find.text('Add'));
  await _tap(tester, find.text('Add'));
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; finder.evaluate().isEmpty && attempt < 50; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsOneWidget);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.runAsync(() => tester.tap(finder));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Finder _change({required bool staged}) =>
    find.byKey(ValueKey('${staged ? 'staged' : 'unstaged'}:$_path'));

Finder _cardText(Finder card, String text, {bool rich = false}) =>
    find.descendant(
      of: card,
      matching: find.text(text, findRichText: rich),
    );

void _expectHighlighted(WidgetTester tester, Finder line, String changedWord) {
  final span = tester.widget<Text>(line).textSpan!;
  final highlighted = StringBuffer();
  span.visitChildren((part) {
    if (part is TextSpan &&
        (part.style?.backgroundColor != null ||
            part.style?.background != null)) {
      highlighted.write(part.text);
    }
    return true;
  });
  expect(highlighted.toString(), changedWord);
}

void _expectNoPatchMetadata() {
  expect(
    find.textContaining(
      RegExp(
        r'^(diff --git |index |new file mode |\+\+\+ |--- |@@ )',
        multiLine: true,
      ),
      findRichText: true,
    ),
    findsNothing,
  );
}
