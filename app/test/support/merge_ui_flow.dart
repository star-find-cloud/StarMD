import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';

import 'isolated_workspace.dart';
import 'merge_fixture.dart';

void mergeUiTests() {
  testWidgets(
    'formal merge UI shares narrow/wide edits and recovery, applies and commits',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final f = (await tester.runAsync(() async {
        final f = MergeFixture(await IsolatedWorkspace.create());
        await f.diverge(
          base: {'a.md': '\ufeff# 标题\r\nbase1\ncontext\nbase2\n尾  '},
          left: {'a.md': '\ufeff# 标题\r\n甲 👩‍💻\ncontext\n甲二\n尾  '},
          right: {'a.md': '\ufeff# 标题\r\n乙\ncontext\n乙二\n尾  '},
        );
        return f;
      }))!;
      addTearDown(f.workspace.dispose);
      final width = ValueNotifier<double>(360);
      final captureKey = GlobalKey();
      addTearDown(width.dispose);
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 500));
          await tester.pump(const Duration(milliseconds: 350));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) async {
        expect(
          finder,
          findsOneWidget,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((w) => w.data)
              .join(' | '),
        );
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 100));
        await io(() => tester.tap(finder));
        await io(() async {});
      }

      Future<void> tap(String text) async {
        debugPrint('Merge UI: $text');
        for (var i = 0; i < 30 && find.text(text).evaluate().isEmpty; i++) {
          await io(() async {});
        }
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

      await io(
        () => tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: ValueListenableBuilder<double>(
              valueListenable: width,
              builder: (context, value, _) => Center(
                child: SizedBox(
                  width: value,
                  child: StarMdApp(store: f.workspace.store),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> capture(String name) async {
        final evidence = Platform.environment['STARMDS_EVIDENCE'];
        if (evidence == null) return;
        await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File('$evidence/$name.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      await tap('Git');
      await tap('Merge');
      expect(find.textContaining(f.ours), findsOneWidget);
      expect(find.textContaining(f.theirs), findsOneWidget);
      await tap('Confirm');
      await tap('a.md');
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      tester.platformDispatcher.localesTestValue = const [Locale('zh')];
      await io(() async {});
      expect(tester.takeException(), isNull);
      await capture('merge-narrow-zh-2x');
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      await io(() async {});
      await click(find.byTooltip('Next block'));
      await click(find.byKey(const ValueKey('merge-3-theirsFirst')));
      await click(find.byTooltip('Previous block'));
      await click(find.byKey(const ValueKey('merge-1-oursFirst')));
      expect(find.textContaining('0 unresolved'), findsOneWidget);
      width.value = 1100;
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('0 unresolved'), findsOneWidget);
      await capture('merge-wide-en');
      await tap('Edit full result');
      final field = find.byType(TextField).last;
      await click(field);
      await tester.enterText(field, '\ufeff# 重写\n合并完成 📝\n尾  ');
      await tester.pump();
      await tap('Confirm');
      expect(find.textContaining('1 unresolved'), findsOneWidget);
      await click(find.byTooltip('Undo'));
      expect(find.textContaining('0 unresolved'), findsOneWidget);
      await click(find.byTooltip('Redo'));
      await click(find.byKey(const ValueKey('merge-0-manual')));
      await click(find.byTooltip('Back'));
      await tap('Merge');
      await tap('a.md');
      expect(find.textContaining('0 unresolved'), findsOneWidget);
      await tap('Preview full result');
      expect(find.text('\ufeff# 重写\n合并完成 📝\n尾  '), findsOneWidget);
      await tap('Cancel');
      await tap('Apply and stage this file');
      await tap('Confirm');
      expect(find.text('Result applied and index verified.'), findsOneWidget);
      expect(await tester.runAsync(() => f.git(['ls-files', '-u'])), isEmpty);
      expect(
        await tester.runAsync(() => File('${f.root}/a.md').readAsBytes()),
        utf8.encode('\ufeff# 重写\n合并完成 📝\n尾  '),
      );
      await tap('Commit merge');
      final fields = find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.byType(TextField),
      );
      for (var i = 0; i < 3; i++) {
        await click(fields.at(i));
        await tester.enterText(
          fields.at(i),
          ['Synthetic', 'test@example.invalid', 'resolved by UI'][i],
        );
        await tester.pump();
      }
      await tap('Confirm');
      expect(find.textContaining('First parent: ${f.ours}'), findsOneWidget);
      await tap('Confirm');
      final parents = await tester.runAsync(
        () => f.git(['rev-list', '--parents', '-n', '1', 'HEAD']),
      );
      expect(parents, endsWith('${f.ours} ${f.theirs}'));
      expect(
        await tester.runAsync(() => f.git(['status', '--porcelain=v1'])),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await io(() => tester.pumpWidget(const SizedBox()));
    },
  );
}
