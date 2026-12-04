import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

import 'package:starmd/main.dart';

void main() {
  testWidgets('capture reference-sized views and preserve AI draft', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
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
      final repo = await Directory('${fixture.container.path}/sc-game')
          .create();
      Future<void> git(List<String> args) async {
        final result = await Process.run('git', ['-C', repo.path, ...args]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await git(['init', '-b', 'main']);
      final dir = await Directory('${repo.path}/灵感').create();
      await File('${dir.path}/示例.md').writeAsString('# 示例');
      await Directory('${dir.path}/草案').create();
      await File('${dir.path}/草案/草图.md').writeAsString('# 草图');
      await File('${repo.path}/游戏设计笔记.md').writeAsString('一个关于探索、发现和链接的故事。');
      await File('${repo.path}/角色设定.md').writeAsString('整理角色与他们之间的关系。');
      await git(['add', '.']);
      await git([
        '-c',
        'user.name=Fixture',
        '-c',
        'user.email=fixture@example.invalid',
        '-c',
        'commit.gpgSign=false',
        'commit',
        '-m',
        'Initial notes',
      ]);
      await File('${repo.path}/游戏设计笔记.md')
          .writeAsString('一个关于探索、发现和链接的故事。\n\n设计草稿');
      final localRoot = fixture.store.root.path;
      await Directory('$localRoot/灵感/草案').create(recursive: true);
      for (final name in ['游戏设计笔记.md', '角色设定.md', '灵感/示例.md', '灵感/草案/草图.md']) {
        await File('${repo.path}/$name').copy('$localRoot/$name');
      }
      final manager = WorkspaceManager(fixture.store);
      await manager.load();
      await manager.openDirectory(repo.path);
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: StarMdApp(store: fixture.store),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pumpAndSettle();
    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/ui-review').create(recursive: true);
        await File('build/ui-review/flutter-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      expect(tester.takeException(), isNull);
    }

    Future<void> checkTree(String rootName, String screenshot) async {
      final root = find.widgetWithText(ListTile, rootName);
      final rootIcon = find.descendant(
        of: root,
        matching: find.byIcon(Icons.folder_open_outlined),
      );
      final rootX = tester.getTopLeft(rootIcon).dx;
      for (final dir in ['灵感', '草案']) {
        await tester.ensureVisible(find.text(dir));
        await tester.tap(find.text(dir));
        await tester.pumpAndSettle();
      }
      double iconX(String label, IconData icon) {
        final row = find
            .ancestor(of: find.text(label), matching: find.byType(Row))
            .first;
        return tester
            .getTopLeft(find.descendant(of: row, matching: find.byIcon(icon)))
            .dx;
      }

      final first = iconX('灵感', Icons.folder_open_outlined);
      final second = iconX('草案', Icons.folder_open_outlined);
      expect(first - rootX, closeTo(22, 1));
      expect(second - first, closeTo(22, 1));
      expect(iconX('示例.md', Icons.description_outlined), closeTo(second, 1));
      expect(
        iconX('草图.md', Icons.description_outlined) - second,
        closeTo(22, 1),
      );
      Scrollable.of(tester.element(root)).position.jumpTo(0);
      await capture(screenshot);
      await tester.ensureVisible(find.text('草案'));
      await tester.tap(find.text('草案'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('灵感'));
      await tester.tap(find.text('灵感'));
      await tester.pumpAndSettle();
    }

    await capture('md');
    await checkTree('sc-game', 'project-depth');
    expect(find.text('sc-game / main'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索文件名'));
    await capture('md-search');
    await tester.tap(find.byTooltip('关闭搜索'));
    await tester.pumpAndSettle();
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
    final local = find.byKey(const ValueKey('workspace-root:local'));
    await tester.ensureVisible(local);
    await tester.runAsync(() async {
      await tester.tap(local);
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await capture('md-local');
    await checkTree('本地文档', 'local-depth');
    tester.view.physicalSize = const Size(320, 1000);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await checkTree('本地文档', 'local-depth-large-text');
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('document-branch')), findsNothing);
    await tester.tap(find.text('灵感'));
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
