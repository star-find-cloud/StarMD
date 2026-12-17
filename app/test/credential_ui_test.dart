import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/credentials/git_accounts.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/ui/git_accounts_page.dart';
import 'package:starmd/ui/git_remote_settings.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'git_accounts_page_test.dart' show settle, tap;
import 'support/isolated_workspace.dart';

const repo = 'https://git.example.invalid/alpha.git';
const other = 'https://git.example.invalid/beta.git';

void main() {
  late IsolatedWorkspace fixture;
  late GitAccounts accounts;
  late GitRemoteSession session;
  late GitAccount personal;

  Future<void> git(List<String> args) async {
    final result = await Process.run('git', [
      '-C',
      fixture.store.root.path,
      ...args,
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
  }

  Future<GitAccount> add(String name) => accounts.save(
    name: name,
    user: name.toLowerCase(),
    host: 'git.example.invalid',
    protocol: RemoteProtocol.https,
    secret: RemoteAccess(username: name.toLowerCase(), password: 'SYNTHETIC'),
  );
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    accounts = GitAccounts(
      fixture.container,
      CredentialVault(MemoryCredentialStore()),
    );
    await accounts.load();
    personal = await add('Personal');
    session = GitRemoteSession(
      project: 'demo',
      projectLabel: (id) => id,
      remote: RemoteRepositoryService(fixture.store),
      accounts: accounts,
    );
    await git(['init', '-b', 'main']);
    await git(['remote', 'add', 'origin', repo]);
    await git(['remote', 'add', 'backup', other]);
    await git(['config', 'branch.main.remote', 'origin']);
    await git(['config', 'branch.main.merge', 'refs/heads/main']);
  });
  tearDown(() async {
    accounts.dispose();
    await fixture.dispose();
  });

  Future<void> open(WidgetTester t) async {
    final settings = await t.runAsync(session.remote.settings);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<bool>(
                  builder: (_) =>
                      GitRemoteEditor(session: session, settings: settings!),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tap(t, 'open');
  }

  Future<void> action(WidgetTester t, String key) async {
    final finder = find.byKey(ValueKey(key));
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await settle(t);
  }

  testWidgets(
    'connection test demands confirmation, only Save binds the unique account to the exact URL',
    (t) async {
      await open(t);
      expect(find.text('Personal'), findsOneWidget);
      expect(find.textContaining('preselected'), findsOneWidget);
      expect(accounts.bindings, isEmpty);
      await action(t, 'remote-test');
      expect(find.byType(GitAccountPicker), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(accounts.bindings, isEmpty);
      await action(t, 'remote-save');
      expect(accounts.binding('demo', 'origin', repo)!.accountId, personal.id);
      await open(t);
      await t.enterText(find.byKey(const ValueKey('remoteUrl')), other);
      await t.pumpAndSettle();
      expect(find.textContaining('preselected'), findsOneWidget);
      expect(accounts.binding('demo', 'origin', other), isNull);
      await action(t, 'remote-fetch-account');
      await tap(t, 'Anonymous access');
      await action(t, 'remote-save');
      expect(accounts.binding('demo', 'origin', repo), isNull);
      expect(accounts.binding('demo', 'origin', other)!.accountId, isNull);
      expect((await t.runAsync(session.remote.settings))!.selected!.url, other);
    },
  );

  testWidgets(
    'switching remote with multiple choices requires a selection and preserves origin',
    (t) async {
      final work = await t.runAsync(() => add('Work'));
      await t.runAsync(
        () => accounts.bind('demo', 'origin', repo, personal.id),
      );
      await open(t);
      await action(t, 'remote-switch');
      final backup = find.textContaining('backup ·');
      await tap(t, t.widget<Text>(backup).data!);
      expect(find.text('Choose Git credential'), findsOneWidget);
      await action(t, 'remote-save');
      expect(find.text('Work'), findsOneWidget);
      expect(accounts.bindings, hasLength(1));
      await tap(t, 'Work');
      expect(accounts.binding('demo', 'backup', other)!.accountId, work!.id);
      expect(accounts.binding('demo', 'origin', repo)!.accountId, personal.id);
      expect((await t.runAsync(session.remote.settings))!.current, 'backup');
    },
  );

  testWidgets('independent push and fetch URLs keep separate choices', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 720);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.runAsync(() async {
      await git(['remote', 'set-url', '--push', 'origin', other]);
      await accounts.bind('demo', 'origin', repo, null);
      await accounts.bind('demo', 'origin', other, personal.id);
      await accounts.markInvalid(accounts.binding('demo', 'origin', other)!);
    });
    await open(t);
    expect(find.text('Anonymous access'), findsOneWidget);
    expect(find.text('Credential needs attention'), findsOneWidget);
    await tap(t, 'Update credential · Personal');
    final fields = find.descendant(
      of: find.byType(GitAccountEditor),
      matching: find.byType(TextField),
    );
    await t.enterText(fields.last, 'synthetic replacement');
    await tap(t, 'Save changes');
    await action(t, 'remote-save');
    expect(accounts.binding('demo', 'origin', repo)!.accountId, isNull);
    final link = accounts.binding('demo', 'origin', other)!;
    expect(link.invalid, isFalse);
    expect(link.accountId, personal.id);
    expect(
      (await t.runAsync(() => accounts.access(link)))!.password,
      'synthetic replacement',
    );
    expect(
      (await t.runAsync(session.remote.settings))!.selected!.pushUrl,
      other,
    );
  });

  testWidgets(
    'a concurrent catalog update is never overwritten by a settings save',
    (t) async {
      await open(t);
      final second = GitAccounts(
        fixture.container,
        CredentialVault(MemoryCredentialStore()),
      );
      addTearDown(second.dispose);
      await t.runAsync(() => second.bind('demo', 'origin', repo, null));
      await action(t, 'remote-save');
      expect(find.textContaining('access selection was not'), findsOneWidget);
      await t.runAsync(accounts.load);
      expect(accounts.binding('demo', 'origin', repo)!.accountId, isNull);
    },
  );

  testWidgets(
    'clone selection is local to the draft and resets when only the path changes',
    (t) async {
      await t.runAsync(() => add('Work'));
      GitCloneRequest? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await session.clone(context, {});
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tap(t, 'open');
      final field = find.byKey(const ValueKey('remoteUrl'));
      await t.enterText(
        field,
        'https://user:synthetic@git.example.invalid/repo',
      );
      await t.pumpAndSettle();
      await action(t, 'remote-save');
      expect(find.byType(GitRemoteEditor), findsOneWidget);
      expect(result, isNull);
      await t.enterText(field, repo);
      await t.pumpAndSettle();
      await action(t, 'remote-fetch-account');
      await tap(t, 'Work');
      await t.enterText(field, other);
      await t.pumpAndSettle();
      expect(find.text('Work'), findsNothing);
      await action(t, 'remote-save');
      await tap(t, 'Personal');
      expect(result, (name: 'beta', url: other, accountId: personal.id));
      expect(accounts.bindings, isEmpty);
    },
  );
}
