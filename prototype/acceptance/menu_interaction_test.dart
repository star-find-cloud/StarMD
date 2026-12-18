// Run in app/build/offline-review, next to insert_entry_audit_test.dart.
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show RenderFlarkSurface, FlarkSurface;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ui/offline_html_page.dart';

import 'insert_entry_audit_test.dart' as base;

Finder cmd(String name) => base.key('editor-menu-$name');
final menu = base.key('editor-desktop-menu');
final sheet = base.key('editor-touch-menu');
RenderFlarkSurface surface(WidgetTester t) =>
    t.renderObject<RenderFlarkSurface>(find.byType(FlarkSurface));
Offset pos(WidgetTester t, int offset) {
  final r = surface(t);
  return r.localToGlobal(r.caretRectAt(offset).center);
}

Future<void> right(WidgetTester t, Offset p) async {
  final g = await t.createGesture(
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await g.down(p);
  await g.up();
  await g.removePointer();
  await t.pumpAndSettle();
}

Future<void> choose(WidgetTester t, String name) async {
  await t.runAsync(() => t.tap(cmd(name).hitTestable()));
  await t.pumpAndSettle();
}

void main() {
  for (final mobile in [false, true]) {
    testWidgets(
      'clipboard stays available in source fallback (mobile=$mobile)',
      (t) async {
        final raw = '> ' * 9 + 'x';
        final app = await base.Fixture.open(
          t,
          raw,
          width: mobile ? 390 : 1260,
          platform: mobile ? TargetPlatform.android : TargetPlatform.windows,
        );
        expect(app.controller.engine.sourceMode, isTrue);
        final p = pos(t, 1);
        if (mobile) {
          await t.longPressAt(p);
          await t.pumpAndSettle();
        } else {
          await right(t, p);
        }
        expect(mobile ? sheet : menu, findsOneWidget);
        await choose(t, 'selectAll');
        expect(app.controller.engine.selection.start, 0);
        expect(app.controller.engine.selection.end, raw.length);
        expect(app.text, raw);
      },
    );
  }
  for (final shortcut in [false, true]) {
    testWidgets('bold from menu with shortcut=$shortcut', (t) async {
      final app = await base.Fixture.open(t, 'Alpha beta');
      await app.step(const live.SetSelection(0, 5));
      await right(t, pos(t, 2));
      expect(cmd('bold').hitTestable(), findsOneWidget);
      if (shortcut) {
        await t.runAsync(() async {
          await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await t.sendKeyEvent(LogicalKeyboardKey.keyB);
          await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        });
        await t.pumpAndSettle();
      } else {
        await choose(t, 'bold');
      }
      expect(app.text, '**Alpha** beta');
      expect(menu, findsNothing);
      await app.step(const live.Undo());
      expect(app.text, 'Alpha beta');
    });
  }
  for (final nested in [false, true]) {
    testWidgets(
      'convert a bullet without altering neighbors (nested=$nested)',
      (t) async {
        final raw = nested
            ? '- Parent\n  - Child'
            : '- First\n- Second\n- Third';
        final app = await base.Fixture.open(t, raw);
        final off = raw.indexOf(nested ? 'Parent' : 'Second') + 1;
        await right(t, pos(t, off));
        await choose(t, 'group-paragraph');
        if (nested &&
            t.widget<TextButton>(cmd('paragraph')).onPressed == null) {
          expect(app.text, raw);
          return;
        }
        await choose(t, 'paragraph');
        final doc = app.controller.engine.document;
        final text = app.text;
        int depth(String word) =>
            doc.rowAt(text.indexOf(word) + 1).shells.length;
        if (nested) {
          expect(
            depth('Child'),
            greaterThan(2),
            reason: 'Child was reparented: $text',
          );
        } else {
          expect(depth('First'), 2);
          expect(depth('Third'), 2);
          expect(
            depth('Second'),
            0,
            reason: 'Second should really be a paragraph: $text',
          );
        }
        await app.step(const live.Undo());
        expect(app.text, raw);
      },
    );
  }
  for (final wide in [true, false]) {
    testWidgets('continuous mouse path to HTML, wide=$wide', (t) async {
      final app = await base.Fixture.open(
        t,
        'Alpha beta',
        width: wide ? 1260 : 390,
      );
      await right(t, Offset(wide ? 620 : 275, 555));
      final trigger = cmd('group-insert');
      final from = t.getCenter(trigger);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: from);
      await mouse.moveTo(from);
      await t.pumpAndSettle();
      final target = cmd('referenceHtml');
      expect(target.hitTestable(), findsOneWidget);
      final to = t.getCenter(target);
      final steps = ((to - from).distance / 4).ceil();
      for (var i = 1; i <= steps; i++) {
        await mouse.moveTo(Offset.lerp(from, to, i / steps)!);
        await t.pump(const Duration(milliseconds: 12));
      }
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget, reason: 'from $from to $to');
      await t.runAsync(() async {
        await mouse.down(to);
        await mouse.up();
      });
      await mouse.removePointer();
      await app.visible(base.search);
      expect(base.search, findsOneWidget);
    });
  }
  testWidgets(
    'code language is functional or unavailable for a cross-block selection',
    (t) async {
      const raw = 'Before\n\n~~~dart\nint x = 1;\n~~~\n\nAfter';
      final app = await base.Fixture.open(t, raw);
      await app.step(const live.SetSelection(0, raw.length));
      await right(t, pos(t, raw.indexOf('int x') + 1));
      expect(menu, findsOneWidget);
      if (cmd('codeLanguage').evaluate().isEmpty ||
          t.widget<TextButton>(cmd('codeLanguage')).onPressed == null) {
        return;
      }
      await choose(t, 'codeLanguage');
      expect(app.controller.editingFenceLanguage, isTrue);
    },
  );
  testWidgets('Android sheet keeps the selected word in view', (t) async {
    final raw = List.generate(32, (i) => 'Word$i').join('\n\n');
    final app = await base.Fixture.open(
      t,
      raw,
      width: 390,
      platform: TargetPlatform.android,
    );
    final p = t.getRect(find.byType(live.FlarkEditorWidget));
    final ed = t.state<live.FlarkEditorWidgetState>(
      find.byType(live.FlarkEditorWidget),
    );
    final off = raw.indexOf('Word15') + 2;
    ed.revealSource(off, viewportY: p.height - 85);
    await t.pumpAndSettle();
    final point = pos(t, off);
    expect(p.contains(point), isTrue, reason: '$point outside $p');
    await t.longPressAt(point);
    await t.pumpAndSettle();
    expect(sheet, findsOneWidget);
    final sel = app.controller.engine.selection;
    expect(sel.isCollapsed, isFalse);
    final end = pos(t, sel.end);
    expect(
      end.dy,
      lessThan(t.getTopLeft(sheet).dy),
      reason: 'long press at $point, selection center $end',
    );
  });
  testWidgets('bullets on text below a marker do not remove its running page', (
    t,
  ) async {
    const raw = 'Before\n${base.seat}\nAfter';
    final app = await base.Fixture.open(t, raw);
    for (final name in [
      'Review local dependencies',
      'Run offline',
      'Run just once',
    ]) {
      await app.visible(find.text(name));
      await app.tap(find.text(name));
    }
    await app.visible(find.byTooltip('Expand preview'));
    final page = find.byType(OfflineHtmlSurface, skipOffstage: false);
    final state = t.state(page);
    final ed = t.state<live.FlarkEditorWidgetState>(
      find.byType(live.FlarkEditorWidget),
    );
    final off = raw.indexOf('After') + 1;
    ed.revealSource(off, viewportY: 200);
    await t.pumpAndSettle();
    await right(t, pos(t, off));
    expect(
      app.controller.engine.selection.start,
      greaterThanOrEqualTo(raw.indexOf('After')),
    );
    await choose(t, 'group-paragraph');
    if (t.widget<TextButton>(cmd('bullets')).onPressed == null) {
      expect(app.text, raw);
      return;
    }
    await choose(t, 'bullets');
    expect(page, findsOneWidget, reason: app.text);
    expect(t.state(page), same(state));
  });
}
