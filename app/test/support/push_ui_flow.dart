import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/main.dart';

import 'http_git_server.dart';
import 'isolated_workspace.dart';

// Real loopback HTTP inside a Widget test; no external endpoints are used.
class _FixtureHttpOverrides extends HttpOverrides {}

void pushUiTests() {
  testWidgets(
    'Push confirms exact snapshot, cancel sends nothing, success verifies remote',
    (tester) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _FixtureHttpOverrides();
      addTearDown(() => HttpOverrides.global = previous);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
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

      late String before, after, url;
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
        await File('${fixture.store.root.path}/a.md')
            .writeAsString('committed locally\n');
        await git(fixture.store.root.path, ['add', '.']);
        await git(fixture.store.root.path, ['commit', '-m', 'local']);
        after = await git(fixture.store.root.path, ['rev-parse', 'HEAD']);
        return server;
      }))!;
      addTearDown(() => server.close(force: true));
      await tester.runAsync(() async {
        await tester.pumpWidget(StarMdApp(store: fixture.store));
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await tester.pump();
      Future<void> tap(String label) async {
        final finder = find.text(label).last;
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() async {
          await tester.tap(finder);
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tap('Git');
      await tap('Push');
      expect(find.textContaining(url), findsOneWidget);
      expect(find.textContaining(after), findsOneWidget);
      expect(find.textContaining('refs/heads/main'), findsOneWidget);
      await tap('Cancel');
      expect(
        await tester.runAsync(() => git(origin.path, ['rev-parse', 'main'])),
        before,
      );
      await tap('Push');
      await tap('Confirm');
      expect(find.text(url), findsOneWidget);
      await tap('Push');
      for (
        var attempt = 0;
        attempt < 50 &&
            find
                .text('Push completed and remote commit verified.')
                .evaluate()
                .isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.text('Push completed and remote commit verified.'),
        findsOneWidget,
      );
      expect(
        await tester.runAsync(() => git(origin.path, ['rev-parse', 'main'])),
        after,
      );
      expect(
        await tester.runAsync(() => git(origin.path, ['show', 'main:a.md'])),
        'committed locally',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
