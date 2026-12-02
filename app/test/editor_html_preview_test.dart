import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  testWidgets('previews the hit HTML body without changing editor history', (
    tester,
  ) async {
    const raw =
        'Intro\r\n\r\n~~~~HTML title\r\n<div>A</div>\r\n~~~~\r\n\r\n'
        '> ~~~html\r\n> <p>B</p>\r\n> ~~~\r\n\r\n~~~dart\r\nprint(1);\r\n~~~';
    final bytes = Uint8List.fromList([239, 187, 191, ...utf8.encode(raw)]);
    final session = DocumentSession('preview.md', raw, bytes, true);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(
          body: LiveDocumentEditor(
            controller: controller,
            onPreviewHtml: (html) async {
              await navigator.currentState!.push<void>(
                MaterialPageRoute(
                  builder: (_) => Scaffold(appBar: AppBar(), body: Text(html)),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> menu(String token) async {
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final caret = surface.caretRectAt(source.text.indexOf(token) + 1);
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.down(surface.localToGlobal(caret.center));
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
    }

    Future<void> checkPreview(String token, String expected) async {
      await menu(token);
      final selection = controller.engine.selection;
      final revision = session.revision;
      final dirty = session.dirty;
      await tester.tap(find.text('Run preview'));
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(controller.engine.selection.base, selection.base);
      expect(controller.engine.selection.extent, selection.extent);
      expect(session.revision, revision);
      expect(session.dirty, dirty);
      expect(session.baselineBytes, orderedEquals(bytes));
      expect(
        tester
            .widget<live.FlarkEditorWidget>(find.byType(live.FlarkEditorWidget))
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
    }

    await checkPreview('<div>', '<div>A</div>');
    controller.input.command(
      live.SetSelection.caret(source.text.indexOf('A</div>')),
    );
    controller.input.command(const live.InsertText('draft-'));
    expect(session.dirty, isTrue);
    await tester.pumpAndSettle();
    await checkPreview('draft-', '<div>draft-A</div>');
    await checkPreview('<p>', '<p>B</p>');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(session.text, raw);
    for (final token in ['Intro', 'print']) {
      await menu(token);
      expect(find.text('Run preview'), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
    }
    await menu('<p>');
    controller.input.command(const live.SetCodeLanguage('dart'));
    await tester.tap(find.text('Run preview'));
    await tester.pumpAndSettle();
    expect(find.text('<p>B</p>'), findsNothing);
    await menu('<p>');
    expect(find.text('Run preview'), findsNothing);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    controller.input.command(const live.SetCodeLanguage('html'));
    await tester.pumpAndSettle();
    await checkPreview('<p>', '<p>B</p>');
    controller.input.command(const live.SetSelection.caret(0));
    controller.input.command(
      const live.Paste('~~~html\n<em>pasted</em>\n~~~\n\n'),
    );
    await tester.pumpAndSettle();
    await checkPreview('pasted', '<em>pasted</em>');
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });
}
