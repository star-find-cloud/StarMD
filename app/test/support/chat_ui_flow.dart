import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/chat_scroll_view.dart';
import 'package:starmd/ui/prototype_widgets.dart';

import '../chat_session_test.dart' show ControlledChatResponder;
import 'isolated_workspace.dart';
import 'widget_chat_history_store.dart';
import 'folder_mention_flow.dart';

void chatUiTests() {
  folderMentionTests();
  testWidgets('formal AI mentions, multi-reference, drafts, cancel and retry', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    if (!tester.testTextInput.isRegistered) {
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
    }
    final f = (await tester.runAsync(() async {
      final f = await IsolatedWorkspace.create();
      await f.store.createDirectory('nested');
      await f.store.createDirectory('notes');
      await f.store.createDirectory('nested/child');
      for (final path in [
        'a.md',
        'nested/a.md',
        'nested/child/file.md',
        'notes/a b.md',
        'private.md',
      ]) {
        await f.store.import(path, 'synthetic $path'.codeUnits);
      }
      final models = ModelRegistry(
        PreferencesStore(
          File('${WorkspaceManager(f.store).managed.path}/preferences.json'),
        ),
      );
      await models.load();
      await models.addPreset(ModelProvider.deepseek);
      await models.addPreset(ModelProvider.kimi);
      if (Platform.environment['STARMDS_TEST_DARK'] == '1') {
        await models.setDisplay(dark: true);
      }
      models.dispose();
      return f;
    }))!;
    addTearDown(f.dispose);
    final historyStore = await WidgetChatHistoryStore.forFixture(tester, f);
    final service = ControlledChatResponder();
    final width = ValueNotifier<double>(390);
    addTearDown(width.dispose);
    final captureKey = GlobalKey();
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
    }

    Future<void> tap(String text) async {
      debugPrint('Chat UI: $text');
      expect(
        find.text(text),
        findsWidgets,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(' | '),
      );
      await click(find.text(text).last);
    }

    Future<void> type(Finder finder, String text) async {
      await click(finder);
      await tester.enterText(finder, text);
      await tester.pump();
    }

    Future<void> capture(String name, {Rect? region}) async {
      final evidence = Platform.environment['STARMDS_EVIDENCE'];
      if (evidence == null) return;
      await tester.runAsync(() async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = region == null
            ? await boundary.toImage()
            : await (boundary.debugLayer! as OffsetLayer).toImage(region);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$evidence/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await io(
      () => tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: ValueListenableBuilder<double>(
            valueListenable: width,
            builder: (_, w, _) => Center(
              child: SizedBox(
                width: w,
                child: StarMdApp(
                  store: f.store,
                  chatResponder: service,
                  chatHistoryStore: historyStore,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tap('Me');
    await tap('LLM model management');
    await tap('DeepSeek');
    await click(find.text('Authorization').first);
    await type(find.byKey(const ValueKey('modelApiKey')), 'synthetic-chat-ui');
    await tap('Confirm');
    expect(
      find.text('Authorized for this session · not verified'),
      findsOneWidget,
    );
    await tester.pageBack();
    await io(() async {});
    await tap('AI');
    ChatSession chat() =>
        tester.widget<ChatPage>(find.byType(ChatPage)).session;
    final session = chat();
    await click(find.byTooltip('Conversation history'));
    final newChatButton = find.widgetWithText(
      OutlinedButton,
      'New conversation',
    );
    final newWorkspaceButton = find.widgetWithText(
      OutlinedButton,
      'New workspace',
    );
    final firstButton = tester.getRect(newChatButton);
    final secondButton = tester.getRect(newWorkspaceButton);
    expect(firstButton.width, secondButton.width);
    expect(secondButton.top, greaterThan(firstButton.bottom));
    await tap('New workspace');
    await tap('New folder');
    await tap('notes');
    await type(find.byType(TextField).last, 'fresh');
    await tap('Confirm');
    await io(() async {});
    expect(chat().folder, 'notes/fresh');
    expect(
      await tester.runAsync(
        () => Directory('${f.store.root.path}/notes/fresh').exists(),
      ),
      isTrue,
    );
    await click(find.byTooltip('Conversation history'));
    expect(find.text('Local documents / notes/fresh'), findsNothing);
    await tap('New workspace');
    await tap('Choose an existing project or folder');
    await tap('Local documents');
    await tap('nested');
    expect(chat().folder, 'nested');
    await click(find.byTooltip('Remove workspace folder'));

    await click(find.text('Choose a workspace or document'));
    await tap('Choose workspace folder');
    expect(find.text('child'), findsNothing);
    await click(find.byTooltip('Expand nested'));
    expect(find.text('child'), findsOneWidget);
    await click(find.byTooltip('Collapse nested'));
    expect(find.text('child'), findsNothing);
    await click(find.byTooltip('Expand nested'));
    await tap('child');
    expect(chat().folder, 'nested/child');
    final childChat = chat()..draft.text = 'Archived child question';
    await click(find.byTooltip('Conversation history'));
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(ExpansionTile),
      ),
      findsNothing,
    );
    await click(find.byType(CloseButton));
    final childResponder = ControlledChatResponder();
    final childReply = childChat.send(
      modelPreset(ModelProvider.deepseek),
      childResponder,
    );
    childResponder.responses.single.complete(const ChatReply('Child answer'));
    await childReply;
    await click(find.byTooltip('Conversation history'));
    expect(find.text('Local documents / nested/child'), findsOneWidget);
    expect(
      find.widgetWithText(ListTile, 'Archived child question'),
      findsOneWidget,
    );
    await click(find.byType(CloseButton));
    await click(find.widgetWithText(InputChip, 'nested/child'));
    expect(find.text('child'), findsOneWidget);
    await tap('nested');
    final nested = chat();
    expect(nested, isNot(same(session)));
    expect(nested.index, ['nested/a.md', 'nested/child/file.md']);
    expect(find.text('Switched to workspace · nested'), findsOneWidget);
    await type(
      find.byKey(const ValueKey('chatInput')),
      'nested workspace draft',
    );
    expect(find.widgetWithText(InputChip, 'nested'), findsOneWidget);
    await capture('chat-workspace-folder');
    await click(find.byTooltip('Remove workspace folder'));
    expect(chat(), same(session));
    expect(session.index, contains('private.md'));
    await click(find.byTooltip('Conversation history'));
    expect(find.text('nested workspace draft'), findsNothing);
    await click(find.byType(CloseButton));
    await click(find.byKey(const ValueKey('chatContext')));
    await tap('Choose workspace folder');
    await tap('nested');
    expect(chat(), same(nested));
    expect(chat().draft.text, 'nested workspace draft');
    await click(find.byTooltip('Remove workspace folder'));
    await tap('MD');
    await tap('nested');
    await io(
      () => tester.tap(
        find.text('child'),
        kind: ui.PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      ),
    );
    await tap('Remove');
    expect(childChat.archived, isTrue);
    await io(
      () => tester.tap(
        find.text('nested'),
        kind: ui.PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      ),
    );
    await tap('Delete');
    final dialogSurface = tester.widget<Material>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byWidgetPredicate(
          (widget) => widget is Material && widget.type == MaterialType.card,
        ),
      ),
    );
    expect(dialogSurface.color, Colors.white);
    expect(dialogSurface.surfaceTintColor, Colors.transparent);
    await tap('Confirm');
    expect(nested.trashId, isNotNull);
    expect(childChat.trashId, nested.trashId);
    expect(session.available, isTrue);
    await tap('Me');
    await tap('Recycle bin');
    await click(find.byType(PopupMenuButton<String>).last);
    await tap('Restore');
    expect(nested.available, isTrue);
    expect(childChat.archived, isTrue);
    await tester.pageBack();
    await io(() async {});
    await tap('AI');
    await click(find.byTooltip('Conversation history'));
    await click(find.byTooltip('Archived conversations'));
    await tap('Local documents / nested/child');
    expect(find.text('Archived child question'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await click(find.byType(CloseButton));
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpAndSettle();
    await click(find.byKey(const ValueKey('chatModel')));
    await tap('推理等级');
    for (final option in ['默认', '关闭思考', '低', '高', '最高']) {
      expect(find.widgetWithText(MenuItemButton, option), findsOneWidget);
    }
    await tap('最高');
    expect(find.text('deepseek-flash · 最高'), findsOneWidget);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    await tester.pumpAndSettle();
    expect(find.text('deepseek-flash · max'), findsOneWidget);
    await click(find.byKey(const ValueKey('chatModel')));
    expect(
      find.widgetWithText(MenuItemButton, 'deepseek-flash'),
      findsOneWidget,
    );
    expect(find.widgetWithText(MenuItemButton, 'DeepSeek'), findsNothing);
    expect(find.textContaining('not verified'), findsNothing);
    await tap('Reasoning effort');
    await capture('effort-menu');
    await tap('Custom…');
    final customInput = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await type(customInput, 'future-level');
    await tap('Confirm');
    expect(find.text('deepseek-flash · future-level'), findsOneWidget);
    final input = find.byKey(const ValueKey('chatInput'));
    expect(find.text('Choose Markdown document'), findsNothing);
    width.value = 1000;
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpAndSettle();
    final composer = find.ancestor(
      of: input,
      matching: find.byType(PrototypePanel),
    );
    final hint = find.text('选择工作区或文档');
    final plus = find.descendant(
      of: find.byKey(const ValueKey('chatContext')),
      matching: find.byIcon(Icons.add),
    );
    expect(
      tester.getTopLeft(hint).dx,
      greaterThan(tester.getTopRight(plus).dx),
    );
    await capture('composer', region: tester.getRect(composer).inflate(4));
    width.value = 390;
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    await tester.pumpAndSettle();
    await type(input, 'Review @a');
    expect(find.widgetWithText(ListTile, 'nested/a.md'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(session.references, ['nested/a.md']);
    expect(session.draft.text, contains('@nested/a.md'));
    await type(input, '${session.draft.text}@notes/ab');
    await click(find.widgetWithText(ListTile, 'notes/a b.md'));
    expect(session.references, ['nested/a.md', 'notes/a b.md']);
    await click(find.byTooltip('Attachments and context'));
    expect(
      find.widgetWithText(
        CheckboxListTile,
        'Include Git status and diffs for attached whole files only',
      ),
      findsOneWidget,
    );
    await tap('Choose Markdown document');
    await tap('nested/a.md');
    expect(session.references.length, 2);
    await type(input, '${session.draft.text}@missing');
    expect(find.text('No matching documents or folders'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('No matching documents or folders'), findsNothing);
    await type(input, 'Review these two references');
    final before = session.draft.value;
    session.draft.value = const TextEditingValue(
      text: '@zhong',
      selection: TextSelection.collapsed(offset: 6),
      composing: TextRange(start: 1, end: 6),
    );
    await tester.pump();
    expect(
      find.byWidgetPredicate((w) => w is ListTile && w.key is GlobalKey),
      findsNothing,
    );
    expect(session.draft.value.composing, const TextRange(start: 1, end: 6));
    session.draft.value = before;
    await tester.pump();
    await tap('Me');
    await tap('LLM model management');
    await tester.pageBack();
    await io(() async {});
    await tap('AI');
    expect(identical(chat(), session), true);
    expect(session.draft.value, before);
    await click(input);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pump();
    expect(
      tester.widget<TextField>(input).textInputAction,
      TextInputAction.newline,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(service.requests, isEmpty);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    session.draft.value = before;
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(session.draft.text, contains('\n'));
    expect(service.requests, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(service.requests.single.paths, ['nested/a.md', 'notes/a b.md']);
    expect(service.requests.single.history, isEmpty);
    expect(service.requests.single.effort, 'future-level');
    expect(service.requests.single.paths, isNot(contains('private.md')));
    service.deltas.first('Synthetic partial response');
    service.cancellations.first.onUnreadRanges!({
      'nested/a.md': [(9300, 34718)],
    });
    await tester.pump();
    await click(find.byTooltip('Cancel request'));
    expect(session.turns.single.state, ChatTurnState.cancelled);
    expect(find.text('nested/a.md · Unread [9,300, 34,718)'), findsOneWidget);
    await type(input, 'new draft stays');
    await tap('Retry this request');
    expect(service.requests.length, 2);
    service.deltas.first('late text must not appear');
    service.responses.first.complete(const ChatReply('late answer'));
    await io(() async {
      service.responses.last.completeError(
        const AppError(AppErrorCode.modelRequestFailed),
      );
    });
    expect(find.text('late answer'), findsNothing);
    expect(session.draft.text, 'new draft stays');
    await click(find.byKey(const ValueKey('chatModel')));
    await tap('Reasoning effort');
    await click(find.widgetWithText(MenuItemButton, 'Default'));
    await click(find.text('Retry this request').last);
    expect(service.requests.last.effort, isNull);
    await io(() async {
      service.responses.last.complete(
        const ChatReply('Synthetic verified UI response'),
      );
    });
    expect(session.turns.last.state, ChatTurnState.complete);
    expect(session.draft.text, 'new draft stays');
    expect(find.text('Synthetic verified UI response'), findsOneWidget);
    expect(
      find.text('Synthetic verified UI response').hitTestable(),
      findsOneWidget,
    );
    final history = find.byTooltip('Conversation history');
    expect(find.byIcon(Icons.add_comment_outlined), findsNothing);
    session.setIncludeGit(true);
    await click(history);
    await tap('New conversation');
    final second = chat();
    expect(second, isNot(same(session)));
    expect(second.isEmpty, isTrue);
    expect(second.references, isEmpty);
    expect(second.includeGit, isFalse);
    expect(second.index, contains('nested/a.md'));
    await click(history);
    await tap('New conversation');
    expect(chat(), same(second));
    await type(input, 'Independent question');
    await click(find.byKey(const ValueKey('chatSend')));
    expect(service.requests.last.history, isEmpty);
    expect(service.requests.last.paths, isEmpty);
    await click(history);
    final drawer = find.byType(Drawer);
    expect(
      find.descendant(of: drawer, matching: find.text('Local documents')),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: drawer,
        matching: find.text(session.turns.last.request.model.name),
      ),
      findsNothing,
    );
    await click(find.byTooltip('Sort conversations'));
    await tap('By title');
    await click(find.byTooltip('Search workspaces and conversations'));
    await type(
      find.descendant(of: drawer, matching: find.byType(TextFormField)),
      'Independent question',
    );
    expect(
      find.descendant(of: drawer, matching: find.text(session.title)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: drawer,
        matching: find.widgetWithText(ListTile, 'Independent question'),
      ),
      findsOneWidget,
    );
    await click(find.byTooltip('Search workspaces and conversations'));
    await capture('conversation-history');
    await click(find.widgetWithText(ListTile, session.title));
    expect(chat(), same(session));
    await io(() async {
      service.responses.last.complete(const ChatReply('Independent answer'));
    });
    expect(session.draft.text, 'new draft stays');
    expect(session.references, ['nested/a.md', 'notes/a b.md']);
    expect(session.turns.last.response, 'Synthetic verified UI response');
    expect(second.turns.single.response, 'Independent answer');
    await type(input, 'Continue original conversation');
    await click(find.byKey(const ValueKey('chatSend')));
    expect(service.requests.last.history.map((m) => m.text), [
      session.title,
      'Synthetic verified UI response',
    ]);
    await io(() async {
      service.responses.last.complete(const ChatReply('Follow-up answer'));
    });
    Rect bubble(String text) => tester.getRect(
      find.ancestor(of: find.text(text), matching: find.byType(PrototypePanel)),
    );
    final viewportRect = tester.getRect(find.byType(ChatScrollView));
    final userBubble = bubble('Continue original conversation');
    final agentBubble = bubble('Follow-up answer');
    expect(userBubble.right, closeTo(viewportRect.right, 1));
    expect(userBubble.left, greaterThan(viewportRect.left));
    expect(agentBubble.left, closeTo(viewportRect.left, 1));
    expect(agentBubble.right, lessThan(viewportRect.right));
    expect(userBubble.bottom, lessThan(agentBubble.top));
    await capture('chat-bubbles', region: viewportRect);
    await type(input, 'new draft stays');
    await click(find.byKey(const ValueKey('chatModel')));
    final modelButton = tester.getRect(find.byKey(const ValueKey('chatModel')));
    final sendButton = tester.getRect(find.byKey(const ValueKey('chatSend')));
    expect(modelButton.right, closeTo(sendButton.left, 1));
    expect(sendButton.right, greaterThan(tester.getRect(input).right - 10));
    await tap('Kimi');
    await capture('model-picker');
    final kimi = tester
        .widget<ChatPage>(find.byType(ChatPage))
        .models
        .value
        .models
        .last;
    await click(find.byKey(ValueKey('chatModel:${kimi.fingerprint}')));
    expect(chat().pickedModel?.id, kimi.id);
    expect(
      tester.widget<ChatPage>(find.byType(ChatPage)).models.selected!.id,
      isNot(kimi.id),
    );
    expect(session.draft.text, 'new draft stays');
    expect(session.references.length, 2);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('chatSend')))
          .onPressed,
      isNull,
    );
    session.updateIndex(['a.md', 'notes/a b.md', 'private.md']);
    await tester.pump();
    expect(find.text('nested/a.md · unavailable'), findsOneWidget);
    await click(find.byTooltip('Remove reference nested/a.md'));
    expect(session.references, ['notes/a b.md']);
    await tap('Me');
    await click(find.byKey(const ValueKey('language')));
    await tap('简体中文');
    await tap('AI');
    width.value = 320;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await capture('chat-narrow-zh-2x');
    final prompt = find.text('Continue original conversation');
    final viewport = find
        .descendant(
          of: find.byType(CustomScrollView).last,
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(prompt, 220, scrollable: viewport);
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(prompt), alignment: 0.4);
    await tester.pumpAndSettle();
    await tester.longPress(prompt);
    await tester.pumpAndSettle();
    expect(find.text('撤回'), findsOneWidget);
    await tester.tapAt(
      tester.getTopLeft(find.byType(ChatPage)) + const Offset(8, 8),
    );
    await tester.pumpAndSettle();
    expect(session.turns.last.request.prompt, 'Continue original conversation');
    await tester.tap(prompt, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await capture('recall-bubble');
    await click(find.text('撤回'));
    expect(
      session.draft.text,
      'Continue original conversation\nnew draft stays',
    );

    session.draft.text = 'new draft stays';
    width.value = 1000;
    await tester.pump();
    expect(identical(chat(), session), true);
    expect(session.draft.text, 'new draft stays');
    expect(tester.takeException(), isNull);
    expect(
      await tester.runAsync(
        () =>
            (f.store.resolve('nested/a.md'))
                .then((file) => file.readAsString()),
      ),
      'synthetic nested/a.md',
    );
    final external = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(external.dispose);
    await tester.runAsync(() => external.store.import('external.md', []));
    final messenger = tester.binding.defaultBinaryMessenger;
    String? picked;
    var pickerCalls = 0;
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      if (call.method != 'pickDirectory') throw MissingPluginException();
      pickerCalls++;
      return picked;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    await tester.pump();
    Future<void> browse() async {
      final before = pickerCalls;
      await click(find.byKey(const ValueKey('chatContext')));
      await tap('选择工作区文件夹');
      await tap('打开已有文件夹或仓库');
      for (var i = 0; i < 12; i++) {
        await io(() async {});
        if (pickerCalls > before &&
            tester.widget<ChatPage>(find.byType(ChatPage)).enabled) {
          break;
        }
      }
      expect(pickerCalls, before + 1);
    }

    await browse();
    expect(chat(), same(session));
    picked = external.store.root.path;
    await browse();
    expect(chat().workspace, external.store.root.absolute.path);
    expect(chat().folder, '');
    expect(chat().index, ['external.md']);
    expect(chat().turns, isEmpty);
    expect(session.draft.text, 'new draft stays');
    await click(find.byTooltip('历史会话'));
    final historyDrawer = find.byType(Drawer);
    Finder inHistory(String text) =>
        find.descendant(of: historyDrawer, matching: find.text(text));
    expect(inHistory('workspace'), findsNothing);
    expect(inHistory(session.title), findsNothing);
    await click(inHistory('本地文档'));
    await click(inHistory(session.title));
    await io(() async {});
    expect(chat(), same(session));
    await io(() => tester.pumpWidget(const SizedBox()));
    await historyStore.settleWrites(tester);
  });
}
