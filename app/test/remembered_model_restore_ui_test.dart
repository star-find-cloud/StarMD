import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';

import 'chat_session_test.dart' show ControlledChatResponder;
import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/isolated_workspace.dart';

void main() {
  test(
    'unsupported locale falls back to English remembered credential label',
    () {
      expect(
        const Strings(false).get('modelRememberedCredential'),
        'Credential remembered on this device',
      );
      expect(const Strings(true).get('modelRememberedCredential'), '已在此设备记住凭据');
    },
  );

  testWidgets(
    'remembered model credential auto-connects on next app launch across light and dark themes',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('zh')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }

      final workspace = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(workspace.dispose);
      final secrets = MemoryCredentialStore();
      final vault = CredentialVault(secrets);
      final responder = ControlledChatResponder();

      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 180));
          await tester.pump(const Duration(milliseconds: 350));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) async {
        expect(finder, findsOneWidget);
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await io(() => tester.tap(finder));
        await io(() async {});
      }

      Future<void> boot() => io(
        () => tester.pumpWidget(
          StarMdApp(
            store: workspace.store,
            credentialVault: vault,
            chatResponder: responder,
          ),
        ),
      );

      // First launch (light theme): connect DeepSeek and check "记住此设备".
      await boot();
      await click(find.text('我的').last);
      await click(find.text('LLM 模型管理').last);
      await click(find.text('一键接入').last);
      await click(find.text('DeepSeek').last);

      // Brand-new model authorization dialog: unchecked by default, no saved credential buttons.
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(find.text('使用已保存凭据'), findsNothing);
      expect(find.text('删除本机凭据'), findsNothing);

      await click(find.text('记住此设备'));
      final keyField = find.byKey(const ValueKey('modelApiKey'));
      await click(keyField);
      await tester.enterText(keyField, 'synthetic-remembered-key');
      await tester.pump();
      await click(find.text('确认').last);

      await click(find.text('DeepSeek').last);
      expect(find.text('已在此设备记住凭据'), findsOneWidget);
      expect(find.text('已保存凭据引用；读取后才授权本次会话。'), findsNothing);

      // Enable dark theme so restart verifies dark theme surfaces as well.
      await click(find.byIcon(Icons.arrow_back));
      await click(find.text('偏好设置').last);
      await click(find.text('深色主题').last);
      await click(find.byIcon(Icons.arrow_back));

      // Simulate closing the app / Android reclaiming the cached process.
      await io(() => tester.pumpWidget(const SizedBox.shrink()));

      // Second launch: go directly to AI page without re-authorizing or clicking "使用已保存凭据".
      await boot();
      final appTheme = Theme.of(tester.element(find.byType(Scaffold).first));
      expect(appTheme.brightness, Brightness.dark);

      await click(find.text('AI').last);
      expect(find.text('模型尚未接入'), findsNothing);

      final composer = find.byType(TextField);
      await click(composer);
      await tester.enterText(composer, '测试自动恢复授权');
      await tester.pump();
      final sendButton = find.byKey(const ValueKey('chatSend'));
      expect(tester.widget<IconButton>(sendButton).onPressed, isNotNull);
      await io(() async {
        await tester.tap(sendButton);
        await tester.pump();
        for (var i = 0; i < 50 && responder.responses.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        responder.responses.single.complete(const ChatReply('已直接连通回复'));
      });
      expect(find.textContaining('已直接连通回复'), findsOneWidget);

      // Verify ModelsPage and authorization dialog in dark theme.
      await click(find.text('我的').last);
      await click(find.text('LLM 模型管理').last);
      await click(find.text('DeepSeek').last);
      expect(find.text('已在此设备记住凭据'), findsOneWidget);
      expect(find.text('已保存凭据引用；读取后才授权本次会话。'), findsNothing);

      await click(find.text('授权').last);
      final dialogTheme = Theme.of(
        tester.element(find.byType(AlertDialog).first),
      );
      expect(dialogTheme.colorScheme.surface, Colors.white);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(find.text('使用已保存凭据'), findsNothing);
      expect(find.text('删除本机凭据'), findsOneWidget);

      // Unchecking "记住此设备" and submitting a new key clears local saved credential.
      await click(find.text('记住此设备'));
      final dialogInput = find.byKey(const ValueKey('modelApiKey'));
      await click(dialogInput);
      await tester.enterText(dialogInput, 'synthetic-session-only-key');
      await tester.pump();
      await click(find.text('确认').last);
      expect(find.text('已在此设备记住凭据'), findsNothing);
      expect(secrets.values, isEmpty);

      // Third launch after unchecking remember: returns to unauthorized state.
      await io(() => tester.pumpWidget(const SizedBox.shrink()));
      await boot();
      await click(find.text('AI').last);
      expect(find.text('模型尚未接入'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await io(() => tester.pumpWidget(const SizedBox.shrink()));
    },
  );
}
