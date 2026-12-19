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

Future<(DocumentSession, LiveDocumentController, RenderFlarkSurface)> _open(
  WidgetTester t,
  String code,
) async {
  final session = DocumentSession('a.md', code, utf8.encode(code), false);
  final source = SourceTextController(session);
  final doc = (await t.runAsync(() => LiveDocumentController.create(source)))!;
  addTearDown(() {
    doc.dispose();
    source.dispose();
    session.dispose();
  });
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(body: LiveDocumentEditor(controller: doc)),
    ),
  );
  await t.pumpAndSettle();
  final s = t.renderObject<RenderFlarkSurface>(find.byType(FlarkSurface));
  return (session, doc, s);
}

void main() {
  for (final before in [true, false]) {
    final side = before ? 'above' : 'below';
    for (final dx in [0.0, 1.0, 24.0]) {
      testWidgets('Mouse stays $side the code when moving $dx px', (t) async {
        const code = '~~~dart\ncode\n~~~';
        final (session, doc, s) = await _open(t, code);
        final point = s.localToGlobal(Offset(35, before ? 12 : 300));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: point);
        await mouse.down(point);
        await t.pump(const Duration(milliseconds: 32));
        final down = doc.input.fenceBoundaryBefore;
        if (dx != 0) await mouse.moveBy(Offset(dx, 0));
        await t.pump(const Duration(milliseconds: 32));
        await mouse.up();
        await t.pumpAndSettle();
        final input = doc.input;
        final selected = input.selectedText;
        final up = input.fenceBoundaryBefore;
        final revision = session.revision;
        input.command(const live.InsertText('正文'));
        debugPrint(
          'MOUSE $side dx=$dx down=$down up=$up selected=${jsonEncode(selected)} result=${jsonEncode(session.text)}',
        );
        expect(session.text, before ? '正文\n$code' : '$code\n正文');
        expect(revision, 0);
        expect(down, before);
        expect(up, before);
        expect(selected, isEmpty);
        input.command(const live.Undo());
        expect(session.text, code);
        await mouse.removePointer();
        await t.pumpWidget(const SizedBox());
      });
    }
    for (final (name, modifier, key) in [
      ('Shift+Tab', LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.tab),
      ('Ctrl+B', LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyB),
      ('Ctrl+I', LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyI),
      ('Ctrl+A', LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyA),
    ]) {
      testWidgets('$name in the blank paragraph $side the code', (t) async {
        const code = '~~~dart\n    code\n~~~';
        final selecting = key == LogicalKeyboardKey.keyA;
        final original = !selecting
            ? code
            : before
            ? '$code\nafter'
            : 'above\n$code';
        final (session, doc, s) = await _open(t, original);
        await t.tapAt(
          s.localToGlobal(Offset(35, before ? 12 : 300)),
          kind: PointerDeviceKind.mouse,
        );
        await t.pumpAndSettle();
        expect(doc.input.fenceBoundaryBefore, before);
        await t.sendKeyDownEvent(modifier);
        try {
          await t.sendKeyEvent(key);
        } finally {
          await t.sendKeyUpEvent(modifier);
        }
        await t.pumpAndSettle();
        final first = session.text, revision = session.revision;
        final selected = doc.input.selectedText;
        final copied = selecting ? doc.copySelectionText() : null;
        if (!selecting) doc.input.command(const live.InsertText('正文'));
        debugPrint(
          'KEY $side $name first=${jsonEncode(first)} selected=${jsonEncode(selected)} result=${jsonEncode(session.text)}',
        );
        expect(first, original);
        expect(revision, 0);
        if (selecting) {
          expect(copied, contains('code'));
          expect(copied, contains(before ? 'after' : 'above'));
        } else {
          expect(session.text, contains('正文'));
          expect(
            session.text,
            before ? endsWith('\n$code') : startsWith('$code\n'),
          );
        }
        await t.pumpWidget(const SizedBox());
      });
    }
  }
  testWidgets('Dragging and outdenting inside the code still work', (t) async {
    const code = '~~~dart\n    code\n~~~';
    final (session, doc, s) = await _open(t, code);
    final index = code.indexOf('code');
    Offset at(int i) => s.localToGlobal(s.caretRectAt(i).center);
    final mouse = await t.startGesture(
      at(index),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(at(index + 3));
    await mouse.up();
    await t.pumpAndSettle();
    expect(doc.input.selectedText, 'cod');
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    try {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
    } finally {
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }
    expect(session.text.length, lessThan(code.length));
    expect(session.text, contains('code'));
    doc.input.command(const live.Undo());
    expect(session.text, code);
    await t.pumpWidget(const SizedBox());
  });
}
