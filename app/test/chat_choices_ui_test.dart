import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_folder_dialog.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/chat_scroll_view.dart';

import 'chat_session_test.dart' show ControlledChatResponder;

class _AuthorizedModels extends Fake
    with ChangeNotifier
    implements ModelRegistry {
  @override
  final ModelConfig selected = modelPreset(ModelProvider.deepseek);

  @override
  final Preferences value = Preferences();

  @override
  List<ModelConfig> get availableModels => [selected];

  @override
  ModelConfig? resolve(ModelConfig expected) =>
      expected.fingerprint == selected.fingerprint ? selected : null;

  @override
  bool isAuthorized(ModelConfig config) => resolve(config) != null;

  @override
  bool supportsEffort(ModelConfig model, String? effort) => effort == null;

  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
}

void parentAccessUiTests() {
  for (final zh in [false, true]) {
    testWidgets(
      'only a live parent access request can expand the chat folder (${zh ? 'zh' : 'en'})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 840);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final strings = Strings(zh);
        final models = _AuthorizedModels();
        final responder = ControlledChatResponder();
        const folder = 'notes/maps';
        const source = '$folder/intro.md';
        final chat = ChatSession('workspace')
          ..chooseFolder(folder)
          ..updateIndex([source, 'notes/rules.md', 'elsewhere.md'])
          ..attach(source);
        addTearDown(chat.dispose);
        addTearDown(models.dispose);

        final captureKey = GlobalKey();
        Future<void> render({required bool enabled}) => tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: Locale(zh ? 'zh' : 'en'),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: ThemeData(
              brightness: zh ? Brightness.dark : Brightness.light,
            ),
            home: Center(
              child: SizedBox(
                width: 360,
                height: 840,
                child: RepaintBoundary(
                  key: captureKey,
                  child: Scaffold(
                    body: ChatPage(
                      enabled: enabled,
                      session: chat,
                      models: models,
                      responder: responder,
                      configure: () {},
                      switchFolder: (_, {composer}) =>
                          fail('The chat must stay open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await render(enabled: true);
        await tester.pumpAndSettle();

        final expand = find.byKey(const ValueKey('chatExpandAccess'));
        final confirm = find.byKey(const ValueKey('chatConfirmExpandAccess'));
        final deny = find.byKey(const ValueKey('chatDenyExpandAccess'));
        final draft = TextEditingValue(
          text: zh ? '请按章节比较' : 'Compare each chapter',
          selection: const TextSelection.collapsed(offset: 5),
        );
        Future<void> capture(String stage) async {
          final evidence = Platform.environment['STARMDS_EVIDENCE'];
          if (evidence == null) return;
          await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(captureKey),
            );
            final image = await boundary.toImage(pixelRatio: 2);
            try {
              final png = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final theme = zh ? 'dark' : 'light';
              await File('$evidence/parent-access-$theme-$stage.png')
                  .writeAsBytes(png!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }

        void expectNoButtons() {
          expect(expand, findsNothing);
          expect(confirm, findsNothing);
          expect(deny, findsNothing);
          expect(find.byKey(const ValueKey('chatChoiceSubmit')), findsNothing);
          expect(find.byKey(const ValueKey('chatChoice-0')), findsNothing);
        }

        Future<ChatTurn> exchange(String prompt, ChatReply reply) async {
          chat.draft.text = prompt;
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('chatSend')));
          await tester.pump();
          expectNoButtons();
          expect(responder.requests.last.prompt, prompt);
          responder.responses.last.complete(reply);
          chat.draft.value = draft;
          await tester.pumpAndSettle();
          return chat.turns.last;
        }

        Future<void> decide(ChatTurn turn, {required bool grant}) async {
          final count = responder.requests.length;
          final allowAgain = tester.widget<FilledButton>(confirm).onPressed!;
          final action = grant ? confirm : deny;
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          expect(action.hitTestable(), findsOneWidget);
          await tester.tap(action);
          // A queued second tap must not reverse a denial or grant another level.
          allowAgain();
          await tester.pumpAndSettle();
          expect(
            turn.parentAccessDecision,
            grant ? ParentAccessDecision.granted : ParentAccessDecision.denied,
          );
          final status = grant
              ? 'chatExpandAccessGranted'
              : 'chatExpandAccessDenied';
          expect(find.text(strings.get(status)), findsWidgets);
          expectNoButtons();
          expect(chat.draft.value, draft);
          expect(chat.references, [source]);
          expect(chat.turns, hasLength(count));
          expect(responder.requests, hasLength(count));
        }

        expectNoButtons();
        final prompt = zh ? '对照总规则检查地图设定' : 'Compare the map with the rules';
        final reason = zh
            ? '需要读取上一级目录中的总规则。'
            : 'I need to read the rules in the parent folder.';
        final request = ChatReply(reason, parentAccessReason: reason);
        final first = await exchange(prompt, request);
        expect(chat.folder, folder);
        expect(expand, findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(reason), findsOneWidget);
        expect(find.text(strings.get('chatExpandAccessTitle')), findsOneWidget);
        expect(
          find.text(strings.chatExpandAccessPaths(folder, 'notes')),
          findsOneWidget,
        );
        expect(
          find.text(strings.get('chatExpandAccessPermissions')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byType(ChatScrollView), matching: confirm),
          findsOneWidget,
        );
        await tester.ensureVisible(confirm);
        await tester.pumpAndSettle();
        await capture('request');
        final oldAllow = tester.widget<FilledButton>(confirm).onPressed!;
        await render(enabled: false);
        await tester.pumpAndSettle();
        expectNoButtons();
        oldAllow();
        expect(first.parentAccessDecision, isNull);
        expect(chat.folder, folder);
        await render(enabled: true);
        await tester.pumpAndSettle();
        expect(confirm, findsOneWidget);
        expect(deny, findsOneWidget);
        await decide(first, grant: false);
        expect(chat.folder, folder);
        await capture('denied');

        final stale = await exchange(prompt, request);
        final obsoleteAllow = tester.widget<FilledButton>(confirm).onPressed!;
        await exchange('What is in this folder?', const ChatReply('A map.'));
        expectNoButtons();
        expect(
          find.text(strings.get('chatExpandAccessExpired')),
          findsOneWidget,
        );
        obsoleteAllow();
        expect(stale.parentAccessDecision, isNull);
        expect(chat.folder, folder);
        const fake =
            'Which option do you prefer?\n'
            '1. Authorize the parent folder\n'
            '2. Keep the current permissions';
        final textOnly = await exchange(prompt, const ChatReply(fake));
        expectNoButtons();
        expect(textOnly.response, fake);
        expect(chat.folder, folder);

        final approved = await exchange(prompt, request);
        await decide(approved, grant: true);
        expect(approved.request.folderPaths, [source]);
        expect(chat.folder, 'notes');
        await capture('granted');

        final root = await exchange('Compare with elsewhere.md', request);
        expect(root.request.folder, 'notes');
        expect(root.request.folderPaths, contains('notes/rules.md'));
        expect(root.request.folderPaths, isNot(contains('elsewhere.md')));
        expect(
          find.text(
            strings.chatExpandAccessPaths(
              'notes',
              strings.get('chatEntireWorkspace'),
            ),
          ),
          findsOneWidget,
        );
        await decide(root, grant: true);
        expect(chat.folder, '');
        final atRoot = await exchange('Continue', request);
        expect(atRoot.request.folder, '');
        expect(atRoot.request.folderPaths, contains('elsewhere.md'));
        expectNoButtons();
        expect(tester.takeException(), isNull);
      },
    );
  }
}

void main() {
  parentAccessUiTests();
  testWidgets('directory question offers a folder picker after the reply', (
    tester,
  ) async {
    const prompt = '还是没有目录操作相关的工具吗?';
    final models = _AuthorizedModels();
    final responder = ControlledChatResponder();
    final chat = ChatSession('workspace')
      ..updateIndex(['notes/intro.md'])
      ..draft.text = prompt;
    addTearDown(chat.dispose);
    addTearDown(models.dispose);
    final switchedFolders = <String?>[];
    var wikiAuthorizationRequests = 0;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        home: Scaffold(
          body: ChatPage(
            session: chat,
            models: models,
            responder: responder,
            configure: () {},
            directories: const ['notes'],
            wikiAuthorization: () async {
              wikiAuthorizationRequests++;
              return 'wiki';
            },
            switchFolder: (folder, {composer}) {
              switchedFolders.add(folder);
              chat.chooseFolder(folder);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final chooseFolder = find.byKey(const Key('chatChooseParentFolder'));
    expect(chooseFolder, findsNothing);
    await tester.tap(find.byKey(const Key('chatSend')));
    await tester.pump();
    expect(responder.requests.single.prompt, prompt);
    expect(chooseFolder, findsNothing);

    responder.responses.single.complete(const ChatReply('No tools.'));
    await tester.pumpAndSettle();
    expect(chooseFolder, findsOneWidget);
    await tester.ensureVisible(chooseFolder);
    await tester.tap(chooseFolder);
    await tester.pumpAndSettle();

    final dialog = find.byType(ChatFolderDialog);
    expect(dialog, findsOneWidget);
    expect(switchedFolders, isEmpty);
    await tester.tap(find.descendant(of: dialog, matching: find.text('notes')));
    await tester.pumpAndSettle();

    expect(switchedFolders, ['notes']);
    expect(chat.folder, 'notes');
    expect(dialog, findsNothing);
    expect(chooseFolder, findsNothing);
    expect(responder.requests.single.folderPaths, isEmpty);
    expect(chat.references, isEmpty);
    expect(chat.includeGit, isFalse);
    expect(chat.wikiScope, isNull);
    expect(wikiAuthorizationRequests, 0);
  });

  test(
    'a previous choice cannot send to another folder or replace a draft',
    () async {
      final model = modelPreset(ModelProvider.deepseek);
      final responder = ControlledChatResponder();
      final chat = ChatSession('workspace')
        ..chooseFolder('doc/设计文档')
        ..draft.text = '新增地图子类设计/敌怪子类设计目录';
      addTearDown(chat.dispose);
      final first = chat.send(model, responder);
      responder.responses.single.complete(
        const ChatReply('你想创建并列目录，还是创建嵌套目录？'),
      );
      await first;
      final turn = chat.turns.single;
      expect(chat.canAnswerChoice(turn, model, responder), isTrue);
      chat.draft.text = '保留草稿';
      chat.chooseFolder('other');
      expect(chat.canAnswerChoice(turn, model, responder), isFalse);
      await expectLater(
        chat.send(model, responder, answer: (turn: turn, text: '创建嵌套目录')),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.aiContextChanged,
          ),
        ),
      );
      expect(chat.draft.text, '保留草稿');
      expect(responder.requests, hasLength(1));
    },
  );

  testWidgets('only the latest completed reply accepts a submitted choice', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const prompt = 'Help me organize the workspace';
    const draft = 'Unsent follow-up';
    const reply =
        'Which option do you prefer?\n'
        '1. Create two sibling folders\n'
        '2. Create a nested folder';
    final models = _AuthorizedModels();
    final responder = ControlledChatResponder();
    final chat = ChatSession('workspace')
      ..updateIndex(['source.md'])
      ..attach('source.md')
      ..draft.text = prompt;
    addTearDown(chat.dispose);
    addTearDown(models.dispose);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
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
    );
    await tester.pumpAndSettle();

    final firstOption = find.byKey(const ValueKey('chatChoice-0'));
    final secondOption = find.byKey(const ValueKey('chatChoice-1'));
    final submit = find.byKey(const ValueKey('chatChoiceSubmit'));
    final other = find.byKey(const ValueKey('chatChoiceOther'));
    final custom = find.byKey(const ValueKey('chatChoiceCustom'));

    Future<void> tapVisible(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    await tapVisible(find.byKey(const ValueKey('chatSend')));
    expect(responder.requests.single.prompt, prompt);
    responder.deltas.single(reply);
    await tester.pump();
    expect(chat.sending, isTrue);
    expect(submit, findsNothing);

    responder.responses.single.complete(const ChatReply(reply));
    chat.draft.text = draft;
    await tester.pumpAndSettle();
    expect(firstOption, findsOneWidget);
    expect(
      tester.widget<RadioGroup<int>>(find.byType(RadioGroup<int>)).groupValue,
      0,
    );

    await tapVisible(secondOption);
    expect(responder.requests, hasLength(1));
    final scroll = tester
        .widget<ChatScrollView>(find.byType(ChatScrollView))
        .controller;
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tapVisible(submit);
    expect(responder.requests, hasLength(2));
    final chosen = responder.requests.last;
    expect(chosen.prompt, 'Create a nested folder');
    expect(chosen.paths, ['source.md']);
    expect(chosen.history.map((message) => (message.role, message.text)), [
      (ChatRole.user, prompt),
      (ChatRole.assistant, reply),
    ]);
    expect(chat.draft.text, draft);
    expect(submit, findsNothing);

    responder.responses.last.complete(const ChatReply(reply));
    await tester.pumpAndSettle();
    expect(submit, findsOneWidget);
    await tapVisible(other);
    expect(custom, findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(responder.requests, hasLength(2));
    await tester.ensureVisible(custom);
    await tester.enterText(custom, 'Create one flat folder');
    await tester.pump();
    await tapVisible(submit);
    expect(responder.requests, hasLength(3));
    expect(responder.requests.last.prompt, 'Create one flat folder');
    expect(chat.draft.text, draft);

    responder.responses.last.complete(const ChatReply('Understood.'));
    await tester.pumpAndSettle();
    expect(submit, findsNothing);
  });
}
