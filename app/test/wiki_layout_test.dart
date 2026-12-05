import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';
import 'wiki_review_test.dart' show wikiTap, wikiUiStep;

void main() {
  testWidgets(
    'Wiki guides registration, editing and deletion at narrow widths',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.localesTestValue = const [Locale('zh')];
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final key = GlobalKey();
      const capture = bool.fromEnvironment('WIKI_SCREENSHOTS');
      if (capture) {
        await tester.runAsync(() async {
          final fonts = FontLoader('Roboto')
            ..addFont(
              File('C:/Windows/Fonts/msyh.ttc')
                  .readAsBytes()
                  .then(ByteData.sublistView),
            );
          await fonts.load();
          final icons = FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
          await icons.load();
        });
      }
      Future<void> shot(String name) async {
        expect(tester.takeException(), isNull);
        if (!capture) return;
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final area =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await area.toImage();
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final dir = await Directory('build/windows-debug-acceptance/W76')
                .create(recursive: true);
            await File('${dir.path}/$name.png')
                .writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      Future<void> tap(String label) => wikiTap(tester, find.text(label));
      const path = '维护指南.md', source = '修订结论时，应当重新核对引用的段落。';
      await tester.runAsync(
        () => fixture.store.import(path, utf8.encode('# 文档维护\n\n$source')),
      );
      await wikiUiStep(
        tester,
        () => tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: StarMdApp(store: fixture.store),
          ),
        ),
      );
      await tap('Git');
      await tap('Wiki 知识库');
      expect(find.text('从项目文档开始'), findsOneWidget);
      await shot('wiki-start');
      await tap('构建项目 Wiki');
      expect(find.textContaining('可能产生费用'), findsOneWidget);
      await tap('取消');
      await tap('登记关联');
      await tap(path);
      await tap(source);
      for (final (index, value) in [
        '原文核对',
        '文档维护',
        '结论有修订时，需要核对关联的原文。',
      ].indexed) {
        await tester.enterText(find.byType(EditableText).at(index), value);
      }
      await tap('确认');
      expect(find.text('已定位原文段落'), findsOneWidget);
      expect(find.text('构建项目 Wiki'), findsNothing);
      await shot('wiki-relations');
      tester.view.physicalSize = const Size(320, 720);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(source));
      await shot('wiki-large');
      await tap('原文核对 · 文档维护');
      expect(find.text('选择 Markdown 文档'), findsOneWidget);
      await tap('取消');
      await wikiTap(tester, find.byTooltip('删除'));
      await tap('取消');
      expect(find.text('原文核对 · 文档维护'), findsOneWidget);
      await wikiTap(tester, find.byTooltip('删除'));
      await tap('删除');
      expect(find.text('还没有文档关联'), findsOneWidget);
      expect(find.text('构建项目 Wiki'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      final pair = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(pair.dispose);
      await tester.runAsync(() => divergentWiki(pair.store, pair.container));
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      await wikiUiStep(
        tester,
        () => tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: StarMdApp(store: pair.store),
          ),
        ),
      );
      await tap('Git');
      await tap('Wiki 知识库');
      await tap('审阅 Wiki 合并');
      await shot('wiki-review');
      tester.view.physicalSize = const Size(320, 720);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpAndSettle();
      await tap('采用对方');
      await tester.ensureVisible(find.textContaining('已选裁决'));
      await shot('wiki-decision');
      await tap('取消');
      await tester.ensureVisible(find.text('登记关联'));
      expect(find.text('Wiki 知识库'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
