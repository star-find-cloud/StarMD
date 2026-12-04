import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:flutter/services.dart';

void main() {
  Future<void> openMenu(WidgetTester tester, bool mouse) async {
    final point =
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

  testWidgets('Copy exports the original Markdown for the selection', (
    tester,
  ) async {
    const header = '| name  | age | sex |';
    const raw =
        '$header\r\n|:---|---:|---|\n| 小明 | 21 | 男 |\r\n\r\n见 [**文档**](a.md)。';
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

    Future<void> copy(int base, int extent, String expected) async {
      clipboard = null;
      controller.input.command(live.SetSelection(base, extent));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(clipboard, expected);
    }

    final text = source.text;
    await copy(header.indexOf('sex') + 3, header.indexOf('name'), header);
    clipboard = null;
    await openMenu(tester, true);
    final labels = MaterialLocalizations.of(
      tester.element(find.byType(LiveDocumentEditor)),
    );
    await tester.tap(find.text(labels.copyButtonLabel));
    await tester.pumpAndSettle();
    expect(clipboard, header);
    await copy(3, 5, 'am');
    await copy(2, text.indexOf('男') + 1, raw.split('\r\n\r\n').first);
    final label = text.indexOf('文档');
    await copy(label, label + 2, '[**文档**](a.md)');
    await copy(0, text.length, raw);
    expect(session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });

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
      final label =
          tester.getTopLeft(find.byType(LiveDocumentEditor)) +
          const Offset(26, 32);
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
          platform: TargetPlatform.windows,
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
        final items = find.byWidgetPredicate((w) => w is PopupMenuItem);
        expect(
          tester
              .widgetList<PopupMenuItem>(items)
              .map((item) => (item.child as Text).data),
          ['向上添加一行', '向下添加一行', '向左添加一列', '向右添加一列', '删除该行', '删除该列'],
        );
        final labels = find.descendant(
          of: items,
          matching: find.byType(RichText),
        );
        final styles = tester
            .widgetList<RichText>(labels)
            .map((label) => label.text.style)
            .toSet();
        expect(styles, hasLength(1));
        expect(
          styles.single?.fontFamily,
          theme.textTheme.bodyMedium!.fontFamily,
        );
        expect(styles.single?.fontWeight, FontWeight.w400);
        expect(session.dirty, false);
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
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        await tester.pumpAndSettle();
        await openMenu(tester, mouse);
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
          await tester.tap(find.text('JavaScript'));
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
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
  }
}
