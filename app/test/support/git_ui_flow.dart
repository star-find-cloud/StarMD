import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/main.dart';

import 'isolated_workspace.dart';

/// Shared, real UI flow for host widgets and the Windows Debug native runner.
Future<void> gitUiFlow(WidgetTester tester, {String? restartEvidence}) async {
  final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
  var retain = false;
  addTearDown(() async {
    if (!retain) await fixture.dispose();
  });
  tester.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  if (!tester.testTextInput.isRegistered) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  Future<void> io(Future<void> Function() action) async {
    await tester.runAsync(() async {
      await action();
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> click(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await io(() => tester.tap(finder));
  }

  Future<void> back() => io(tester.pageBack);
  Future<String> git(List<String> args) async =>
      (await tester.runAsync(() async {
        final result = await Process.run('git', [
          '-C',
          fixture.store.root.path,
          ...args,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return result.stdout as String;
      }))!;

  // Inject only the picker contract. Native chooser clicks have separate
  // acceptance; this flow exercises the import/editor/Git application UI.
  await tester.runAsync(
    () => fixture.store.import('offline.md', utf8.encode('original\r\n')),
  );
  final original = (await tester.runAsync(
    () => fixture.store.resolve('offline.md'),
  ))!;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(filesChannel, (
    call,
  ) async {
    if (call.method == 'pick') {
      return {'name': 'offline.md', 'path': original.path};
    }
    throw MissingPluginException();
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      filesChannel,
      null,
    ),
  );
  addTearDown(() async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  });
  await io(() => tester.pumpWidget(StarMdApp(store: fixture.store)));
  await click(find.byTooltip('Import document'));
  await click(find.text('Local import'));
  final source = tester
      .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
      .controller
      .source;
  Future<void> replaceDocument(String text) async {
    await io(
      () => tester.tapAt(
        tester.getTopLeft(find.byType(LiveDocumentEditor)) +
            const Offset(24, 18),
      ),
    );
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await io(() async {
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
    });
    expect(source.text, text);
  }

  await replaceDocument('snapshot A\n');
  await click(find.text('Save'));
  await back();
  await click(find.text('Git'));
  await click(find.text('Init'));
  expect(find.textContaining(fixture.store.root.path), findsOneWidget);
  await click(find.text('Cancel'));
  expect(
    await tester.runAsync(
      () => Directory('${fixture.store.root.path}/.git').exists(),
    ),
    isFalse,
  );
  await click(find.text('Init'));
  await click(find.text('Confirm'));
  // Make byte expectations deterministic without touching global Git settings.
  await git(['config', 'core.autocrlf', 'false']);
  // Init completes on a worker, then the page refreshes its status.
  for (
    var attempt = 0;
    attempt < 12 && find.text('Commit').evaluate().isEmpty;
    attempt++
  ) {
    await io(() async {});
  }
  await click(find.text('Commit'));
  expect(find.text('There are no staged changes to commit.'), findsOneWidget);
  expect(find.byType(TextField), findsNothing);
  // Advance the host's fake clock past the transient no-staged-change snackbar.
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 350));
  await click(find.text('Add'));
  Finder action(bool staged) => find.descendant(
    of: find.byKey(ValueKey('${staged ? 'staged' : 'unstaged'}:offline.md')),
    matching: find.byType(TextButton),
  );
  await click(action(false));
  await click(action(true));
  expect(await git(['diff', '--cached']), isEmpty);
  await click(action(false));
  expect(await git(['show', ':offline.md']), 'snapshot A\r\n');
  await back();
  await click(find.text('MD'));
  await click(find.text('offline.md').first);
  await replaceDocument('worktree B\n');
  await click(find.text('Save'));
  await back();
  await click(find.text('Git'));
  await click(find.text('Commit'));
  await click(find.text('Confirm'));
  expect(
    find.text('Enter your name, email and a commit message.'),
    findsOneWidget,
  );
  expect(find.byType(TextField), findsNWidgets(3));
  await tester.enterText(find.byType(TextField).at(0), 'Synthetic User');
  await tester.enterText(find.byType(TextField).at(1), 'test@example.invalid');
  await tester.enterText(find.byType(TextField).at(2), 'UI index snapshot');
  final confirmationPoint = tester.getCenter(find.text('Confirm'));
  await io(() async {
    await tester.tapAt(confirmationPoint);
    await tester.tapAt(confirmationPoint);
  });
  expect(await git(['show', 'HEAD:offline.md']), 'snapshot A\r\n');
  expect(await git(['status', '--porcelain=v1']), contains(' M offline.md'));
  expect(await git(['diff', '--cached']), isEmpty);
  expect(await git(['diff']), contains('+worktree B'));
  expect(await git(['rev-list', '--count', 'HEAD']), '1\n');
  expect(
    (await git(['rev-list', '--parents', '-1', 'HEAD'])).trim().split(' '),
    hasLength(1),
  );
  await git(['fsck', '--full']);
  await tester.pumpWidget(const SizedBox());
  await io(() => tester.pumpWidget(StarMdApp(store: fixture.store)));
  await click(find.text('Git'));
  await tester.scrollUntilVisible(find.text('History'), 180);
  await click(find.text('History'));
  expect(find.textContaining('UI index snapshot'), findsOneWidget);
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox());
  if (restartEvidence != null) {
    await tester.runAsync(
      () =>
          File('$restartEvidence/git-restart-target.txt')
              .writeAsString(fixture.store.root.path),
    );
    retain = true;
  }
}
