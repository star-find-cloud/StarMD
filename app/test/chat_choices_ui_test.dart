import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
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

void main() {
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
