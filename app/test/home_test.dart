import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/prototype_widgets.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;

import 'support/isolated_workspace.dart';

void main() {
  testWidgets('Android document actions stay visible on the filled button', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            colorScheme: const ColorScheme.light(
              primary: Colors.black,
              onPrimary: Colors.white,
            ),
          ),
          home: IconTheme(
            data: const IconThemeData(color: Colors.black),
            child: Home(store: fixture.store, onLocale: (_) {}),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    void expectVisibleGlyph(IconData glyph, String tooltip) {
      final button = find.byTooltip(tooltip);
      final label = find.descendant(
        of: button,
        matching: find.byType(RichText),
      );
      final span = tester.widget<RichText>(label).text as TextSpan;
      expect(span.text, String.fromCharCode(glyph.codePoint));
      expect(span.style!.color, Colors.white);
    }

    expectVisibleGlyph(Icons.add, 'Import document');
    await tester.tap(find.byTooltip('Import document'));
    await tester.pumpAndSettle();
    expect(find.text('Local import'), findsOneWidget);
    expect(find.text('New document'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search filenames'));
    await tester.pumpAndSettle();
    expectVisibleGlyph(Icons.check, 'Confirm search');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('action panels follow the platform at the same narrow width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final platform in [
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('Open'),
                onPressed: () => showActionPanel<void>(
                  context: context,
                  builder: (_) => const SimpleDialog(title: Text('Choose')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final panel = tester.getRect(
        find
            .ancestor(of: find.text('Choose'), matching: find.byType(Material))
            .first,
      );
      if (platform == TargetPlatform.windows) {
        expect(panel.center.dy, closeTo(360, 1));
      } else {
        expect(panel.bottom, closeTo(720, 1));
      }
      await tester.tapAt(const Offset(5, 10));
      await tester.pumpAndSettle();
      expect(find.text('Choose'), findsNothing);
    }
  });
  testWidgets('system font updates body and button typography together', (
    tester,
  ) async {
    const channel = MethodChannel('starmd/appearance');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => 'Initial UI');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('starmd_font_'),
    ))!;
    addTearDown(() => root.delete(recursive: true));
    await tester.runAsync(() async {
      await tester.pumpWidget(
        StarMdApp(store: DocumentStore(root, WorkspaceQueue())),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    TextTheme typography() =>
        Theme.of(tester.element(find.byType(Home))).textTheme;
    expect(typography().bodyMedium!.fontFamily, 'Initial UI');
    expect(typography().labelLarge!.fontFamily, 'Initial UI');
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('systemUiFontChanged', 'Updated UI'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(typography().bodyMedium!.fontFamily, 'Updated UI');
    expect(typography().labelLarge!.fontFamily, 'Updated UI');
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows && !Platform.isAndroid);
  for (final width in [320.0, 820.0]) {
    testWidgets('unsupported locale and large system text at $width', (
      tester,
    ) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('starmd_scale_'),
      ))!;
      addTearDown(() => root.delete(recursive: true));
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.localeTestValue = const Locale('fr');
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          StarMdApp(store: DocumentStore(root, WorkspaceQueue())),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('Documents'), findsOneWidget);
      await tester.tap(find.byTooltip('Search filenames'));
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      final hint = find.descendant(
        of: input,
        matching: find.text('Search filenames'),
      );
      final bounds = tester.getRect(input);
      expect(bounds.contains(tester.getTopLeft(hint)), isTrue);
      expect(bounds.contains(tester.getBottomRight(hint)), isTrue);
      expect(
        tester.widget<TextField>(input).decoration!.hintText,
        'Search filenames',
      );
      expect(tester.widget<Text>(hint).style!.color, const Color(0xff777777));
      await tester.enterText(input, 'notes');
      await tester.pumpAndSettle();
      final hintOpacity = find.ancestor(
        of: hint,
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(hintOpacity.first).opacity, 0);
      await tester.tap(find.byTooltip('Confirm search'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isFalse);
      expect(tester.widget<TextField>(input).controller!.text, 'notes');
      await tester.tap(input);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Import document'), findsOneWidget);
      for (final label in ['Git', 'AI', 'Me', 'MD']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets(
    'four tabs and locale changes preserve source draft at narrow width',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('starmd_ui_'),
      ))!;
      addTearDown(() => root.delete(recursive: true));
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = DocumentStore(root, WorkspaceQueue());
      await tester.runAsync(() => store.import('a.md', [65]));
      await tester.runAsync(() async {
        // Exercise an existing installation's manual-save workflow.
        await WorkspaceManager(store).load();
        await tester.pumpWidget(StarMdApp(store: store));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('a.md').first);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      final editor = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      editor.controller.input.command(const live.SetSelection(0, 1));
      editor.controller.input.command(const live.InsertText('draft 中文 📝'));
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Me'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('language')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('简体中文').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('MD'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('a.md').first);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
            .controller
            .source
            .text,
        'draft 中文 📝',
      );
      for (final label in ['源码', '即时编辑', '阅读']) {
        expect(find.text(label), findsNothing);
      }
      expect(find.text('有未保存更改'), findsOneWidget);
      expect(
        await tester.runAsync(() => File('${root.path}/a.md').readAsString()),
        'A',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
