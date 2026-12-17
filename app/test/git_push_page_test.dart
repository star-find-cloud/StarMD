import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/credentials/git_accounts.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/ui/git_push_page.dart';
import 'package:starmd/ui/git_remote_settings.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/isolated_workspace.dart';

class _Remote extends Fake implements RemoteRepositoryService {
  String url = 'http://git.example.invalid/team/docs.git';
  final usernames = <String>[];
  bool authRequired = false;
  bool missingUpstream = false;
  final sent = Completer<PushOutcome>();
  int sends = 0;

  @override
  Future<PushPlan> preparePush() async {
    if (missingUpstream) throw const AppError(AppErrorCode.missingUpstream);
    return PushPlan(
      'publish',
      url,
      'refs/heads/local/draft',
      'refs/heads/review/documents',
      '123456789abcdef',
    );
  }

  @override
  Future<PushPreview> previewPush(PushPlan plan, RemoteAccess access) async {
    usernames.add(access.username);
    if (authRequired && access.password != 'synthetic') {
      throw const AppError(AppErrorCode.remoteAuthenticationFailed);
    }
    return PushPreview(
      plan: plan,
      remoteCommit: null,
      commits: [
        PushCommit(
          oid: plan.commit,
          title: 'Review changes',
          time: DateTime.now(),
          files: {
            'folder/long-name-for-a-narrow-window.md': (
              kind: FileChangeKind.modified,
              binary: false,
              additions: 1,
              deletions: 0,
              lines: [
                (
                  number: 1,
                  text: 'added',
                  kind: ChangeLineKind.addition,
                  highlights: [],
                ),
                (
                  number: 12346,
                  text: 'after a hunk gap',
                  kind: ChangeLineKind.context,
                  highlights: [],
                ),
              ],
            ),
            'image.bin': (
              kind: FileChangeKind.added,
              binary: true,
              lines: [],
              additions: 0,
              deletions: 0,
            ),
          },
        ),
      ],
    );
  }

  @override
  Future<PushOutcome> push(
    PushPlan plan,
    RemoteAccess access, {
    PushPreview? reviewed,
  }) {
    expect(reviewed!.plan, same(plan));
    sends++;
    return sent.future;
  }
}

Future<GitAccounts> _open(
  WidgetTester tester,
  _Remote remote, {
  String? secret,
}) async {
  final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
  addTearDown(fixture.dispose);
  final vault = CredentialVault(MemoryCredentialStore());
  final accounts = (await tester.runAsync(
    () async => GitAccounts(fixture.container, vault),
  ))!;
  if (secret != null) {
    await tester.runAsync(() async {
      final setup = GitAccounts(fixture.container, vault);
      final account = await setup.save(
        name: 'Work',
        host: 'git.example.invalid',
        protocol: RemoteProtocol.https,
        user: 'tester',
        secret: RemoteAccess(username: 'tester', password: secret),
      );
      await setup.bind('demo', 'publish', remote.url, account.id);
      setup.dispose();
      await accounts.load();
    });
  }
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 760);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(
    () => tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fr'),
        theme: ThemeData.dark(),
        home: GitPushPage(
          workspace: 'workspace',
          session: GitRemoteSession(
            project: 'demo',
            projectLabel: (id) => id,
            remote: remote,
            accounts: accounts,
          ),
          onTheme: (_) async {},
        ),
      ),
    ),
  );
  for (var i = 0; i < 60; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  await tester.pumpAndSettle();
  return accounts;
}

void main() {
  testWidgets(
    'narrow preview keeps the action fixed, shows both line numbers and prevents repeated sends',
    (tester) async {
      final remote = _Remote();
      await _open(tester, remote);
      final send = find.byKey(const ValueKey('push-send'));
      final position = tester.getCenter(send);
      expect(find.text('Push 1 commit'), findsOneWidget);
      expect(find.textContaining('2 files'), findsOneWidget);
      await tester.ensureVisible(find.text('Expand all'));
      await tester.tap(find.text('Expand all'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('New binary file'));
      await tester.pumpAndSettle();
      expect(find.text('12345'), findsOneWidget);
      expect(find.text('12346'), findsOneWidget);
      expect(tester.getCenter(send), position);
      await tester.tap(send);
      await tester.pump();
      expect(find.text('Pushing…'), findsOneWidget);
      await tester.tap(send);
      await tester.pump();
      expect(remote.sends, 1);
      remote.sent.complete(PushOutcome.pushed);
      await tester.pumpAndSettle();
      expect(find.text('1 commit → publish: review/documents'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'restart loads the exact binding before preview without an anonymous probe',
    (tester) async {
      final remote = _Remote()
        ..url = 'https://git.example.invalid/team/docs.git'
        ..authRequired = true;
      await _open(tester, remote, secret: 'synthetic');
      expect(remote.usernames, ['tester']);
      expect(find.text('Push 1 commit'), findsOneWidget);
      expect(remote.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rejected credentials lead to recovery and retain the association',
    (tester) async {
      final remote = _Remote()
        ..url = 'https://git.example.invalid/team/docs.git'
        ..authRequired = true;
      final accounts = await _open(tester, remote, secret: 'expired');
      for (var i = 0; i < 40 && find.text('Work').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(remote.usernames, ['tester']);
      expect(accounts.bindings.single.invalid, isTrue);
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Use a different account'), findsOneWidget);
      expect(find.textContaining(remote.url), findsNothing);
      expect(remote.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('missing upstream can be corrected without leaving the page', (
    tester,
  ) async {
    final remote = _Remote()..missingUpstream = true;
    await _open(tester, remote);
    expect(find.textContaining('no usable upstream'), findsOneWidget);
    expect(find.byKey(const ValueKey('push-send')), findsNothing);
    remote.missingUpstream = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Push 1 commit'), findsOneWidget);
  });
}
