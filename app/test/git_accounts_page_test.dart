import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/credentials/git_accounts.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/ui/git_accounts_page.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;

const url = 'https://git.example.invalid/org/repo';
const token = 'SYNTHETIC_TEST_ONLY';
String label(String project) => 'Project $project';

class _UnavailableStore extends MemoryCredentialStore {
  @override
  Future<void> write(String reference, Uint8List bytes) async {
    throw const AppError(AppErrorCode.credentialStorageUnavailable);
  }
}

Future<void> tap(WidgetTester t, String text) async {
  final target = find.text(text).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await settle(t);
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  while (find.byType(LinearProgressIndicator).evaluate().isNotEmpty) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  await t.pumpAndSettle();
}

void main() {
  late GitAccounts accounts;
  late CredentialVault vault;
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('starmd_git_ui_');
    vault = CredentialVault(MemoryCredentialStore());
    accounts = GitAccounts(temp, vault);
    await accounts.load();
  });
  tearDown(() async {
    accounts.dispose();
    await temp.delete(recursive: true);
  });

  Future<GitAccount> add(String name, {String host = 'git.example.invalid'}) =>
      accounts.save(
        name: name,
        user: 'alice',
        host: host,
        protocol: RemoteProtocol.https,
        secret: const RemoteAccess(username: 'alice', password: token),
      );
  Future<void> show(WidgetTester t, Widget child, {bool dark = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(dark ? 340 : 900, 700);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(
      MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        locale: dark ? const Locale('zh') : const Locale('fr'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: child,
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'secure storage failure preserves input without publishing an account',
    (t) async {
      accounts.dispose();
      accounts = GitAccounts(temp, CredentialVault(_UnavailableStore()));
      await t.runAsync(accounts.load);
      await show(
        t,
        GitAccountEditor(accounts: accounts, projectLabel: label, url: url),
      );
      final fields = find.byType(TextField);
      await t.enterText(fields.first, 'Work');
      await t.enterText(fields.at(1), 'alice');
      await t.enterText(fields.last, token);
      await tap(t, 'Save and select');
      expect(
        find.textContaining('System credential storage is unavailable'),
        findsOneWidget,
      );
      expect(t.widget<TextField>(fields.last).controller!.text, token);
      expect(accounts.accounts, isEmpty);
      expect(accounts.bindings, isEmpty);
      await t.runAsync(() async {
        expect(
          await File('${temp.path}/git_accounts.json').readAsString(),
          isNot(contains(token)),
        );
      });
    },
  );

  testWidgets(
    'dark narrow screen creates, updates and unlinks one project before deletion',
    (t) async {
      await show(
        t,
        GitAccountsPage(accounts: accounts, projectLabel: label),
        dark: true,
      );
      expect(find.text('还没有保存的 Git 凭据。'), findsOneWidget);
      await tap(t, '新增凭据');
      final fields = find.byType(TextField);
      await t.enterText(fields.at(0), 'Work');
      await t.enterText(fields.at(1), 'git.example.invalid');
      await t.enterText(fields.at(2), 'alice');
      await t.enterText(fields.at(3), token);
      await tap(t, '保存凭据');
      expect(
        accounts.accounts,
        hasLength(1),
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(' '),
      );
      final id = accounts.accounts.single.id;
      expect(find.textContaining('已关联 0 个远程仓库'), findsOneWidget);
      await t.runAsync(() async {
        for (final p in ['one', 'two']) {
          await accounts.bind(p, 'origin', url, id);
        }
        await accounts.markInvalid(accounts.bindings.first);
      });
      await t.pumpAndSettle();
      expect(find.textContaining('已关联 2 个远程仓库'), findsOneWidget);
      expect(find.text('已失效'), findsOneWidget);
      await tap(t, 'Work');
      expect(t.widget<TextField>(fields.last).controller!.text, isEmpty);
      expect(t.widget<TextField>(fields.last).obscureText, isTrue);
      await t.enterText(fields.last, 'NEW_SYNTHETIC');
      await tap(t, '保存更改');
      expect(find.text('已失效'), findsNothing);
      await t.runAsync(() async {
        for (final b in accounts.bindings) {
          expect((await accounts.access(b)).password, 'NEW_SYNTHETIC');
        }
      });
      await tap(t, 'Work');
      await tap(t, '解除关联');
      await tap(t, '取消');
      expect(accounts.bindings, hasLength(2));
      await tap(t, '解除关联');
      await tap(t, '解除关联');
      expect(accounts.bindings.single.project, 'one');
      expect(accounts.accounts.single.id, id);
      await tap(t, '删除本机凭据');
      await tap(t, '取消');
      expect(accounts.accounts, hasLength(1));
      await tap(t, '删除本机凭据');
      await tap(t, '确认删除');
      expect(accounts.accounts, isEmpty);
      expect(accounts.bindings, isEmpty);
      expect((vault.store as MemoryCredentialStore).values, isEmpty);
    },
  );

  testWidgets(
    'picker filters by service, returns explicit choices and never binds on its own',
    (t) async {
      ({String? accountId})? result;
      await t.runAsync(() async {
        await add('Personal');
        await add('Port', host: 'git.example.invalid:444');
      });
      await show(
        t,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.push(
                  context,
                  MaterialPageRoute<({String? accountId})>(
                    builder: (_) => GitAccountPicker(
                      accounts: accounts,
                      projectLabel: label,
                      url: url,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tap(t, 'open');
      expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
      expect(find.text('Port'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(result, isNull);
      await t.runAsync(() => add('Work'));
      await tap(t, 'open');
      expect(find.byIcon(Icons.radio_button_checked), findsNothing);
      await tap(t, 'Work');
      expect(
        result!.accountId,
        accounts.accounts.firstWhere((a) => a.name == 'Work').id,
      );
      await tap(t, 'open');
      await tap(t, 'Anonymous access');
      expect(result, isNotNull);
      expect(result!.accountId, isNull);
      expect(accounts.bindings, isEmpty);
      await t.runAsync(
        () => vault.remember(
          CredentialScope(CredentialPurpose.git, url, 'legacy'),
          {'password': token},
        ),
      );
      await tap(t, 'open');
      await tap(t, 'Import legacy credential');
      await t.enterText(find.byType(TextField).first, 'Imported');
      await t.enterText(find.byType(TextField).last, 'legacy');
      await tap(t, 'Import legacy credential');
      expect(
        result!.accountId,
        accounts.accounts.firstWhere((a) => a.name == 'Imported').id,
      );
      expect(accounts.bindings, isEmpty);
      expect(
        (await t.runAsync(
          () => accounts.selectedAccess(url, result!.accountId),
        ))!.password,
        token,
      );
    },
  );

  testWidgets(
    'SSH editor locks destination username and does not offer anonymous access',
    (t) async {
      await show(
        t,
        GitAccountPicker(
          accounts: accounts,
          projectLabel: label,
          url: 'git@git.example.invalid:org/repo',
        ),
      );
      expect(find.text('Anonymous access'), findsNothing);
      await tap(t, 'Add credential');
      final user = t.widget<TextField>(find.byType(TextField).at(1));
      expect(user.readOnly, isTrue);
      expect(user.controller!.text, 'git');
      expect(find.textContaining('SHA256:'), findsOneWidget);
      await tap(t, 'Save and select');
      expect(accounts.accounts, isEmpty);
      expect(find.byType(GitAccountEditor), findsOneWidget);
      expect(find.textContaining('SSH username, key pair'), findsOneWidget);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var key = 'synthetic-public';
      messenger.setMockMethodCallHandler(
        filesChannel,
        (call) async => {'bytes': Uint8List.fromList(key.codeUnits)},
      );
      addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
      await t.enterText(find.byType(TextField).first, 'Keypair');
      await tap(t, 'Select SSH public key');
      key = 'synthetic-private';
      await tap(t, 'Select SSH private key');
      await t.enterText(find.byType(TextField).last, 'SHA256:${'A' * 43}');
      await tap(t, 'Save and select');
      final account = accounts.accounts.single;
      final secret = await t.runAsync(
        () => accounts.selectedAccess(
          'git@git.example.invalid:org/repo',
          account.id,
        ),
      );
      expect(secret!.privateKey, 'synthetic-private');
      expect(secret.publicKey, 'synthetic-public');
      expect(accounts.bindings, isEmpty);
    },
  );
}
