import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';

import 'isolated_workspace.dart';
import 'widget_chat_history_store.dart';

void folderMentionTests() {
  for (final dark in [false, true]) {
    testWidgets('local folder mention with pointer and keyboard dark=$dark', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1120, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final f = (await tester.runAsync(() async {
        final f = await IsolatedWorkspace.create();
        await f.store.createDirectory('doc');
        await f.store.createDirectory('doc/.rule');
        await f.store.createDirectory('docs');
        await f.store.createDirectory('doc/.rules');
        for (final path in [
          'doc/.rule/art.md',
          'doc/.rule/common.md',
          'docs/outside.md',
          for (var i = 0; i < 10; i++) 'doc/topic$i.md',
        ]) {
          await f.store.import(path, 'excerpt'.codeUnits);
        }
        final registry = ModelRegistry(
          PreferencesStore(
            File('${WorkspaceManager(f.store).managed.path}/preferences.json'),
          ),
        );
        await registry.load();
        await registry.setDisplay(dark: dark);
        registry.dispose();
        return f;
      }))!;
      addTearDown(f.dispose);
      final historyStore = await WidgetChatHistoryStore.forFixture(tester, f);
      final capture = GlobalKey();
      await tester.runAsync(() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: capture,
            child: Center(
              child: SizedBox(
                width: dark ? 390 : 960,
                child: StarMdApp(
                  store: f.store,
                  chatHistoryStore: historyStore,
                ),
              ),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI').last);
      await tester.pumpAndSettle();
      ChatSession current() =>
          tester.widget<ChatPage>(find.byType(ChatPage)).session;
      final source = current();
      final input = find.byKey(const ValueKey('chatInput'));
      await tester.enterText(input, '@art.md');
      await tester.pump();
      await tester.tap(find.widgetWithText(ListTile, 'doc/.rule/art.md'));
      await tester.pumpAndSettle();
      expect(source.references, ['doc/.rule/art.md']);
      const excerpt = AiSelection(0, 3, 0, 'excerpt');
      source.attachSelection('doc/.rule/common.md', excerpt);
      source.attach('docs/outside.md');
      source.setIncludeGit(true);
      await tester.showKeyboard(input);
      final prefix = '${source.draft.text}compare ';
      source.draft.value = TextEditingValue(
        text: '$prefix@doc next',
        selection: TextSelection.collapsed(offset: prefix.length + 4),
      );
      await tester.pumpAndSettle();
      final folder = find.widgetWithText(ListTile, 'doc/');
      expect(tester.widget<ListTile>(folder).selected, isTrue);
      expect(
        find.descendant(
          of: folder,
          matching: find.byIcon(Icons.folder_outlined),
        ),
        findsOneWidget,
      );
      final evidence = Platform.environment['STARMDS_EVIDENCE'];
      Future<void> screenshot(String stage) async {
        if (evidence == null) return;
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$evidence/$stage-$dark.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      await screenshot('mention');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(source.draft.selection.extentOffset, prefix.length + 4);
      expect(
        tester
            .widgetList<ListTile>(find.byType(ListTile))
            .where((row) => row.selected)
            .map((row) => (row.subtitle as Text).data),
        ['docs/'],
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final useFolder = find.widgetWithText(ListTile, 'Use this folder');
      final rule = find.widgetWithText(ListTile, 'doc/.rule/');
      expect(current(), same(source));
      expect(source.folder, isNull);
      expect(source.draft.text, '$prefix@doc/ next');
      expect(
        () => source.prepareRequest(modelPreset(ModelProvider.deepseek)),
        throwsA(isA<AppError>()),
      );
      expect(source.draft.selection.extentOffset, prefix.length + 5);
      expect(rule, findsOneWidget);
      expect(find.widgetWithText(ListTile, 'doc/.rule/art.md'), findsNothing);
      expect(find.widgetWithText(ListTile, 'docs/'), findsNothing);
      await screenshot('children');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final scoped = current();
      expect(scoped.folder, 'doc');
      expect(scoped.draft.text, '$prefix next');
      expect(scoped.draft.selection.extentOffset, prefix.length);
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      expect(scoped.references, ['doc/.rule/art.md', 'doc/.rule/common.md']);
      expect(scoped.selectionFor('doc/.rule/common.md'), same(excerpt));
      expect(scoped.includeGit, isFalse);
      expect(source.references, contains('docs/outside.md'));
      expect(scoped.index, hasLength(12));
      expect(scoped.index, isNot(contains('docs/outside.md')));
      expect(scoped.turns, isEmpty);
      await tester.enterText(input, 'first draft');
      await tester.tap(find.byTooltip('Remove workspace folder'));
      await tester.pumpAndSettle();
      expect(current(), same(source));
      await tester.enterText(input, 'another @doc');
      await tester.pumpAndSettle();
      await tester.tap(folder);
      await tester.pumpAndSettle();
      expect(current(), same(source));
      await tester.tap(rule);
      await tester.pumpAndSettle();
      expect(source.draft.text, 'another @doc/.rule/');
      expect(source.folder, isNull);
      await tester.tap(find.byTooltip('Cancel path completion'));
      await tester.pumpAndSettle();
      expect(source.draft.text, 'another ');
      expect(current(), same(source));
      expect(scoped.draft.text, 'first draft');
      await tester.enterText(input, 'another @doc/.rule/ after');
      source.draft.selection = const TextSelection.collapsed(offset: 13);
      await tester.pumpAndSettle();
      await tester.tap(useFolder);
      await tester.pumpAndSettle();
      expect(current().folder, 'doc');
      expect(current().draft.text, 'another  after');
      expect(scoped.draft.text, 'first draft');
      expect(current().turns, isEmpty);
      final latest = current();
      await tester.tap(find.byTooltip('Remove workspace folder'));
      await tester.pumpAndSettle();
      await tester.enterText(input, 'inspect @doc');
      await tester.pumpAndSettle();
      await tester.tap(folder);
      await tester.pumpAndSettle();
      await tester.enterText(input, '${source.draft.text}.rule');
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(rule).selected, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(current(), same(source));
      expect(source.draft.text, 'inspect @doc/.rule/');
      expect(source.turns, isEmpty);
      await screenshot('nested');
      await tester.tap(useFolder);
      await tester.pumpAndSettle();
      final child = current();
      expect(child.folder, 'doc/.rule');
      final request = child.prepareRequest(modelPreset(ModelProvider.deepseek));
      expect(request.folder, 'doc/.rule');
      expect(request.folderPaths, ['doc/.rule/art.md', 'doc/.rule/common.md']);
      expect(request.paths, request.folderPaths);
      expect(request.prompt, 'inspect');
      expect(request.includeGit, isFalse);
      expect(request.selections['doc/.rule/common.md'], same(excerpt));
      expect(latest.draft.text, 'another  after');
      expect(child.turns, isEmpty);
      await tester.tap(find.byTooltip('Remove workspace folder'));
      await tester.pumpAndSettle();
      expect(current(), same(source));
      for (final ref in source.references) {
        source.detach(ref);
      }
      await tester.enterText(input, '@doc');
      await tester.pumpAndSettle();
      await tester.tap(folder);
      await tester.pumpAndSettle();
      await tester.tap(useFolder);
      await tester.pumpAndSettle();
      expect(current(), same(latest));
      expect(current().draft.text, 'another  after');
      await tester.tap(find.byTooltip('Remove workspace folder'));
      await tester.pumpAndSettle();
      await tester.enterText(input, 'read @doc/.rule/');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'doc/.rule/art.md'));
      await tester.pumpAndSettle();
      expect(current(), same(source));
      expect(source.folder, isNull);
      expect(source.references, ['doc/.rule/art.md']);
      expect(source.draft.text, 'read @doc/.rule/art.md ');
      await tester.enterText(input, '查看 @doc/.rule/ 后文');
      source.draft.selection = const TextSelection.collapsed(offset: 8);
      await tester.pumpAndSettle();
      final sibling = find.widgetWithText(ListTile, 'doc/.rules/');
      await tester.ensureVisible(sibling);
      await tester.pumpAndSettle();
      await tester.tap(sibling);
      await tester.pumpAndSettle();
      expect(source.draft.text, '查看 @doc/.rules/ 后文');
      expect(source.folder, isNull);
      expect(useFolder, findsOneWidget);
      await tester.tap(find.byTooltip('Cancel path completion'));
      await tester.pumpAndSettle();
      expect(source.draft.text, '查看  后文');
      await tester.enterText(input, '查看 @doc/.rule/ 后文');
      source.draft.selection = const TextSelection.collapsed(offset: 8);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(source.draft.text, '查看  后文');
      expect(source.references, ['doc/.rule/art.md']);
      await tester.enterText(input, '查看 @doc/.rule/ 后文');
      source.draft.selection = const TextSelection.collapsed(offset: 8);
      await tester.pumpAndSettle();
      await tester.tap(rule);
      await tester.pumpAndSettle();
      expect(source.draft.text, '查看 @doc/.rule/ 后文');
      expect(source.draft.selection.extentOffset, 14);
      await tester.tap(find.widgetWithText(ListTile, 'doc/.rule/art.md'));
      await tester.pumpAndSettle();
      expect(source.draft.text, '查看 @doc/.rule/art.md 后文');
      expect(source.references, ['doc/.rule/art.md']);
      expect(useFolder, findsNothing);
      await tester.enterText(input, 'keep @doc/ suffix');
      await tester.pumpAndSettle();
      expect(useFolder, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(source.draft.text, 'keep  suffix');
      await tester.enterText(input, 'keep @doc/not-found');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(source.turns, isEmpty);
      expect(source.draft.text, 'keep @doc/not-found');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(source.draft.text, 'keep ');
      expect(source.references, ['doc/.rule/art.md']);
      await tester.pumpWidget(const SizedBox.shrink());
      await historyStore.settleWrites(tester);
    });
  }
}
