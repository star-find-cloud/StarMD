import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/main.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

void main() {
  test('old display preferences remain light', () {
    expect(Preferences.fromJson(Preferences().toJson()).dark, isFalse);
    expect(Preferences.fromJson(Preferences(dark: true).toJson()).dark, isTrue);
  });

  for (final mobile in [false, true]) {
    testWidgets('outline scrolls without editing, overlay=$mobile', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.view.physicalSize = Size(mobile ? 360 : 960, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> interact(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await Future<void>.delayed(const Duration(milliseconds: 350));
        });
        await tester.pumpAndSettle();
      }

      final root = fixture.store.root.path;
      final source =
          '# Start 📝\r\n\r\n~~~\r\n# Fake\r\n~~~\r\n\r\n${'body\r\n\r\n' * 600}## Finish\r\n';
      await interact(() async {
        await fixture.store.import('read.md', utf8.encode(source));
        await Directory('$root/hidden/empty').create(recursive: true);
        await File('$root/hidden/a.txt').writeAsString('text');
        await Directory('$root/parent/nested').create(recursive: true);
        await File('$root/parent/nested/a.MARKDOWN').writeAsString('text');
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              platform: mobile
                  ? TargetPlatform.android
                  : TargetPlatform.windows,
            ),
            home: Home(store: fixture.store, onLocale: (_) {}),
          ),
        );
      });
      expect(find.text('hidden'), findsNothing);
      expect(find.text('parent'), findsOneWidget);
      await interact(() => tester.tap(find.text('read.md')));
      final editor = find.byType(LiveDocumentEditor);
      final before = tester.getRect(editor);
      final controller = tester.widget<LiveDocumentEditor>(editor).controller;
      final selection = controller.engine.selection;
      Future<void> open() async {
        await tester.tap(find.byTooltip('Document outline'));
        await tester.pumpAndSettle();
        final panel = tester.widget<Material>(
          find.byKey(const ValueKey('document-outline')),
        );
        expect(panel.color, const Color(0xfff5f5f5));
        expect(panel.surfaceTintColor, Colors.transparent);
        if (mobile) {
          final drawer = tester.widget<Drawer>(find.byType(Drawer));
          expect(drawer.backgroundColor, panel.color);
          expect(drawer.surfaceTintColor, Colors.transparent);
        }
        expect(find.text('Fake'), findsNothing);
        expect(find.text('Finish'), findsOneWidget);
      }

      await open();
      if (mobile) {
        expect(tester.getRect(editor), before);
        await tester.tap(find.byTooltip('Close outline'));
        await tester.pumpAndSettle();
        expect(find.text('Finish'), findsNothing);
        await open();
        await tester.tapAt(const Offset(355, 200));
        await tester.pumpAndSettle();
        expect(find.text('Finish'), findsNothing);
        await open();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Finish'), findsNothing);
        await open();
      } else {
        expect(
          tester.getRect(editor).right,
          lessThan(tester.getRect(find.text('Finish')).left),
        );
      }
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();
      final scroll = find
          .descendant(of: editor, matching: find.byType(Scrollable))
          .first;
      expect(
        tester.state<ScrollableState>(scroll).position.pixels,
        greaterThan(500),
      );
      expect(controller.engine.selection, selection);
      expect(controller.source.session.text, source);
      expect(controller.source.session.dirty, isFalse);
      if (!mobile) {
        await tester.tap(find.byIcon(Icons.close).first);
        await tester.pumpAndSettle();
      }
      expect(find.text('Finish'), findsNothing);
      if (mobile) {
        expect(tester.getRect(editor), before);
      } else {
        // Closing the outline now leaves both side panes closed. Opening
        // Files explicitly restores the original split layout.
        expect(tester.getRect(editor).width, greaterThan(before.width));
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-files')));
        await tester.pumpAndSettle();
        expect(tester.getRect(editor), before);
        await open();
        controller.input.command(
          live.SetSelection(0, controller.engine.source.length),
        );
        controller.input.command(
          const live.InsertText('First paragraph\n\nNext paragraph'),
        );
        await tester.pumpAndSettle();
        expect(find.text('First paragraph'), findsOneWidget);
        expect(find.text('Next paragraph'), findsOneWidget);
        expect(find.text('Finish'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('theme survives restarting and can return to light', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    Future<void> settle(Future<void> Function() action) async {
      await tester.runAsync(() async {
        await action();
        await Future<void>.delayed(const Duration(milliseconds: 350));
      });
      await tester.pumpAndSettle();
    }

    Future<void> start() =>
        settle(() => tester.pumpWidget(StarMdApp(store: fixture.store)));
    Brightness brightness() =>
        Theme.of(tester.element(find.byType(Home))).brightness;
    final darkTheme = find.byKey(const ValueKey('dark-theme'));
    Future<void> toggle() async {
      await tester.tap(find.text('Me'));
      await tester.pumpAndSettle();
      expect(darkTheme, findsNothing);
      await tester.tap(find.text('Preferences'));
      await tester.pumpAndSettle();
      expect(darkTheme.hitTestable(), findsOneWidget);
      await settle(() => tester.tap(darkTheme));
    }

    await tester.runAsync(
      () => fixture.store.import('colors.md', utf8.encode('# Title')),
    );
    Future<void> checkOutline(Color expected) async {
      await settle(() => tester.tap(find.text('colors.md').first));
      await tester.tap(find.byTooltip('Document outline'));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('document-outline'));
      expect(tester.widget<Material>(panel).color, expected);
      expect(
        Theme.of(tester.element(panel)).colorScheme.surfaceContainerLow,
        expected,
      );
      await tester.tap(
        find.descendant(of: panel, matching: find.byIcon(Icons.close)),
      );
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    await start();
    expect(brightness(), Brightness.light);
    await checkOutline(const Color(0xfff5f5f5));
    await toggle();
    expect(brightness(), Brightness.dark);
    await tester.pumpWidget(const SizedBox());
    await start();
    expect(brightness(), Brightness.dark);
    await checkOutline(const Color(0xff21242a));
    await tester.tap(find.byTooltip('Import document'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Local import'))).brightness,
      Brightness.light,
    );
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    await toggle();
    expect(brightness(), Brightness.light);
    await tester.pumpWidget(const SizedBox());
  });
}
