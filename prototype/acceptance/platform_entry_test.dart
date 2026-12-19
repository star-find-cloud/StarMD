// Copy next to insert_entry_audit_test.dart in app/build/offline-review/.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/ui/offline_html_viewport.dart';

import 'insert_entry_audit_test.dart' as base;

void main() {
  const raw = 'Before\n\n${base.seat}\n\nAfter';
  final page = find.byType(OfflineHtmlSurface, skipOffstage: false);
  final expand = find.byTooltip('Expand preview');
  final back = find.text('Back to document');
  Future<base.Fixture> start(WidgetTester t, {bool android = false}) async {
    final app = await base.Fixture.open(
      t,
      raw,
      width: android ? 390 : 1260,
      platform: android ? TargetPlatform.android : TargetPlatform.windows,
    );
    for (final name in [
      'Review local dependencies',
      'Run offline',
      'Run just once',
    ]) {
      final button = find.text(name);
      await app.visible(button);
      await app.tap(button);
    }
    await app.visible(expand);
    await t.pumpAndSettle();
    expect(page, findsOneWidget);
    return app;
  }

  Future<void> selectBefore(WidgetTester t, base.Fixture app) async {
    final pos =
        t.getTopLeft(find.byType(live.FlarkEditorWidget)) +
        const Offset(32, 24);
    await t.tapAt(pos);
    await t.pumpAndSettle();
    await app.step(const live.SetSelection(0, 4));
    expect(app.controller.engine.selection.extent, 4);
  }

  Future<void> open(WidgetTester t, base.Fixture app) async {
    await app.tap(expand);
    await app.visible(back);
    expect(t.widget<OfflineHtmlSurface>(page).visible, isTrue);
    expect(t.widget<OfflineHtmlSurface>(page).globalClip, isNull);
  }

  for (final method in ['button', 'system', 'landscape']) {
    testWidgets('Home returns from expanded HTML using $method', (t) async {
      final app = await start(t, android: true);
      final initial = t.state(page);
      if (method == 'landscape') {
        t.widget<OfflineHtmlSurface>(page).onDesktopViewport!(
          const OfflineHtmlViewport(960, 480),
        );
        await t.pumpAndSettle();
        await app.tap(find.text('Landscape').first);
        await app.visible(back);
      } else {
        await open(t, app);
      }
      if (method == 'button') {
        await app.tap(back);
      } else {
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec().encodeMethodCall(
            const MethodCall('popRoute'),
          ),
          (_) {},
        );
      }
      await t.pumpAndSettle();
      expect(back, findsNothing);
      expect(base.editor, findsOneWidget);
      expect(page, findsOneWidget);
      expect(t.state(page), same(initial));
      expect(app.text, raw);
    });
  }
  for (final key in [LogicalKeyboardKey.backspace, LogicalKeyboardKey.escape]) {
    testWidgets('expanded preview owns ${key.keyLabel} after body selection', (
      t,
    ) async {
      final app = await start(t);
      await selectBefore(t, app);
      final sel = app.controller.engine.selection;
      final revision = app.controller.engine.revision;
      await open(t, app);
      await t.runAsync(() => t.sendKeyEvent(key));
      await t.pumpAndSettle();
      expect(app.text, raw);
      expect(app.controller.engine.revision, revision);
      if (key == LogicalKeyboardKey.escape) {
        expect(back, findsNothing);
      } else {
        await app.tap(back);
        await t.pumpAndSettle();
      }
      expect(app.controller.engine.selection, sel);
    });
  }
  testWidgets(
    'expanded page survives find results switching from sidebar to sheet',
    (t) async {
      final app = await start(t);
      await selectBefore(t, app);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await app.visible(base.key('document-find-panel'));
      await app.visible(base.key('document-find-results'));
      await open(t, app);
      final initial = t.state(page);
      await t.binding.setSurfaceSize(const Size(790, 760));
      await t.pumpAndSettle();
      expect(back, findsOneWidget);
      expect(t.state(page), same(initial));
      expect(t.widget<OfflineHtmlSurface>(page).visible, isTrue);
      await app.tap(back);
      await t.pumpAndSettle();
      expect(app.text, raw);
    },
  );
}
