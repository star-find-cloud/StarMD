import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  testWidgets('capture reference-sized views and preserve AI draft', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('starmd_visual_'),
    ))!;
    addTearDown(() => root.delete(recursive: true));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final key = GlobalKey();
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(
        Future.value(
          ByteData.sublistView(
            await File('C:/Windows/Fonts/msyh.ttc').readAsBytes(),
          ),
        ),
      );
      await loader.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(
        Future.value(
          ByteData.sublistView(
            await File(
              'D:/flutter/flutter-sdk/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
            ).readAsBytes(),
          ),
        ),
      );
      await icons.load();
      for (final name in ['项目资料', '个人笔记', '入门指南']) {
        final dir = await Directory('${root.path}/$name').create();
        await File('${dir.path}/示例.md').writeAsString('# 示例\n\n只用于视觉验收。');
      }
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: StarMdApp(store: DocumentStore(root, WorkspaceQueue())),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('build/ui-review/flutter-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      expect(tester.takeException(), isNull);
    }

    await capture('md');
    await tester.tap(find.text('Git'));
    await capture('git');
    await tester.tap(find.text('AI'));
    await capture('ai');
    await tester.enterText(find.byType(TextField), '保留这份草稿');
    await tester.tap(find.text('我的'));
    await capture('profile');
    await tester.tap(find.text('AI'));
    await tester.pumpAndSettle();
    expect(find.text('保留这份草稿'), findsOneWidget);
    await tester.tap(find.text('MD'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('项目资料'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('示例.md'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
    for (final label in ['源码', '即时编辑', '阅读']) {
      expect(find.text(label), findsNothing);
    }
    await capture('edit');
    await tester.pumpWidget(const SizedBox());
  });
}
