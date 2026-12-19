import 'dart:ui' show SemanticsAction;

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:flutter/services.dart';

void main() {
  Future<void> openMenu(WidgetTester tester, bool mouse, {Offset? at}) async {
    final point =
        at ??
        tester.getTopLeft(find.byType(LiveDocumentEditor)) +
            const Offset(24, 24);
    if (mouse) {
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.down(point);
      await gesture.up();
      await gesture.removePointer();
    } else {
      await tester.longPressAt(point);
    }
    await tester.pumpAndSettle();
  }

  Finder item(String name) => find.byKey(ValueKey('editor-menu-$name'));
  Future<LiveDocumentController> mount(
    WidgetTester tester,
    String raw,
    TargetPlatform platform,
    Size size,
  ) async {
    final session = DocumentSession('menu.md', raw, Uint8List(0), false);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    await tester.binding.setSurfaceSize(size);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.binding.setSurfaceSize(null);
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(
          body: LiveDocumentEditor(
            controller: controller,
            onInsertHtmlReference: () async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Offset at(WidgetTester tester, int offset) {
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    return surface.localToGlobal(surface.caretRectAt(offset).center);
  }

  for (final desktop in [true, false]) {
    testWidgets('source fallback offers only clipboard commands ($desktop)', (
      tester,
    ) async {
      final raw = '> ' * 9 + 'x';
      final controller = await mount(
        tester,
        raw,
        desktop ? TargetPlatform.windows : TargetPlatform.android,
        const Size(390, 800),
      );
      expect(controller.engine.sourceMode, isTrue);
      await openMenu(tester, desktop, at: at(tester, 1));
      expect(item('selectAll'), findsOneWidget);
      expect(item('bold'), findsNothing);
      expect(item('group-insert'), findsNothing);
      expect(item('referenceHtml'), findsNothing);
      await tester.tap(item('selectAll'));
      await tester.pumpAndSettle();
      expect(controller.engine.selection.start, 0);
      expect(controller.engine.selection.end, raw.length);
      expect(controller.engine.source, raw);
      expect(controller.engine.history.canUndo, isFalse);
    });
  }

  for (final below in [true, false]) {
    testWidgets('hover reaches vertically adjacent submenu (below=$below)', (
      tester,
    ) async {
      await mount(
        tester,
        'Alpha beta',
        TargetPlatform.windows,
        const Size(390, 800),
      );
      await openMenu(tester, true, at: Offset(275, below ? 60 : 555));
      final trigger = item(below ? 'group-paragraph' : 'group-insert');
      final from = tester.getCenter(trigger);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: from);
      await mouse.moveTo(from);
      await tester.pumpAndSettle();
      final target = item(below ? 'bullets' : 'referenceHtml');
      final to = tester.getCenter(target);
      expect(below ? to.dy > from.dy : to.dy < from.dy, isTrue);
      final steps = ((to - from).distance / 4).ceil();
      for (var i = 1; i <= steps; i++) {
        await mouse.moveTo(Offset.lerp(from, to, i / steps)!);
        await tester.pump(const Duration(milliseconds: 12));
      }
      expect(target.hitTestable(), findsOneWidget);
      await mouse.removePointer();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('converting a middle bullet detaches it and undoes in one step', (
    tester,
  ) async {
    const raw = '- First\n- Second\n- Third';
    final controller = await mount(
      tester,
      raw,
      TargetPlatform.windows,
      const Size(800, 600),
    );
    await openMenu(tester, true, at: at(tester, raw.indexOf('Second') + 1));
    await tester.tap(item('group-paragraph'));
    await tester.pumpAndSettle();
    await tester.tap(item('paragraph'));
    await tester.pumpAndSettle();
    const expected = '- First\n\nSecond\n\n- Third';
    expect(controller.engine.source, expected);
    final doc = controller.engine.document;
    expect(doc.rowAt(expected.indexOf('Second') + 1).shells, isEmpty);
    expect(doc.rowAt(expected.indexOf('First') + 1).shells, hasLength(2));
    expect(doc.rowAt(expected.indexOf('Third') + 1).shells, hasLength(2));
    expect(controller.input.command(const live.Undo()), isTrue);
    expect(controller.engine.source, raw);
    expect(controller.engine.history.canUndo, isFalse);
  });

  testWidgets('fence language is disabled across blocks but works inside', (
    tester,
  ) async {
    const raw = 'Before\n\n```dart\nint x = 1;\n```\n\nAfter';
    final controller = await mount(
      tester,
      raw,
      TargetPlatform.windows,
      const Size(800, 600),
    );
    final offset = raw.indexOf('int x') + 2;
    controller.input.command(const live.SelectAll());
    await tester.pumpAndSettle();
    await openMenu(tester, true, at: at(tester, offset));
    expect(tester.widget<TextButton>(item('codeLanguage')).onPressed, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    controller.input.command(live.SetSelection(offset, offset));
    await tester.pumpAndSettle();
    await openMenu(tester, true, at: at(tester, offset));
    await tester.tap(item('codeLanguage'));
    await tester.pumpAndSettle();
    expect(controller.editingFenceLanguage, isTrue);
    expect(find.byType(TextField), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.engine.source, raw);
  });

  testWidgets('Android preserves the last word and undo across sheet cancel', (
    tester,
  ) async {
    final raw = List.generate(32, (i) => 'Word$i').join('\n\n');
    final controller = await mount(
      tester,
      raw,
      TargetPlatform.android,
      const Size(390, 800),
    );
    final state = tester.state<live.FlarkEditorWidgetState>(
      find.byType(live.FlarkEditorWidget),
    );
    final offset = raw.lastIndexOf('Word31') + 2;
    state.revealSource(offset, viewportY: 700);
    await tester.pumpAndSettle();
    final point = at(tester, offset);
    await openMenu(tester, false, at: point);
    final selection = controller.engine.selection;
    expect(selection.isCollapsed, isFalse);
    final sheet = find.byKey(const ValueKey('editor-touch-menu'));
    final render = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final caret = render.caretRectAt(selection.extent);
    final bottom = render.localToGlobal(caret.bottomLeft).dy;
    expect(bottom, lessThan(tester.getTopLeft(find.byType(BottomSheet)).dy));
    await tester.tapAt(const Offset(200, 100));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(controller.engine.selection, selection);
    expect(controller.engine.source, raw);
    expect(controller.engine.history.canUndo, isFalse);
    expect((at(tester, offset).dy - point.dy).abs(), lessThan(2));
  });

  testWidgets(
    'fallback CRLF paste preserves raw newlines and copies the last letter',
    (tester) async {
      final raw = '> ' * 9 + 'x\r\nlast';
      final controller = await mount(
        tester,
        raw,
        TargetPlatform.windows,
        const Size(800, 600),
      );
      expect(controller.engine.sourceMode, isTrue);
      var clip = 'a\r\nb';
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        if (call.method == 'Clipboard.getData') return {'text': clip};
        if (call.method == 'Clipboard.setData') {
          clip = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await openMenu(
        tester,
        true,
        at: at(tester, controller.engine.source.length),
      );
      await tester.tap(item('paste'));
      await tester.pumpAndSettle();
      final logical = raw.replaceAll('\r\n', '\n') + 'a\nb';
      expect(controller.engine.source, logical);
      expect(controller.source.session.text, raw + 'a\r\nb');
      final end = logical.length;
      controller.input.command(live.SetSelection(end - 1, end));
      await tester.pumpAndSettle();
      await openMenu(
        tester,
        true,
        at: at(tester, end - 1) + const Offset(2, 0),
      );
      await tester.tap(item('copy'));
      await tester.pumpAndSettle();
      expect(clip, 'b');
      expect(controller.input.command(const live.Undo()), isTrue);
      expect(controller.source.session.text, raw);
      expect(controller.input.command(const live.Redo()), isTrue);
      expect(controller.source.session.text, raw + 'a\r\nb');
    },
  );

  for (final below in [true, false]) {
    testWidgets('resting on a sibling switches the stacked submenu ($below)', (
      tester,
    ) async {
      await mount(
        tester,
        'Alpha beta',
        TargetPlatform.windows,
        const Size(390, 800),
      );
      await openMenu(tester, true, at: Offset(275, below ? 60 : 555));
      final from = tester.getCenter(
        item(below ? 'group-paragraph' : 'group-insert'),
      );
      final to = tester.getCenter(
        item(below ? 'group-insert' : 'group-paragraph'),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: from);
      await mouse.moveTo(from);
      await tester.pumpAndSettle();
      for (var i = 1; i <= 12; i++) {
        await mouse.moveTo(Offset.lerp(from, to, i / 12)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        item(below ? 'referenceHtml' : 'heading1').hitTestable(),
        findsOneWidget,
      );
      await mouse.removePointer();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('a list heading returns to text without dropping its marker', (
    tester,
  ) async {
    const raw = '- First\n- Second';
    final controller = await mount(
      tester,
      raw,
      TargetPlatform.windows,
      const Size(800, 600),
    );
    Future<void> act(String action) async {
      final offset = controller.engine.source.indexOf('First') + 1;
      await openMenu(tester, true, at: at(tester, offset));
      await tester.tap(item('group-paragraph'));
      await tester.pumpAndSettle();
      await tester.tap(item(action));
      await tester.pumpAndSettle();
    }

    await act('heading1');
    const marked = '- # First\n- Second';
    expect(controller.engine.source, marked);
    await act('paragraph');
    expect(controller.engine.source, raw);
    expect(controller.input.command(const live.Undo()), isTrue);
    expect(controller.engine.source, marked);
  });

  testWidgets('Copy exports the original Markdown for the selection', (
    tester,
  ) async {
    const header = '| name  | age | sex |';
    const raw =
        '$header\r\n|:---|---:|---|\n| 小明 | 21 | 男 |\r\n\r\n'
        r'| **中文  A21🙂 \| 值**  |'
        '\r\n| --- |\n| 单列 |\r\n\r\n见 [**文档**](a.md)。';
    final session = DocumentSession('a.md', raw, Uint8List(0), false);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LiveDocumentEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    final editor = tester.widget<live.FlarkEditorWidget>(
      find.byType(live.FlarkEditorWidget),
    );
    editor.focusNode!.requestFocus();
    await tester.pump();
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'];
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    Future<void> copyWithKeyboard(String expected) async {
      clipboard = null;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(clipboard, expected);
    }

    Future<void> copy(int base, int extent, String expected) async {
      controller.input.command(live.SetSelection(base, extent));
      await copyWithKeyboard(expected);
    }

    Future<void> copyWithMenu(String expected) async {
      clipboard = null;
      await openMenu(tester, true);
      final labels = MaterialLocalizations.of(
        tester.element(find.byType(LiveDocumentEditor)),
      );
      await tester.tap(find.text(labels.copyButtonLabel));
      await tester.pumpAndSettle();
      expect(clipboard, expected);
    }

    final text = source.text;
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    Offset at(int offset) =>
        surface.localToGlobal(surface.caretRectAt(offset).center);
    final name = header.indexOf('name');
    final left = at(name);
    final right = at(name + 'name'.length);
    for (final (start, end) in [(left, right), (right, left)]) {
      await tester.dragFrom(start, end - start, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await copyWithKeyboard('name');
    }

    final word = at(name + 2);
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await copyWithKeyboard('name');
    await copyWithMenu('name');

    await copy(0, name + 4, 'name');
    await copy(header.indexOf('sex') + 3, name, header);
    await copyWithMenu(header);
    await copy(3, 5, 'am');
    final age = header.indexOf('age');
    final sex = header.indexOf('sex');
    await copy(age + 3, age, 'age');
    await copy(sex, sex + 3, 'sex');
    await copy(name, age + 3, 'name  | age');
    await copy(name, text.indexOf('男') + 1, raw.split('\r\n\r\n').first);
    const rich = r'中文  A21🙂 \| 值';
    final richStart = text.indexOf(rich);
    await copy(richStart, richStart + rich.length, '**$rich**');
    final emoji = text.indexOf('🙂');
    await copy(emoji, emoji + '🙂'.length, '🙂');
    final pipe = text.indexOf(r'\|');
    await copy(pipe, pipe + 2, r'\|');
    final single = text.indexOf('单列');
    await copy(single + 2, single, '单列');
    await copy(single - 2, single + 4, '单列');
    final label = text.indexOf('文档');
    await copy(label, label + 2, '[**文档**](a.md)');
    controller.input.command(const live.SelectAll());
    await copyWithKeyboard(raw);
    expect(session.text, raw);
    expect(session.revision, 0);
    expect(session.dirty, isFalse);
    expect(controller.engine.history.checkpoint().undo, isEmpty);
    expect(controller.engine.history.checkpoint().redo, isEmpty);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });

  for (final desktop in [true, false]) {
    testWidgets(
      'selected text uses real styles; cancel and undo preserve source ($desktop)',
      (tester) async {
        const raw = 'Alpha beta';
        final session = DocumentSession('note.md', raw, Uint8List(0), false);
        final source = SourceTextController(session);
        final controller = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: Brightness.dark,
              platform: desktop
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
            ),
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();
        final render = tester.renderObject<RenderFlarkSurface>(
          find.byType(FlarkSurface),
        );
        final point = render.localToGlobal(render.caretRectAt(2).center);
        final menu = find.byKey(
          ValueKey(desktop ? 'editor-desktop-menu' : 'editor-touch-menu'),
        );
        final bold = find.byKey(const ValueKey('editor-menu-bold'));
        final editor = tester.widget<live.FlarkEditorWidget>(
          find.byType(live.FlarkEditorWidget),
        );
        editor.focusNode!.requestFocus();
        controller.input.command(const live.SetSelection(0, 5));
        await tester.pumpAndSettle();
        await openMenu(tester, desktop, at: point);
        final selection = controller.engine.selection;
        expect(tester.widget<Material>(menu).color, Colors.white);
        if (desktop) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          final sheet = find.byType(BottomSheet);
          await tester.dragFrom(
            tester.getRect(sheet).topCenter + const Offset(0, 14),
            const Offset(0, 250),
          );
        }
        await tester.pumpAndSettle();
        expect(menu, findsNothing);
        expect(source.text, raw);
        expect(controller.engine.selection, selection);
        expect(controller.engine.history.canUndo, isFalse);

        await openMenu(tester, desktop, at: point);
        expect(tester.widget<TextButton>(bold).onPressed, isNotNull);
        if (desktop) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        } else {
          await tester.tap(bold);
        }
        await tester.pumpAndSettle();
        expect(source.text, '**Alpha** beta');
        expect(editor.focusNode!.hasPrimaryFocus, isTrue);
        expect(controller.input.command(const live.Undo()), isTrue);
        expect(source.text, raw);
        expect(controller.input.command(const live.Redo()), isTrue);
        expect(source.text, '**Alpha** beta');

        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
  }

  for (final width in [630.0, 320.0]) {
    testWidgets(
      'desktop submenu stays in bounds near the lower right ($width)',
      (tester) async {
        final session = DocumentSession(
          'note.md',
          'Alpha beta',
          Uint8List(0),
          false,
        );
        final source = SourceTextController(session);
        final controller = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        await tester.binding.setSurfaceSize(Size(width, 340));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();
        await openMenu(tester, true, at: Offset(width - 4, 315));
        final bold = find.byKey(const ValueKey('editor-menu-bold'));
        expect(bold, findsNothing);
        final cut = find.byKey(const ValueKey('editor-menu-cut'));
        expect(tester.widget<TextButton>(cut).onPressed, isNull);
        final group = find.byKey(const ValueKey('editor-menu-group-paragraph'));
        await tester.tap(group);
        await tester.pumpAndSettle();
        final main = tester.getRect(
          find.byKey(const ValueKey('editor-desktop-menu')),
        );
        final sub = tester.getRect(
          find.byKey(const ValueKey('editor-desktop-submenu')),
        );
        expect(sub.left, greaterThanOrEqualTo(0));
        expect(sub.top, greaterThanOrEqualTo(0));
        expect(sub.right, lessThanOrEqualTo(width));
        expect(sub.bottom, lessThanOrEqualTo(340));
        expect(sub.overlaps(main), isFalse);
        if (width > 400) {
          expect(sub.right, lessThan(main.left));
        } else {
          expect(sub.bottom, lessThan(main.top));
        }
        final heading = find.byKey(const ValueKey('editor-menu-heading1'));
        await tester.ensureVisible(heading);
        await tester.tap(heading);
        await tester.pumpAndSettle();
        expect(source.text, '# Alpha beta');
        expect(controller.input.command(const live.Undo()), isTrue);
        expect(source.text, 'Alpha beta');
        await tester.pumpAndSettle();
        if (width > 400) {
          await openMenu(tester, true);
          await tester.tap(group);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('editor-menu-bullets')));
          await tester.pumpAndSettle();
          expect(source.text, '- Alpha beta');
          await openMenu(tester, true);
          await tester.tap(group);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('editor-menu-paragraph')));
          await tester.pumpAndSettle();
          expect(source.text, 'Alpha beta');
          expect(controller.input.command(const live.Undo()), isTrue);
          expect(source.text, '- Alpha beta');
          expect(controller.input.command(const live.Undo()), isTrue);
          expect(source.text, 'Alpha beta');
        }
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
  }

  testWidgets('clicking the language edits it in place and supports undo', (
    tester,
  ) async {
    const original = '~~~~go title=demo\r\nprint(1)\n~~~~\r\n\n```go\nx\n```';
    final session = DocumentSession('a.md', original, Uint8List(0), false);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LiveDocumentEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> picker() async {
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final header = surface.codeLanguageRect(0)!;
      final label = surface.localToGlobal(
        header.centerLeft + const Offset(10, 0),
      );
      await tester.tapAt(label);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(TextField)).contains(label), isTrue);
    }

    await picker();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'go',
    );
    await tester.enterText(find.byType(TextField), 'py');
    await tester.tap(find.text('Python'));
    await tester.pumpAndSettle();
    expect(session.text, original.replaceFirst('go', 'python'));
    await picker();
    await tester.enterText(find.byType(TextField), 'my-lang');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(session.text, original.replaceFirst('go', 'my-lang'));
    controller.input.command(const live.Undo());
    expect(session.text, original.replaceFirst('go', 'python'));
    controller.input.command(const live.Undo());
    expect(session.text, original);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });

  for (final mouse in [false, true]) {
    testWidgets(
      '${mouse ? 'secondary click' : 'long press'} on a table cell shows exactly six table actions',
      (tester) async {
        const markdown = '| A | B |\n| --- | --- |\n| x | y |';
        final session = DocumentSession('a.md', markdown, Uint8List(0), false);
        final source = SourceTextController(session);
        final controller = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        final theme = ThemeData(
          platform: mouse ? TargetPlatform.windows : TargetPlatform.android,
          fontFamily: mouse ? 'TestMouseFont' : 'TestTouchFont',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();
        await openMenu(tester, mouse);
        final labels = [
          for (final action in [
            'rowAbove',
            'rowBelow',
            'columnLeft',
            'columnRight',
            'deleteRow',
            'deleteColumn',
          ])
            const Strings(true).get(action),
        ];
        final edits = find.byWidgetPredicate(
          (w) =>
              w is TextButton &&
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('editor-menu-'),
        );
        expect(edits, findsNWidgets(6));
        for (final label in labels) {
          final text = find.text(label);
          expect(text, findsOneWidget);
          final effective = DefaultTextStyle.of(tester.element(text)).style;
          expect(effective.fontFamily, theme.textTheme.bodyMedium!.fontFamily);
          expect(effective.fontWeight, FontWeight.w400);
        }
        expect(session.dirty, false);
        await tester.tap(find.byKey(const ValueKey('editor-menu-rowBelow')));
        await tester.pumpAndSettle();
        expect(source.text, isNot(markdown));
        expect(controller.input.command(const live.Undo()), isTrue);
        expect(source.text, markdown);

        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
    testWidgets(
      '${mouse ? 'secondary click' : 'long press'} opens block list and inserts code',
      (tester) async {
        final session = DocumentSession('a.md', '', Uint8List(0), false);
        final source = SourceTextController(session);
        final controller = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              platform: mouse ? TargetPlatform.windows : TargetPlatform.android,
            ),
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();
        await openMenu(tester, mouse);
        if (mouse) {
          await tester.tap(
            find.byKey(const ValueKey('editor-menu-group-insert')),
          );
          await tester.pumpAndSettle();
        }
        for (final label in ['Table', 'Code block', 'Quote']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(session.dirty, false);
        await tester.tap(find.text('Code block'));
        await tester.pumpAndSettle();
        expect(source.text, contains('```\n\n```'));
        expect(controller.engine.selection.extent, 4);
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        expect(find.text('JavaScript'), findsOneWidget);
        if (mouse) {
          final traversal = tester.semantics.simulatedAccessibilityTraversal();
          final field = tester.getSemantics(find.byType(EditableText));
          expect(traversal, contains(field));
          expect(
            field.getSemanticsData().hasAction(SemanticsAction.setText),
            isTrue,
          );
          final choice = traversal.singleWhere(
            (node) => node.label == 'JavaScript',
          );
          expect(
            choice.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );
          choice.owner!.performAction(choice.id, SemanticsAction.tap);
        } else {
          await tester.enterText(find.byType(TextField), 'custom-lang');
          await tester.testTextInput.receiveAction(TextInputAction.done);
        }
        await tester.pumpAndSettle();
        final language = mouse ? 'javascript' : 'custom-lang';
        expect(source.text, contains('```$language\n\n```'));
        expect(find.byType(TextField), findsNothing);
        expect(controller.engine.selection.extent, 4 + language.length);
        expect(
          tester
              .widget<live.FlarkEditorWidget>(
                find.byType(live.FlarkEditorWidget),
              )
              .focusNode!
              .hasPrimaryFocus,
          isTrue,
        );
        controller.input.sourceMode(true);
        await tester.pumpAndSettle();
        expect(find.textContaining('Source mode'), findsNothing);
        controller.input.sourceMode(false);
        await tester.pumpAndSettle();
        final original = session.text;
        final revision = session.revision;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(controller.input.value.selection.extentOffset, 0);
        expect(session.revision, revision);
        controller.input.command(const live.Paste('标题'));
        expect(session.text, '标题\n$original');
        controller.input.command(const live.Undo());
        expect(session.text, original);
        final row = controller.engine.document.projection.rows.first;
        controller.input.command(live.PlaceCaret(row.index, row.text.length));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(controller.input.value.selection.extentOffset, original.length);
        const appended = '正文';
        controller.input.command(const live.Paste(appended));
        expect(session.text, '$original$appended');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
  }
}
