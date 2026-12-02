import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';

import 'isolated_workspace.dart';

void acceptanceUiTests() {
  testWidgets(
    'prototype pages stay monochrome, responsive and isolated from experiments',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('zh')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(() async {
        final f = await IsolatedWorkspace.create();
        for (final directory in ['项目资料', '个人笔记', '入门指南']) {
          await f.store.createDirectory(directory);
          await f.store.import(
            '$directory/示例.md',
            utf8.encode('# 示例\n\n只用于视觉验收。'),
          );
        }
        return f;
      }))!;
      addTearDown(fixture.dispose);
      final size = ValueNotifier<Size>(const Size(390, 844));
      addTearDown(size.dispose);
      final captureKey = GlobalKey();
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 250));
          await tester.pump(const Duration(milliseconds: 350));
        });
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> tap(String label) async {
        expect(find.text(label), findsWidgets, reason: 'Expected $label');
        final finder = find.text(label).last;
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await io(() => tester.tap(finder));
      }

      Future<void> capture(String name) async {
        expect(tester.takeException(), isNull);
        final evidence = Platform.environment['STARMDS_EVIDENCE'];
        if (evidence == null) return;
        await tester.runAsync(() async {
          final image =
              await (captureKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$evidence/$name.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await io(
        () => tester.pumpWidget(
          ValueListenableBuilder<Size>(
            valueListenable: size,
            builder: (_, s, _) => Center(
              child: SizedBox(
                width: s.width,
                height: s.height,
                child: RepaintBoundary(
                  key: captureKey,
                  child: StarMdApp(store: fixture.store),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('StarMD'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      final theme = Theme.of(tester.element(find.text('StarMD')));
      expect(theme.colorScheme.primary, Colors.black);
      expect(theme.scaffoldBackgroundColor, Colors.white);
      await capture('md-390-zh');
      await io(() => tester.tap(find.byTooltip('导入文档')));
      expect(find.text('本地导入'), findsOneWidget);
      expect(find.text('Git 导入'), findsOneWidget);
      await capture('import-390-zh');
      await io(() => tester.tap(find.byTooltip('取消')));
      for (final tab in ['Git', 'AI', '我的']) {
        await tap(tab);
        if (tab == 'AI') {
          final screen = tester.getRect(find.byKey(captureKey));
          final heading = tester.getCenter(find.text('今天想写点什么？'));
          expect(
            (heading.dy - screen.top) / screen.height,
            inInclusiveRange(.25, .60),
          );
        }
        await capture('${tab == '我的' ? 'me' : tab.toLowerCase()}-390-zh');
        if (tab == 'Git') {
          await io(() => tester.tap(find.byTooltip('Git 教程')));
          expect(find.text('保存文档并暂存改动'), findsOneWidget);
          await capture('git-tutorial-390-zh');
          final back = MaterialLocalizations.of(
            tester.element(find.text('Git 教程')),
          ).backButtonTooltip;
          await io(() => tester.tap(find.byTooltip(back)));
          expect(find.text('Init'), findsOneWidget);
        }
      }
      await tap('实验工具');
      expect(find.textContaining('不会创建示例文档或仓库'), findsOneWidget);
      await tap('确认');
      expect(
        await tester.runAsync(
          () => Directory('${fixture.store.root.path}/.git').exists(),
        ),
        false,
      );
      await tap('LLM 模型管理');
      await tap('一键接入');
      for (final provider in [
        'ChatGPT API',
        if (Platform.isWindows) 'ChatGPT 订阅',
        'Gemini',
        'DeepSeek',
        'Qwen',
        'GLM',
        'Kimi',
        'Hunyuan',
      ]) {
        expect(find.text(provider), findsOneWidget);
      }
      await capture('providers-390-zh');
      await tap('取消');
      final backTooltip = MaterialLocalizations.of(
        tester.element(find.text('LLM 模型管理').first),
      ).backButtonTooltip;
      await io(() => tester.tap(find.byTooltip(backTooltip)));
      size.value = const Size(320, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final tab in ['MD', 'Git', 'AI', '我的']) {
        await tap(tab);
        await capture('${tab == '我的' ? 'me' : tab.toLowerCase()}-320-zh-2x');
      }
      size.value = const Size(1100, 900);
      await tester.pump();
      await tap('MD');
      await capture('md-wide-zh-2x');
      await io(() => tester.pumpWidget(const SizedBox()));
    },
  );
}
