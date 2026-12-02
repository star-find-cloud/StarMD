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

  testWidgets('right-click changes only the fence language and supports undo', (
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
      await openMenu(tester, true);
      await tester.tap(find.text('Code block language'));
      await tester.pumpAndSettle();
    }

    await picker();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).initialValue,
      'go',
    );
    await tester.enterText(find.byType(TextFormField), 'py');
    await tester.tap(find.text('Python'));
    await tester.pumpAndSettle();
    expect(session.text, original.replaceFirst('go', 'python'));
    await picker();
    await tester.enterText(find.byType(TextFormField), 'my-lang');
    await tester.tap(find.text('OK'));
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
