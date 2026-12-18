// Run in app/build/offline-review, next to insert_entry_audit_test.dart.
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show RenderFlarkSurface, FlarkSurface;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  for (final low in [false, true]) {
    testWidgets(
      'hover on the other group switches menu after resting (low=$low)',
      (t) async {
        await base.Fixture.open(t, 'Alpha beta', width: 390);
        await right(t, Offset(275, low ? 555 : 100));
        final from = t.getCenter(cmd(low ? 'group-insert' : 'group-paragraph'));
        final to = t.getCenter(cmd(low ? 'group-paragraph' : 'group-insert'));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: from);
        await mouse.moveTo(from);
        await t.pumpAndSettle();
        expect(cmd(low ? 'referenceHtml' : 'heading1'), findsOneWidget);
        for (int i = 1; i <= 12; i++) {
          await mouse.moveTo(Offset.lerp(from, to, i / 12)!);
          await t.pump(const Duration(milliseconds: 18));
        }
        await t.pump(const Duration(milliseconds: 1200));
        await t.pumpAndSettle();
        expect(
          cmd(low ? 'heading1' : 'referenceHtml').hitTestable(),
          findsOneWidget,
          reason: 'from $from to $to',
        );
        await mouse.removePointer();
      },
    );
  }
  for (final last in [false, true]) {
    testWidgets(
      'selection clears the whole BottomSheet including the drag handle (last=$last)',
      (t) async {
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
        final off = raw.indexOf(last ? 'Word31' : 'Word15') + 2;
        ed.revealSource(off, viewportY: p.height - 85);
        await t.pumpAndSettle();
        final point = pos(t, off);
        expect(p.contains(point), isTrue);
        await t.longPressAt(point);
        await t.pumpAndSettle();
        final sel = app.controller.engine.selection;
        expect(sel.isCollapsed, isFalse);
        final r = surface(t);
        final caret = r.caretRectAt(sel.extent);
        final edge = t.getTopLeft(find.byType(BottomSheet)).dy;
        final bottom = r.localToGlobal(caret.bottomLeft).dy;
        final inside = t.getTopLeft(sheet).dy;
        await t.tapAt(const Offset(183, 88));
        await t.pumpAndSettle();
        expect(sheet, findsNothing);
        expect(app.text, raw);
        expect(app.controller.engine.selection, sel);
        debugPrint(
          "selection bottom $bottom, sheet top $edge, controls top $inside",
        );
        expect(
          bottom,
          lessThanOrEqualTo(edge),
          reason:
              'selection bottom $bottom, sheet top $edge, controls top $inside',
        );
      },
    );
  }
  for (final bullet in [false, true]) {
    testWidgets(
      'heading can return to text without removing its list marker (bullet=$bullet)',
      (t) async {
        final raw = bullet ? '- Alpha' : 'Alpha';
        final app = await base.Fixture.open(t, raw);
        await right(t, pos(t, raw.indexOf('Alpha') + 2));
        await choose(t, 'group-paragraph');
        await choose(t, 'heading1');
        final marked = bullet ? '- # Alpha' : '# Alpha';
        expect(app.text, marked);
        await right(t, pos(t, marked.indexOf('Alpha') + 2));
        await choose(t, 'group-paragraph');
        expect(app.controller.engine.canSetHeading(), isTrue);
        expect(t.widget<TextButton>(cmd('paragraph')).onPressed, isNotNull);
        await choose(t, 'paragraph');
        expect(app.text, raw);
        await app.step(const live.Undo());
        expect(app.text, marked);
      },
    );
  }
  for (final eol in ['\n', '\r\n']) {
    testWidgets(
      'source fallback copies the last letter after paste (${eol.length} units per break)',
      (t) async {
        final raw = '> ' * 9 + 'x';
        final app = await base.Fixture.open(t, raw);
        expect(app.controller.engine.sourceMode, isTrue);
        var clip = 'a${eol}b';
        final mock = t.binding.defaultBinaryMessenger;
        mock.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.hasStrings') return {'value': true};
          if (call.method == 'Clipboard.getData') return {'text': clip};
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () => mock.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await right(t, pos(t, raw.length));
        expect(app.controller.engine.selection.extent, raw.length);
        await choose(t, 'paste');
        final engine = app.controller.engine;
        expect(engine.source.endsWith('b'), isTrue);
        await app.step(
          live.SetSelection(engine.source.length - 1, engine.source.length),
        );
        await right(t, pos(t, engine.source.length - 1) + const Offset(2, 0));
        expect(engine.selection.start, engine.source.length - 1);
        expect(engine.selection.end, engine.source.length);
        await choose(t, 'copy');
        expect(clip, 'b');
        expect(engine.source, '${raw}a\nb');
        await app.step(const live.Undo());
        expect(app.text, raw);
      },
    );
  }
}
