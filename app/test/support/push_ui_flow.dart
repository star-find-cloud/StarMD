import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/main.dart';

import 'http_git_server.dart';
import 'isolated_workspace.dart';

// Real loopback HTTP inside a Widget test; no external endpoints are used.
class _FixtureHttpOverrides extends HttpOverrides {}

void pushUiTests() {
  testWidgets(
    'Push previews commits, rejects a stale target and sends only reviewed commits',
    (tester) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _FixtureHttpOverrides();
      addTearDown(() => HttpOverrides.global = previous);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final pushEntry = find.byWidgetPredicate(
        (widget) =>
            widget is ListTile &&
            widget.onTap != null &&
            widget.title is Text &&
            (widget.title as Text).data == 'Push',
        description: 'enabled Git Push entry',
      );
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      Future<String> git(String root, List<String> args) async {
        final result = await Process.run('git', [
          '-c',
          'user.name=Synthetic',
          '-c',
          'user.email=test@example.invalid',
          '-c',
          'commit.gpgSign=false',
          '-c',
          'core.autocrlf=false',
          '-C',
          root,
          ...args,
        ]);
        expect(result.exitCode, 0, reason: 'Synthetic Git ${args.first}');
        return (result.stdout as String).trim();
      }

      late String before, first, after, url;
      final root = fixture.store.root.path;
      final origin = Directory('${fixture.container.path}/origin.git');
      final server = (await tester.runAsync(() async {
        final seed = await Directory('${fixture.container.path}/seed').create();
        await git(seed.path, ['init', '-b', 'main']);
        await File('${seed.path}/a.md').writeAsString('initial\n');
        await git(seed.path, ['add', '.']);
        await git(seed.path, ['commit', '-m', 'initial']);
        await git(seed.path, ['clone', '--bare', seed.path, origin.path]);
        await git(origin.path, ['config', 'http.receivepack', 'true']);
        before = await git(origin.path, ['rev-parse', 'main']);
        final backend =
            '${await git(seed.path, ['--exec-path'])}/git-http-backend.exe';
        final server = await startGitHttpServer(
          root: fixture.container,
          backend: backend,
        );
        url = 'http://127.0.0.1:${server.port}/origin.git';
        await RemoteRepositoryService(fixture.store)
            .clone(url, const RemoteAccess());
        await git(root, ['remote', 'rename', 'origin', 'upstream']);
        await git(root, ['branch', '-m', 'review']);
        final file = File('$root/a.md');
        await file.writeAsString('first revision\n');
        await File('$root/b.md').writeAsString('second document\n');
        await git(root, ['add', '.']);
        await git(root, ['commit', '-m', 'Create documentation']);
        first = await git(root, ['rev-parse', 'HEAD']);
        await file.writeAsString('published revision\n');
        await git(root, ['commit', '-am', 'Update documentation']);
        after = await git(root, ['rev-parse', 'HEAD']);
        await file.writeAsString('staged revision\n');
        await git(root, ['add', 'a.md']);
        await file.writeAsString('working revision\n');
        final other = '${fixture.container.path}/other';
        await git(root, ['clone', '--local', origin.path, other]);
        for (var i = 0; i < 12; i++) {
          await git(other, ['commit', '--allow-empty', '-m', 'other $i']);
        }
        await WorkspaceManager(fixture.store)
            .openDirectory(other, activate: false);
        return server;
      }))!;
      addTearDown(() => server.close(force: true));

      Future<void> waitFor(Finder finder) async {
        await tester.pump(const Duration(milliseconds: 400));
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsWidgets);
      }

      Future<void> tap(Finder finder) async {
        await waitFor(finder);
        if (finder.hitTestable().evaluate().isEmpty) {
          await tester.ensureVisible(finder);
        }
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => tester.tap(finder));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      Finder keyed(String name) => find.byKey(ValueKey(name));
      Future<void> expectBadge(String? count) async {
        await waitFor(pushEntry);
        final badge = find.descendant(
          of: pushEntry,
          matching: keyed('push-count'),
        );
        if (count == null) {
          expect(badge, findsNothing);
        } else {
          final number = tester.widget<Text>(badge);
          expect(number.data, count);
          expect(
            number.semanticsLabel,
            '$count ${count == "1" ? "commit" : "commits"} to push',
          );
          final arrow = find.descendant(
            of: pushEntry,
            matching: find.byIcon(Icons.chevron_right),
          );
          expect(
            tester.getCenter(badge).dx,
            lessThan(tester.getCenter(arrow).dx),
          );
          final decoration =
              tester.widget<Container>(keyed('push-badge')).decoration!
                  as BoxDecoration;
          expect(decoration.color, isNot(number.style!.color));
        }
      }

      Finder line(String content) =>
          find.textContaining(content, findRichText: true);

      await tester.runAsync(() async {
        await tester.pumpWidget(StarMdApp(store: fixture.store));
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await tester.pump();
      await tap(find.text('Git').last);
      await expectBadge('2');
      await tap(pushEntry);
      await waitFor(find.text('Push 2 commits'));
      expect(find.text('Confirm'), findsNothing);
      expect(line(url), findsNothing);
      expect(line('refs/'), findsNothing);
      expect(find.text('review'), findsOneWidget);
      expect(find.text('upstream: main'), findsOneWidget);
      expect(line(first.substring(0, 7)), findsWidgets);
      expect(line(after.substring(0, 7)), findsWidgets);
      expect(line('published revision'), findsWidgets);
      expect(line('staged revision'), findsNothing);
      expect(line('working revision'), findsNothing);
      expect(line('second document'), findsNothing);

      final file = keyed('push-file-$after-a.md');
      await tap(file);
      expect(line('published revision'), findsNothing);
      await tap(find.text('Expand all'));
      expect(line('published revision'), findsWidgets);
      await tester.scrollUntilVisible(
        line('second document'),
        180,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(line('second document'), findsWidgets);
      await tap(find.text('Back to commits'));
      await tap(find.text('Collapse all'));
      expect(line('second document'), findsNothing);
      await tap(keyed('push-commit-$first'));
      await tester.pumpAndSettle();
      expect(keyed('push-group-$first').hitTestable(), findsOneWidget);
      expect(line('second document'), findsWidgets);
      expect(line('published revision'), findsNothing);

      await tap(keyed('push-back'));
      await expectBadge('2');
      expect(
        await tester.runAsync(() => git(origin.path, ['rev-parse', 'main'])),
        before,
      );
      await tap(pushEntry);
      await waitFor(find.text('Push 2 commits'));

      // Another client advances the target after the preview was rendered.
      await tester.runAsync(
        () => git(origin.path, ['fetch', root, '$first:refs/heads/main']),
      );
      await tap(keyed('push-send'));
      await waitFor(find.text('Retry'));
      expect(line('The branch, commit or remote changed.'), findsWidgets);
      expect(
        await tester.runAsync(() => git(origin.path, ['rev-parse', 'main'])),
        first,
      );
      await tap(find.text('Retry'));
      await waitFor(find.text('Push 1 commit'));
      expect(keyed('push-commit-$first'), findsNothing);
      expect(keyed('push-commit-$after'), findsOneWidget);

      // The verified preview supersedes the stale tracker without mutating it.
      await tap(keyed('push-back'));
      await expectBadge('1');
      await tap(pushEntry);
      await waitFor(find.text('Push 1 commit'));
      await tap(keyed('push-send'));
      await waitFor(find.text('Push completed and remote commit verified.'));
      expect(
        await tester.runAsync(() => git(origin.path, ['rev-parse', 'main'])),
        after,
      );
      expect(
        await tester.runAsync(() => git(origin.path, ['show', 'main:a.md'])),
        'published revision',
      );
      expect(
        await tester.runAsync(() => git(root, ['show', ':a.md'])),
        'staged revision',
      );
      expect(
        await tester.runAsync(() => File('$root/a.md').readAsString()),
        'working revision\n',
      );
      await tap(keyed('push-return'));
      await expectBadge(null);
      await tap(pushEntry);
      await waitFor(find.text('The remote already has this commit.'));
      expect(keyed('push-send'), findsNothing);

      await tap(keyed('push-return'));
      await expectBadge(null);
      await tap(find.text('Commit'));
      await waitFor(find.text('Confirm'));
      await tester.enterText(find.byType(TextField).at(0), 'Synthetic');
      await tester.enterText(
        find.byType(TextField).at(1),
        'ui@example.invalid',
      );
      await tester.enterText(find.byType(TextField).at(2), 'Next revision');
      await tap(find.text('Confirm'));
      // No manual refresh or page change after Commit.
      await waitFor(keyed('push-count'));
      await expectBadge('1');
      await tester.runAsync(() async {
        await git(root, ['commit', '--allow-empty', '-m', 'Another']);
        await git(root, ['commit', '--allow-empty', '-m', 'Third']);
      });
      await tap(find.byIcon(Icons.more_horiz).first);
      await tap(find.text('Refresh'));
      await expectBadge('3');
      await tap(pushEntry);
      await waitFor(find.text('Push 3 commits'));
      await tap(keyed('push-theme'));
      await waitFor(find.byIcon(Icons.light_mode_outlined));
      await tap(keyed('push-back'));
      await expectBadge('3');
      await tap(keyed('git-workspace-picker'));
      await tap(find.widgetWithText(ListTile, 'other'));
      await waitFor(find.text('other / main'));
      await expectBadge('12');
      await tap(keyed('git-workspace-picker'));
      await tap(find.widgetWithText(ListTile, 'Local documents'));
      await waitFor(find.text('Local documents / review'));
      await expectBadge('3');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
