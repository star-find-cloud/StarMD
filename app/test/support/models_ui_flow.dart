import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/preferences_store.dart';

import 'isolated_workspace.dart';

void modelsUiTests() {
  testWidgets(
    'model CRUD, cancel, preset reuse and preferences survive app recreation',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1200, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final f = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(f.dispose);
      final width = ValueNotifier<double>(360);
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
        await io(() async {});
      }

      Future<void> tap(String label) async {
        const labels = {
          'Model management': 'LLM model management',
          'Manual add': 'Add manually',
          'Connect': 'Connect provider',
          '模型管理': 'LLM 模型管理',
        };
        final text = labels[label] ?? label;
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

      Future<void> type(String field, String text) async {
        final finder = find.byKey(ValueKey(field));
        await click(finder);
        await tester.enterText(finder, text);
        await tester.pump();
      }

      Future<void> capture(String name) async {
        final evidence = Platform.environment['STARMDS_EVIDENCE'];
        if (evidence == null) return;
        await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$evidence/$name.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      Future<void> boot() => io(
        () => tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: ValueListenableBuilder<double>(
              valueListenable: width,
              builder: (_, w, _) => Center(
                child: SizedBox(
                  width: w,
                  child: StarMdApp(store: f.store),
                ),
              ),
            ),
          ),
        ),
      );
      await boot();
      await tap('Me');
      await tap('Model management');
      await tap('Manual add');
      await type('modelName', 'Cancelled');
      await tap('Cancel');
      expect(find.text('Cancelled'), findsNothing);
      await tap('Connect');
      await tap('DeepSeek');
      expect(find.byKey(const ValueKey('modelApiKey')), findsOneWidget);
      await tap('Cancel');
      await tap('Connect');
      await tap('DeepSeek');
      expect(find.byKey(const ValueKey('modelApiKey')), findsOneWidget);
      await tap('Cancel');
      expect(find.text('DeepSeek'), findsOneWidget);
      await tap('Manual add');
      await type('modelName', 'My model');
      await type('modelId', 'test-model');
      await type('modelEndpoint', 'http://example.invalid/v1');
      await tap('Save');
      expect(find.byType(AlertDialog), findsOneWidget);
      await type('modelEndpoint', 'https://example.invalid/v1');
      await tap('Save');
      expect(find.text('My model'), findsOneWidget);
      expect(find.text('deepseek-flash'), findsOneWidget);
      expect(find.text('Custom'), findsOneWidget);
      expect(find.text('Set as default'), findsNothing);
      await tap('My model');
      await tap('Set as default');
      await click(find.text('Edit configuration').last);
      await type('modelName', 'Renamed');
      await tap('Save');
      await click(find.text('Authorization').last);
      await type('modelApiKey', 'synthetic-ui-key');
      await tap('Confirm');
      expect(
        find.text('Authorized for this session · not verified'),
        findsOneWidget,
      );
      await click(find.text('Edit configuration').last);
      await type('modelEndpoint', 'https://other.invalid/v1');
      await tap('Save');
      expect(find.text('Needs authorization'), findsOneWidget);
      await tap('Delete');
      await tap('Cancel');
      expect(find.text('Renamed'), findsOneWidget);
      await tap('Delete');
      await tap('Delete');
      expect(find.text('Renamed'), findsNothing);
      await tester.pageBack();
      await io(() async {});
      await click(find.byKey(const ValueKey('language')));
      await tap('简体中文');
      await tap('模型管理');
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tap('手动添加');
      await type('modelName', '大字号');
      expect(tester.takeException(), isNull);
      await capture('models-zh-2x');
      await tap('取消');
      await io(() => tester.pumpWidget(const SizedBox()));
      width.value = 1000;
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      await boot();
      await tap('我的');
      await tap('模型管理');
      expect(find.text('DeepSeek'), findsOneWidget);
      expect(find.text('默认模型'), findsNothing);
      await capture('models-compact-zh');
      await tap('DeepSeek');
      expect(find.text('默认模型'), findsOneWidget);
      final prefs = (await tester.runAsync(
        () => PreferencesStore(
          File('${WorkspaceManager(f.store).managed.path}/preferences.json'),
        ).load(),
      ))!;
      expect(prefs.language, 'zh');
      expect(prefs.models.length, 1);
      expect(
        await tester.runAsync(
          () =>
              File('${WorkspaceManager(f.store).managed.path}/preferences.json')
                  .readAsString(),
        ),
        isNot(contains('synthetic-ui-key')),
      );
      expect(tester.takeException(), isNull);
      await io(() => tester.pumpWidget(const SizedBox()));
    },
  );
}
