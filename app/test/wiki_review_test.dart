import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';
import 'package:starmd/wiki/wiki_store.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';
import 'wiki_workspace_test.dart' show wikiTestGit;

Future<void> wikiUiStep(
  WidgetTester tester,
  Future<void> Function() action,
) async {
  await tester.runAsync(() async {
    await action();
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await tester.pump(const Duration(milliseconds: 350));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> wikiTap(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20 && finder.evaluate().isEmpty; i++) {
    await wikiUiStep(tester, () async {});
    if (i > 1 && find.byType(ListView).evaluate().isNotEmpty) {
      await tester.drag(find.byType(ListView).last, const Offset(0, -280));
      await tester.pump(const Duration(milliseconds: 250));
    }
  }
  expect(
    finder,
    findsWidgets,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .join(" "),
  );
  final target = finder.last;
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 200));
  await wikiUiStep(tester, () => tester.tap(target));
}

void wikiReviewTests() {
  testWidgets(
    'Git Wiki screen cancels, edits decision, applies and verifies actual index',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final f = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(f.dispose);
      final pair = (await tester.runAsync(
        () => divergentWiki(f.store, f.container),
      ))!;
      final file = await tester.runAsync(
        () => f.store.resolve(wikiSnapshotPath, markdownOnly: false),
      );
      final before = await tester.runAsync(file!.readAsBytes);
      Future<void> tap(String label) => wikiTap(tester, find.text(label));
      await wikiUiStep(
        tester,
        () => tester.pumpWidget(StarMdApp(store: f.store)),
      );
      await tap('Git');
      await tap('Wiki knowledge base');
      await tap('Review Wiki merge');
      await tap('Cancel');
      expect(await tester.runAsync(file.readAsBytes), before);
      await tap('Review Wiki merge');
      await tap('Keep incoming');
      await tester.runAsync(() async {
        await File('${f.store.root.path}/rules.md')
            .writeAsString('\n\nException', mode: FileMode.append);
      });
      await tap('Apply and stage the result');
      for (
        var n = 0;
        n < 10 &&
            find
                .text('Merge inputs changed. Prepare a fresh review.')
                .evaluate()
                .isEmpty;
        n++
      ) {
        await wikiUiStep(tester, () async {});
      }
      expect(
        find.text('Merge inputs changed. Prepare a fresh review.'),
        findsOneWidget,
      );
      expect(await tester.runAsync(file.readAsBytes), before);
      await tap('Review Wiki merge');
      await tap('Keep incoming');
      await tap('Edit claim');
      await tester.enterText(find.byType(TextField).last, 'reviewed 25');
      await tap('Confirm');
      await tap('Apply and stage the result');
      for (
        var i = 0;
        i < 20 && find.text('Merge applied and staged').evaluate().isEmpty;
        i++
      ) {
        await wikiUiStep(tester, () async {});
      }
      expect(
        find.text('Merge applied and staged'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      final result = await tester.runAsync(pair.ours.relations);
      expect(result!.single.claim, 'reviewed 25');
      expect(
        await tester.runAsync(
          () => wikiTestGit(f.store.root, ['ls-files', '-u']),
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

void main() {
  wikiReviewTests();
}
