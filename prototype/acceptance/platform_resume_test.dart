// Copy next to insert_entry_audit_test.dart in app/build/offline-review/.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/ui/offline_html_viewport.dart';

import 'insert_entry_audit_test.dart' as base;

void main() {
  const short = 'Before\n\n${base.seat}\n\nAfter';
  final page = find.byType(OfflineHtmlSurface, skipOffstage: false);
  final expand = find.byTooltip('Expand preview');
  final back = find.text('Back to document');
  Future<base.Fixture> start(
    WidgetTester t, {
    bool android = false,
    String raw = short,
  }) async {
    final app = await base.Fixture.open(
      t,
      raw,
      width: android ? 390 : 1260,
      platform: android ? TargetPlatform.android : TargetPlatform.windows,
    );
    if (raw != short) {
      final e = t.state<live.FlarkEditorWidgetState>(
        find.byType(live.FlarkEditorWidget),
      );
      e.revealSource(raw.indexOf(base.seat), viewportY: 64);
      await t.pumpAndSettle();
    }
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

  for (final mode in [
    'android-landscape',
    'android-system',
    'android-mobile',
    'windows',
  ]) {
    final android = mode != 'windows';
    final landscape = android && mode != 'android-mobile';
    testWidgets('return, edit the old selection, undo ($mode)', (t) async {
      final raw =
          'Before\n\n${List.generate(40, (i) => "Line $i").join("\n\n")}\n\n${base.seat}\n\nAfter\n\n${"More\n\n" * 8}';
      final app = await start(t, android: android, raw: raw);
      if (landscape) {
        t.widget<OfflineHtmlSurface>(page).onDesktopViewport!(
          const OfflineHtmlViewport(960, 480),
        );
        await t.pumpAndSettle();
      }
      final target = find.byType(live.FlarkEditorWidget);
      final ed = t.state<live.FlarkEditorWidgetState>(target);
      final focus = t.widget<live.FlarkEditorWidget>(target).focusNode!;
      focus.requestFocus();
      await app.step(const live.SetSelection(0, 4));
      await t.pumpAndSettle();
      ed.revealSource(raw.indexOf(base.seat), viewportY: 42);
      await t.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      final before = ed.viewportAnchor!;
      expect(before.offset, greaterThan(32));
      final initial = t.state(page);
      final sel = app.controller.engine.selection;
      await app.tap(landscape ? find.text('Landscape').first : expand);
      await app.visible(back);
      if (mode == 'android-system') {
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec().encodeMethodCall(
            const MethodCall('popRoute'),
          ),
          (_) {},
        );
      } else {
        await app.tap(back);
      }
      await t.pumpAndSettle();
      expect(back, findsNothing);
      final after = ed.viewportAnchor!;
      expect(t.state(page), same(initial));
      expect(focus.hasPrimaryFocus, isTrue);
      expect(app.controller.engine.selection, sel);
      expect(app.text, raw);
      expect(
        after.offset,
        before.offset,
        reason: 'Before $before, after $after',
      );
      expect(after.y, closeTo(before.y, 1));
      await app.step(const live.InsertText("Test"));
      expect(app.text, raw.replaceRange(0, 4, "Test"));
      expect(ed.viewportAnchor!.offset, lessThan(10));
      await app.step(const live.Undo());
      expect(app.text, raw);
      expect(t.state(page), same(initial));
    });
  }
  for (final narrow in [false, true]) {
    testWidgets('Esc after growing and shrinking twice (shrink=$narrow)', (
      t,
    ) async {
      final app = await start(t);
      await selectBefore(t, app);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await app.visible(base.key('document-find-results'));
      await open(t, app);
      final initial = t.state(page);
      if (narrow) {
        await t.binding.setSurfaceSize(const Size(617, 660));
        await t.pumpAndSettle();
        await t.binding.setSurfaceSize(const Size(1260, 800));
        await t.pumpAndSettle();
        await t.binding.setSurfaceSize(const Size(617, 660));
        await t.pumpAndSettle();
      }
      expect(t.widget<OfflineHtmlSurface>(page).visible, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(back, findsNothing);
      expect(base.key('document-find-results'), findsOneWidget);
      expect(t.state(page), same(initial));
      expect(t.widget<OfflineHtmlSurface>(page).visible, !narrow);
      expect(app.text, short);
    });
  }
}
