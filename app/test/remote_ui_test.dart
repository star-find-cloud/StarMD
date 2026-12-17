import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/credentials/git_accounts.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/git_accounts_page.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/http_git_server.dart';
import 'support/isolated_workspace.dart';

class _LocalHttp extends HttpOverrides {
  SecurityContext? trusted;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(trusted ?? context);
}

void main() {
  for (final authenticated in [false, true]) {
    testWidgets(
      'Git import binds only after cloning the loopback repository (authenticated: $authenticated)',
      (t) async {
        final prior = HttpOverrides.current;
        final http = _LocalHttp();
        HttpOverrides.global = http;
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = (await t.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        final requests = <bool>[];
        final server = (await t.runAsync(() async {
          final root = fixture.container;
          Future<String> git(List<String> args) async {
            final result = await Process.run('git', [
              '-C',
              root.path,
              '-c',
              'user.name=Synthetic',
              '-c',
              'user.email=test@example.invalid',
              '-c',
              'commit.gpgSign=false',
              ...args,
            ]);
            expect(result.exitCode, 0, reason: result.stderr.toString());
            return result.stdout.toString().trim();
          }

          await git(['init', '-b', 'main', 'seed']);
          await File('${root.path}/seed/cloned.md')
              .writeAsString('# Synthetic\n');
          await git(['-C', 'seed', 'add', 'cloned.md']);
          await git(['-C', 'seed', 'commit', '-m', 'seed']);
          await git(['clone', '--bare', 'seed', 'example.git']);
          final exec = await git(['--exec-path']);
          SecurityContext? tls;
          if (authenticated) {
            final generated = await Process.run('python', [
              'test/support/tls_certificate.py',
              root.path,
            ]);
            expect(
              generated.exitCode,
              0,
              reason: 'Synthetic loopback certificate',
            );
            tls = SecurityContext()
              ..useCertificateChain('${root.path}/server.pem')
              ..usePrivateKey('${root.path}/server-key.pem');
            http.trusted = SecurityContext(withTrustedRoots: false)
              ..setTrustedCertificates('${root.path}/ca.pem');
          }
          return startGitHttpServer(
            tls: tls,
            authenticated: authenticated,
            root: root,
            backend:
                '$exec/git-http-backend${Platform.isWindows ? ".exe" : ""}',
            observe: (header) => requests.add(header != null),
          );
        }))!;
        addTearDown(() => server.close(force: true));
        final url =
            '${authenticated ? "https" : "http"}://127.0.0.1:${server.port}/example.git';
        final vault = CredentialVault(MemoryCredentialStore());
        t.platformDispatcher.localesTestValue = const [Locale('zh')];
        addTearDown(t.platformDispatcher.clearLocalesTestValue);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(360, 780);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        Future<void> until(bool Function() done) async {
          for (var i = 0; i < 250; i++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 30)),
            );
            await t.pump(const Duration(milliseconds: 60));
            if (done()) return;
          }
          fail(
            'Missing expected state. ${t.widgetList<Text>(find.byType(Text)).map((w) => w.data)}',
          );
        }

        Future<void> tap(Finder finder) async {
          await until(() => finder.hitTestable().evaluate().isNotEmpty);
          await t.runAsync(() => t.tap(finder));
          await t.pump();
          await t.pump(const Duration(milliseconds: 350));
        }

        await t.runAsync(
          () => t.pumpWidget(
            StarMdApp(store: fixture.store, credentialVault: vault),
          ),
        );
        await until(
          () =>
              find.byType(LinearProgressIndicator).evaluate().isEmpty &&
              find.byTooltip('导入文档').evaluate().isNotEmpty,
        );
        await tap(find.byTooltip('导入文档'));
        await tap(find.text('Git 导入'));
        final input = find.byKey(const ValueKey('remoteUrl'));
        await until(() => input.evaluate().isNotEmpty);
        await t.enterText(input, url);
        await t.pump();
        if (authenticated) {
          await tap(find.byKey(const ValueKey('remote-fetch-account')));
          await tap(
            find.descendant(
              of: find.byType(GitAccountPicker),
              matching: find.text('新增凭据'),
            ),
          );
          final fields = find.descendant(
            of: find.byType(GitAccountEditor),
            matching: find.byType(TextField),
          );
          await until(() => fields.evaluate().length == 3);
          await t.enterText(fields.first, 'Work');
          await t.enterText(fields.at(1), 'synthetic');
          await t.enterText(fields.last, 'correct');
          await tap(find.text('保存并选用'));
          await until(
            () => find.text('Work').hitTestable().evaluate().isNotEmpty,
          );
        } else {
          expect(find.text('匿名访问'), findsOneWidget);
        }
        expect(requests, isEmpty);
        await tap(find.byKey(const ValueKey('remote-test')));
        await until(() => find.text('连接成功').evaluate().isNotEmpty);
        expect(requests, isNotEmpty);
        final count = requests.length;
        final manager = WorkspaceManager(fixture.store);
        final accounts = GitAccounts(manager.managed, vault);
        addTearDown(accounts.dispose);
        await t.runAsync(accounts.load);
        expect(accounts.bindings, isEmpty);
        await tap(find.byKey(const ValueKey('remote-save')));
        await until(
          () =>
              find
                  .byKey(const ValueKey('document:cloned.md'))
                  .evaluate()
                  .isNotEmpty &&
              find.byType(LinearProgressIndicator).evaluate().isEmpty,
        );
        expect(requests.length, greaterThan(count));
        expect(requests, everyElement(authenticated));
        await t.runAsync(() async {
          final clone = await manager.load();
          expect(
            await File('${clone.root.path}/cloned.md').readAsString(),
            contains('Synthetic'),
          );
          await accounts.load();
        });
        final binding = accounts.bindings.single;
        expect(binding.project, manager.activeId);
        expect(binding.remote, 'origin');
        expect(binding.url, url);
        expect(
          binding.accountId,
          authenticated ? accounts.accounts.single.id : null,
        );
        if (authenticated) {
          final access = await t.runAsync(() => accounts.access(binding));
          expect(access!.username, 'synthetic');
          expect(access.scope!.endpoint, url);
          // Recreate the entire app, including the in-memory binding catalog.
          await t.pumpWidget(const SizedBox());
          requests.clear();
          await t.runAsync(
            () => t.pumpWidget(
              StarMdApp(store: fixture.store, credentialVault: vault),
            ),
          );
          await until(
            () => find
                .byKey(const ValueKey('document:cloned.md'))
                .evaluate()
                .isNotEmpty,
          );
          await tap(find.text('Git').last);
          await until(() => find.text('origin · Work').evaluate().isNotEmpty);
          expect(requests, isEmpty);
          for (final action in ['Pull', 'Push']) {
            final entry = find.text(action);
            await until(
              () =>
                  entry.evaluate().isNotEmpty &&
                  find.byType(LinearProgressIndicator).evaluate().isEmpty,
            );
            await t.ensureVisible(entry);
            requests.clear();
            await tap(entry);
            await until(
              () => find
                  .text(action == 'Pull' ? '当前分支已是最新。' : '远端已包含此提交，无需推送。')
                  .evaluate()
                  .isNotEmpty,
            );
            expect(requests, isNotEmpty);
            expect(requests, everyElement(isTrue));
            expect(find.byType(GitAccountPicker), findsNothing);
          }
        }
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
