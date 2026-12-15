import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/clarification_choices.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/chat_reply_view.dart';

import 'chat_session_test.dart' show ControlledChatResponder;
import 'file_management_ui_test.dart' show captureDirectoryEvidence;

class _Models extends ModelRegistry {
  _Models() : super(PreferencesStore(File('unused')));

  @override
  final value = Preferences(models: [modelPreset(ModelProvider.deepseek)]);

  @override
  bool isAuthorized(ModelConfig config) => true;
}

Future<GlobalKey> _mount(
  WidgetTester tester,
  ChatSession chat,
  ControlledChatResponder responder, {
  required bool zh,
}) async {
  final size = zh ? const Size(360, 800) : const Size(1040, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if (!tester.testTextInput.isRegistered) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  final models = _Models();
  addTearDown(models.dispose);
  chat.chooseModel(models.value.models.single, null);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    Center(
      child: SizedBox.fromSize(
        size: size,
        child: RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: Locale(zh ? 'zh' : 'en'),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: ThemeData(
              brightness: zh ? Brightness.dark : Brightness.light,
            ),
            home: Scaffold(
              body: ChatPage(
                session: chat,
                models: models,
                responder: responder,
                configure: () {},
                switchFolder: (_, {composer}) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return boundary;
}

Future<void> _send(WidgetTester tester, String prompt) async {
  await tester.enterText(find.byKey(const ValueKey('chatInput')), prompt);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('chatSend')));
  await tester.pump();
}

void main() => streamRecoveryUiTests();

void streamRecoveryUiTests() {
  testWidgets('cancel during index refresh waits for the file result', (
    tester,
  ) async {
    final chat = ChatSession('workspace');
    addTearDown(chat.dispose);
    final responder = ControlledChatResponder();
    final boundary = await _mount(tester, chat, responder, zh: true);
    await _send(tester, '创建渡口与港湾两份文档');
    final report = responder.cancellations.single.onFileOperation!;
    report(ChatFileOperation.pending);
    chat.cancel();
    await tester.pumpAndSettle();
    expect(find.text(Strings(true).get('chatRetry')), findsNothing);
    expect(find.text(Strings(true).get('chatFilesChanged')), findsNothing);
    report(ChatFileOperation.changed);
    responder.responses.single.completeError(
      const AppError(AppErrorCode.operationCancelled),
    );
    await tester.pumpAndSettle();
    expect(find.text(Strings(true).get('chatFilesChanged')), findsOneWidget);
    expect(find.text(Strings(true).get('chatRetry')), findsNothing);
    expect(find.text('编辑请求').hitTestable(), findsOneWidget);
    await captureDirectoryEvidence(tester, boundary, 'stream-cancel');
    await tester.tap(find.text('编辑请求'));
    await tester.pumpAndSettle();
    expect(chat.draft.text, '创建渡口与港湾两份文档');
    expect(responder.requests, hasLength(1));
  });
  for (final (zh, code, hasText) in [
    (true, AppErrorCode.modelOutputLimit, true),
    (false, AppErrorCode.modelStreamInterrupted, true),
    (true, AppErrorCode.modelOutputLimit, false),
  ]) {
    final scenario = !hasText
        ? 'tool'
        : zh
        ? 'limit'
        : 'interrupted';
    testWidgets(
      'edit a failed request without sending or losing text ($scenario)',
      (tester) async {
        final chat = ChatSession('workspace');
        addTearDown(chat.dispose);
        final responder = ControlledChatResponder();
        final boundary = await _mount(tester, chat, responder, zh: zh);
        final prompt = zh ? '请改写整个渡口章节' : 'Rewrite the full ferry chapter';
        final draft = zh ? '保留主角姓名' : 'Keep the character names';
        final partial = zh
            ? '渡船在黎明出发。\n请选择：\n1. 第一人称\n2. 第三人称'
            : 'The ferry leaves at dawn.\nPlease choose:\n1. First person\n2. Third person';
        await _send(tester, prompt);
        if (!zh) {
          responder.cancellations.single.onFileOperation!(
            ChatFileOperation.changed,
          );
        }
        if (hasText) {
          expect(clarificationChoices(partial), isNotNull);
          responder.deltas.single(partial);
        }
        await tester.enterText(find.byKey(const ValueKey('chatInput')), draft);
        responder.responses.single.completeError(AppError(code));
        await tester.pumpAndSettle();
        final failed = chat.turns.single;
        expect(failed.state, ChatTurnState.failed);
        expect(failed.error, code);
        expect(failed.response, hasText ? partial : '');
        expect(failed.reviewableProposals, isEmpty);
        if (hasText) {
          expect(
            tester.widget<ChatReplyView>(find.byType(ChatReplyView)).text,
            partial,
          );
        } else {
          expect(find.byType(ChatReplyView), findsNothing);
        }
        expect(find.text(Strings(zh).error(code)), findsOneWidget);
        expect(
          find.text(Strings(zh).get('chatFilesChanged')),
          zh ? findsNothing : findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chatChoice-0')), findsNothing);
        expect(find.byKey(const ValueKey('chatChoiceSubmit')), findsNothing);
        expect(find.text(Strings(zh).get('chatRetry')), findsNothing);
        expect(chat.draft.text, draft);
        final edit = find.widgetWithText(
          TextButton,
          zh ? '编辑请求' : 'Edit request',
        );
        expect(edit.hitTestable(), findsOneWidget);
        await captureDirectoryEvidence(tester, boundary, 'stream-$scenario');

        await tester.tap(edit);
        await tester.pumpAndSettle();
        expect(chat.draft.text, '$prompt\n$draft');
        await tester.tap(edit);
        await tester.pumpAndSettle();
        expect(chat.draft.text, '$prompt\n$draft');
        expect(chat.turns.single, same(failed));
        expect(responder.requests, hasLength(1));
        await captureDirectoryEvidence(
          tester,
          boundary,
          'stream-$scenario-edit',
        );
        final shorter = zh ? '只改首段' : 'First paragraph only';
        await _send(tester, shorter);
        expect(responder.requests.map((r) => r.prompt), [prompt, shorter]);
        responder.responses.last.complete(
          ChatReply(zh ? '天亮了。' : 'Dawn broke.'),
        );
        await tester.pumpAndSettle();
        expect(chat.turns, hasLength(2));
        expect(chat.turns.first, same(failed));
        expect(failed.response, hasText ? partial : '');
        expect(chat.turns.last.state, ChatTurnState.complete);
        await captureDirectoryEvidence(
          tester,
          boundary,
          'stream-$scenario-sent',
        );
      },
    );
  }
}
