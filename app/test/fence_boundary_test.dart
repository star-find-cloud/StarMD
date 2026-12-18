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

  testWidgets('committing boundary composition discards the old redo branch', (
    tester,
  ) async {
    const original = '前文\n\n~~~dart\ncode\n~~~';
    final (session, doc) = await _open(tester, original);
    final input = doc.input;
    final changes = <int>[];
    doc.sourceChanges.addListener((edits) => changes.add(edits.length));
    input.command(const live.SetSelection.caret(0));
    input.command(const live.InsertText('x'));
    input.command(const live.Undo());
    expect(session.text, original);
    expect(doc.engine.history.canRedo, isTrue);

    expect(input.placeAtFenceBoundary(before: false), isTrue);
    final before = input.value;
    final at = before.selection.start;
    input.receive(
      before
          .replaced(before.selection, 'ni')
          .copyWith(
            composing: TextRange(start: at, end: at + 2),
          ),
    );
    final composed = input.value;
    input.receive(
      composed
          .replaced(composed.composing, '你')
          .copyWith(composing: TextRange.empty),
    );
    expect(session.text, '$original\n你');
    expect(doc.engine.history.canRedo, isFalse);
    input.command(const live.Undo());
    expect(session.text, original);
    input.command(const live.Redo());
    expect(session.text, '$original\n你');
    expect(changes, isNotEmpty);
    expect(changes, everyElement(greaterThan(0)));
    await tester.pumpWidget(const SizedBox());
  });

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

  for (final before in [true, false]) {
    testWidgets('long press outside fence does not select code ($before)', (
      tester,
    ) async {
      const original = '~~~dart\ncode\n~~~';
      final (session, doc) = await _open(tester, original, android: true);
      final surface = _surface(tester);
      final body = surface.caretRectAt(original.indexOf('o')).center;
      final outside = surface.localToGlobal(Offset(35, before ? 12 : 300));
      final clipboard = tester.binding.defaultBinaryMessenger;
      clipboard.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': '正文'};
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      });
      addTearDown(() {
        clipboard.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.longPressAt(surface.localToGlobal(body));
      await tester.pumpAndSettle();
      expect(doc.input.selectedText, 'code');
      await tester.tapAt(outside);
      await tester.pumpAndSettle();
      final canceled = await tester.startGesture(outside);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
      await canceled.cancel();
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsNothing);
      expect(session.revision, 0);
      expect(doc.engine.history.canUndo, isFalse);

      await tester.longPressAt(outside);
      await tester.pumpAndSettle();
      expect(doc.input.fenceBoundaryBefore, before);
      expect(doc.input.selectedText, isEmpty);
      final cut = find.ancestor(
        of: find.text('Cut'),
        matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
      );
      expect(tester.widget<PopupMenuItem>(cut).enabled, isFalse);
      expect(session.revision, 0);
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(session.text, before ? '正文\n$original' : '$original\n正文');
      doc.input.command(const live.Undo());
      expect(session.text, original);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('upper fence inset belongs to the paragraph, not the code', (
    tester,
  ) async {
    const original = '~~~dart\ncode\n~~~';
    final (session, doc) = await _open(tester, original);
    final surface = _surface(tester);
    await tester.tapAt(surface.localToGlobal(const Offset(35, 12)));
    await tester.pumpAndSettle();
    // Just beyond the paragraph's caret, still above the painted header.
    final edge = Offset(35, surface.caretRect.bottom + 2);
    await tester.tapAt(surface.localToGlobal(edge));
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    expect(doc.input.fenceBoundaryBefore, isTrue);
    expect(session.revision, 0);
    doc.input.command(const live.InsertText('正文'));
    expect(session.text, '正文\n$original');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact fence draws its code caret above the outside caret', (
    tester,
  ) async {
    const original = '~~~dart\n~~~';
    final (session, doc) = await _open(tester, original);
    final surface = _surface(tester);
    doc.input.command(const live.PlaceCaret(0, 0));
    await tester.pumpAndSettle();
    final inside = surface.caretRect;
    expect(
      inside.top,
      greaterThanOrEqualTo(surface.codeLanguageRect(0)!.bottom),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(doc.input.fenceBoundaryBefore, isFalse);
    expect(surface.caretRect.top, greaterThan(inside.top));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(surface.caretRect, inside);
    expect(session.revision, 0);
    doc.input.command(const live.InsertText('x'));
    expect(session.text, '~~~dart\nx\n~~~');
    await tester.pumpWidget(const SizedBox());
  });

  for (final eol in ['\n', '\r\n']) {
    testWidgets(
      'multiline boundary paste preserves copy offsets (${eol.length})',
      (tester) async {
        final original = ['~~~dart', 'code', '~~~'].join(eol);
        final (session, doc) = await _open(tester, original);
        final row = doc.engine.document.projection.rows.single;
        doc.input.command(live.PlaceCaret(row.index, 0));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        doc.input.command(const live.Paste('a\r\nb\rc'));
        final edited = ['a', 'b', 'c', original].join(eol);
        expect(session.text, edited);
        expect(doc.input.value.selection.extentOffset, 5);
        final index = doc.engine.source.indexOf('code') + 1;
        doc.input.command(live.SetSelection(index, index + 1));
        expect(doc.input.selectedText, 'o');
        expect(doc.copySelectionText(), 'o');
        doc.input.command(const live.Undo());
        expect(session.text, original);
        doc.input.command(const live.Redo());
        expect(session.text, edited);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final before in [true, false]) {
    testWidgets('horizontal arrow crosses a scrolled-away fence ($before)', (
      tester,
    ) async {
      const code = '~~~dart\ncode\n~~~';
      final sections = '# 标题\n\n' * 320;
      final original = before ? '$code\n$sections' : '$sections$code';
      final (session, doc) = await _open(tester, original);
      final scroll = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      if (!before) {
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      final rows = doc.engine.document.projection.rows;
      final row = before ? rows.first : rows.last;
      doc.input.command(
        live.PlaceCaret(row.index, before ? 0 : row.text.length),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(before ? scroll.maxScrollExtent : 0);
      await tester.pumpAndSettle();
      final (from, to) = _surface(tester).laidOutLines!;
      expect(row.index < from || row.index >= to, isTrue);
      await tester.sendKeyEvent(
        before ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
      );
      await tester.pumpAndSettle();
      expect(doc.input.fenceBoundaryBefore, before);
      expect(session.revision, 0);
      doc.input.command(const live.InsertText('正文'));
      expect(session.text, before ? '正文\n$original' : '$original\n正文');
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final before in [true, false]) {
    for (final dx in [1.0, 24.0]) {
      testWidgets(
        'mouse movement within the same fence margin ($before, $dx)',
        (tester) async {
          const text = '~~~dart\ncode\n~~~';
          final (session, doc) = await _open(tester, text);
          final surface = _surface(tester);
          final origin = surface.localToGlobal(Offset(35, before ? 12 : 300));
          final gesture = await tester.startGesture(
            origin,
            kind: PointerDeviceKind.mouse,
          );
          await gesture.moveBy(Offset(dx, 0));
          await gesture.up();
          await tester.pumpAndSettle();
          expect(doc.input.fenceBoundaryBefore, before);
          expect(doc.input.selectedText, isEmpty);
          expect(session.revision, 0);
          doc.input.command(const live.InsertText('正文'));
          expect(session.text, before ? '正文\n$text' : '$text\n正文');
          doc.input.command(const live.Undo());
          expect(session.text, text);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    testWidgets(
      'dragging across the fence edge selects from the real edge ($before)',
      (tester) async {
        const text = '~~~dart\ncode\n~~~';
        final (session, doc) = await _open(tester, text);
        final surface = _surface(tester);
        final origin = surface.localToGlobal(Offset(35, before ? 12 : 300));
        final body = surface.localToGlobal(
          surface.caretRectAt(text.indexOf('code') + 2).center,
        );
        final gesture = await tester.startGesture(
          origin,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveTo(body);
        await tester.pumpAndSettle();
        expect(doc.input.fenceBoundaryBefore, isNull);
        expect(doc.input.selectedText, before ? 'co' : 'de');
        expect(doc.engine.selection.isCollapsed, isFalse);
        await gesture.moveTo(origin);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(doc.input.fenceBoundaryBefore, before);
        expect(doc.input.selectedText, isEmpty);
        expect(session.revision, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('fence margin ignores formatting and outdent keys ($before)', (
      tester,
    ) async {
      const text = '~~~dart\n    code\n~~~';
      final (session, doc) = await _open(tester, text);
      final surface = _surface(tester);
      await tester.tapAt(
        surface.localToGlobal(Offset(35, before ? 12 : 300)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      for (final (modifier, key) in [
        (LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.tab),
        (LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyB),
        (LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyI),
      ]) {
        await _shortcut(tester, modifier, key);
        expect(doc.input.fenceBoundaryBefore, before);
        expect(doc.input.selectedText, isEmpty);
        expect(session.text, text);
        expect(session.revision, 0);
        expect(doc.engine.history.canUndo, isFalse);
      }
      doc.input.command(const live.Paste('正文'));
      expect(session.text, before ? '正文\n$text' : '$text\n正文');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'Ctrl+A from a fence margin includes the whole source ($before)',
      (tester) async {
        const code = '~~~dart\n    code\n~~~';
        final text = before ? '$code\nafter' : 'above\n$code';
        final (session, doc) = await _open(tester, text);
        final surface = _surface(tester);
        await tester.tapAt(
          surface.localToGlobal(Offset(35, before ? 12 : 300)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(doc.input.fenceBoundaryBefore, before);
        await _shortcut(
          tester,
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.keyA,
        );
        expect(doc.copySelectionText(), text);
        expect(session.revision, 0);
        expect(doc.engine.history.canUndo, isFalse);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('Ctrl+A inside a fence selects code before the whole source', (
    tester,
  ) async {
    const text = '~~~dart\ncode\n~~~\nafter';
    final (session, doc) = await _open(tester, text);
    doc.input.command(const live.PlaceCaret(0, 1));
    await _shortcut(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.keyA,
    );
    expect(doc.input.selectedText, 'code');
    await _shortcut(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.keyA,
    );
    expect(doc.copySelectionText(), text);
    expect(session.revision, 0);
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

Future<void> _shortcut(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  try {
    await tester.sendKeyEvent(key);
  } finally {
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pumpAndSettle();
}

RenderFlarkSurface _surface(WidgetTester tester) =>
    tester.renderObject<RenderFlarkSurface>(find.byType(FlarkSurface));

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
