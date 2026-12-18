import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

import 'support/isolated_workspace.dart';

void main() {
  for (final (key, before) in [
    (LogicalKeyboardKey.arrowUp, true),
    (LogicalKeyboardKey.arrowLeft, true),
    (LogicalKeyboardKey.arrowDown, false),
    (LogicalKeyboardKey.arrowRight, false),
  ]) {
    testWidgets('closed plain fence: $key creates no edit until typing', (
      tester,
    ) async {
      const original = '~~~dart\nfirst\nlast\n~~~';
      final (session, doc) = await _open(tester, original);
      final row = doc.engine.document.projection.rows.single;
      doc.input.command(
        live.PlaceCaret(row.index, before ? 0 : row.text.length),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(session.text, original);
      expect(session.dirty, isFalse);
      expect(doc.engine.history.canUndo, isFalse);
      expect(
        doc.input.value.selection.extentOffset,
        before ? 0 : original.length,
      );

      final value = doc.input.value;
      tester.testTextInput.updateEditingValue(
        value.replaced(value.selection, '正文'),
      );
      await tester.pumpAndSettle();
      final edited = before ? '正文\n$original' : '$original\n正文';
      expect(session.text, edited);
      doc.input.command(const live.Undo());
      expect(session.text, original);
      doc.input.command(const live.Redo());
      expect(session.text, edited);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('plain fence: taps above and below put paste outside the code', (
    tester,
  ) async {
    const original = '~~~dart\ncode\n~~~';
    final (session, doc) = await _open(tester, original, android: true);
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final top = surface.localToGlobal(const Offset(35, 12));
    final bottom = surface.localToGlobal(Offset(35, 300));
    for (final (point, before) in [(top, true), (bottom, false)]) {
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(session.text, original);
      expect(session.dirty, isFalse);
      expect(doc.engine.history.canUndo, isFalse);
      expect(
        doc.input.value.selection.extentOffset,
        before ? 0 : original.length,
      );
      doc.input.command(const live.Paste('正文'));
      expect(session.text, before ? '正文\n$original' : '$original\n正文');
      doc.input.command(const live.Undo());
      await tester.pumpAndSettle();
      expect(session.text, original);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hand-typed fence completion exits in both directions', (
    tester,
  ) async {
    final (session, doc) = await _open(tester, '');
    // Send the opener and the language in one input transaction, as when the
    // platform commits the typed line, then let Return close the fence.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '```dart',
        selection: TextSelection.collapsed(offset: 7),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final closed = session.text;
    expect(closed, '```dart\n\n```');
    final revision = session.revision;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(session.revision, revision);
    expect(doc.input.value.selection.extentOffset, closed.length);
    doc.input.command(const live.Paste('正文'));
    expect(session.text, '$closed\n正文');
    doc.input.command(const live.Undo());
    expect(session.text, closed);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('real paragraphs are reused on both sides of a populated fence', (
    tester,
  ) async {
    const original = 'above\n~~~dart\nfirst\nlast\n~~~\nbelow';
    final (session, doc) = await _open(tester, original);
    final row = doc.engine.document.projection.rows.firstWhere((r) => r.fenced);
    for (final (down, expected) in [
      (false, 'above!\n~~~dart\nfirst\nlast\n~~~\nbelow'),
      (true, 'above\n~~~dart\nfirst\nlast\n~~~\nbelow!'),
    ]) {
      doc.input.command(live.PlaceCaret(row.index, down ? row.text.length : 5));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        down ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(session.dirty, isFalse);
      doc.input.command(const live.Paste('!'));
      expect(session.text, expected);
      doc.input.command(const live.Undo());
      expect(session.text, original);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an unclosed fence does not gain an outside paragraph', (
    tester,
  ) async {
    const original = '~~~dart\nfirst\nlast';
    final (session, doc) = await _open(tester, original);
    final row = doc.engine.document.projection.rows.last;
    doc.input.command(live.PlaceCaret(row.index, row.text.length));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(doc.input.fenceBoundaryBefore, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(session.text, '$original\n  \n  ');
    expect(doc.engine.document.caretRow.fenced, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  for (final before in [true, false]) {
    testWidgets(
      '中文 composition and BOM/CRLF save at fence boundary (before=$before)',
      (tester) async {
        const raw = '~~~dart\r\ncode  \r\n~~~';
        const initial = '\uFEFF$raw';
        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        final disk = (await tester.runAsync(() async {
          await fixture.store.import('code.md', utf8.encode(initial));
          return fixture.store.open('code.md');
        }))!;
        final (session, doc) = await _open(tester, raw, loaded: disk);
        final row = doc.engine.document.projection.rows.single;
        doc.input.command(
          live.PlaceCaret(row.index, before ? 0 : row.text.length),
        );
        await tester.sendKeyEvent(
          before ? LogicalKeyboardKey.arrowUp : LogicalKeyboardKey.arrowDown,
        );
        await tester.pumpAndSettle();
        expect(session.dirty, isFalse);
        expect(session.revision, 0);
        expect(session.baselineBytes, utf8.encode(initial));
        TextEditingValue compose() {
          final value = doc.input.value;
          final at = value.selection.extentOffset;
          tester.testTextInput.updateEditingValue(
            value
                .replaced(value.selection, 'ni')
                .copyWith(
                  composing: TextRange(start: at, end: at + 2),
                ),
          );
          return value;
        }

        final original = compose();
        await tester.pumpAndSettle();
        expect(doc.input.value.composing.isCollapsed, isFalse);
        final composed = doc.input.value;
        tester.testTextInput.updateEditingValue(
          composed
              .replaced(composed.composing, '')
              .copyWith(composing: TextRange.empty),
        );
        await tester.pumpAndSettle();
        expect(doc.input.value, original);
        expect(session.text, raw);
        expect(session.dirty, isFalse);
        expect(doc.engine.history.canUndo, isFalse);

        compose();
        await tester.pumpAndSettle();
        final candidate = doc.input.value;
        tester.testTextInput.updateEditingValue(
          candidate
              .replaced(candidate.composing, '你好')
              .copyWith(composing: TextRange.empty),
        );
        await tester.pumpAndSettle();
        final expected = before ? '你好\r\n$raw' : '$raw\r\n你好';
        expect(session.text, expected);
        doc.input.command(const live.Undo());
        expect(session.text, raw);
        doc.input.command(const live.Redo());
        expect(session.text, expected);
        await tester.runAsync(() async {
          await fixture.store.save(session);
          final reopened = await fixture.store.open('code.md');
          try {
            expect(reopened.text, expected);
            expect(reopened.baselineBytes, utf8.encode('\uFEFF$expected'));
          } finally {
            reopened.dispose();
          }
        });
        expect(session.dirty, isFalse);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}

Future<(DocumentSession, LiveDocumentController)> _open(
  WidgetTester tester,
  String text, {
  bool android = false,
  DocumentSession? loaded,
}) async {
  final session =
      loaded ?? DocumentSession('code.md', text, utf8.encode(text), false);
  final source = SourceTextController(session);
  final doc = (await tester.runAsync(
    () => LiveDocumentController.create(source),
  ))!;
  addTearDown(() {
    doc.dispose();
    source.dispose();
    session.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        platform: android ? TargetPlatform.android : TargetPlatform.windows,
      ),
      home: Scaffold(body: LiveDocumentEditor(controller: doc)),
    ),
  );
  final editor = tester.widget<live.FlarkEditorWidget>(
    find.byType(live.FlarkEditorWidget),
  );
  editor.focusNode!.requestFocus();
  await tester.pumpAndSettle();
  return (session, doc);
}
