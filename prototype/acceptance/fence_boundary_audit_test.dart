// Run this independent acceptance script from app/ using FENCE_REVIEW.md.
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
  for (final mode in [
    'holdBefore',
    'holdAfter',
    'rightBefore',
    'rightAfter',
    'edge',
    'compact',
    'pasteCRLF',
    'scrollRight',
    'scrollDown',
  ]) {
    testWidgets(mode, (t) async {
      const code = '~~~dart\ncode\n~~~';
      final raw = mode == 'compact'
          ? '~~~dart\n~~~'
          : (mode.startsWith('scroll') ? ('# 标题\n\n' * 320) + code : code);
      final session = DocumentSession('a.md', raw, utf8.encode(raw), false);
      final source = SourceTextController(session);
      final c = (await t.runAsync(
        () => LiveDocumentController.create(source),
      ))!;
      addTearDown(() {
        c.dispose();
        source.dispose();
        session.dispose();
      });
      final mobile = mode.startsWith('hold');
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: mobile ? TargetPlatform.android : TargetPlatform.windows,
          ),
          home: Scaffold(body: LiveDocumentEditor(controller: c)),
        ),
      );
      final focus = t
          .widget<live.FlarkEditorWidget>(find.byType(live.FlarkEditorWidget))
          .focusNode!;
      focus.requestFocus();
      await t.pumpAndSettle();
      final s = t.renderObject<RenderFlarkSurface>(find.byType(FlarkSurface));
      final d = c.engine, input = c.input;
      Future<void> tap(double y) async {
        await t.tapAt(s.localToGlobal(Offset(35, y)));
        await t.pump(kDoubleTapTimeout);
        await t.pumpAndSettle();
      }

      if (mobile || mode.startsWith('right') || mode == 'pasteCRLF') {
        final multiline = mode == 'pasteCRLF';
        final before = multiline || mode.endsWith('Before');
        final clipboard = multiline ? 'a\r\nb' : '正文';
        final point = s.localToGlobal(Offset(35, before ? 12 : 300));
        final mocks = t.binding.defaultBinaryMessenger;
        mocks.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          if (call.method == 'Clipboard.hasStrings') return {'value': true};
          return null;
        });
        addTearDown(
          () => mocks.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        if (mobile) {
          await t.longPressAt(point);
        } else {
          final g = await t.createGesture(
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await g.down(point);
          await g.up();
          await g.removePointer();
        }
        await t.pumpAndSettle();
        final selected = input.selectedText;
        print(
          'AUDIT $mode boundary=${input.fenceBoundaryBefore} sel=${d.selection.start}..${d.selection.end} selected=${input.selectedText} menu=${t.widgetList<Text>(find.byType(Text)).map((e) => e.data).join("|")}',
        );
        await t.tap(find.text('Paste'));
        await t.pumpAndSettle();
        print('AUDIT $mode afterPaste=${jsonEncode(session.text)}');
        if (multiline) {
          final index = d.source.indexOf('code') + 1;
          input.command(live.SetSelection(index, index + 1));
          print(
            'AUDIT pasteCRLF engine=${jsonEncode(d.source)} source=${jsonEncode(source.text)} copy=${c.copySelectionText()}',
          );
          expect(input.selectedText, 'o');
          expect(c.copySelectionText(), 'o');
        } else {
          expect(session.text, before ? '正文\n$raw' : '$raw\n正文');
          expect(selected, isEmpty);
        }
      } else if (mode == 'edge') {
        await tap(12);
        final y = s.caretRect.bottom + 2;
        final header = s.codeLanguageRect(0);
        await tap(y);
        print(
          'AUDIT edge y=$y header=$header boundary=${input.fenceBoundaryBefore}',
        );
        input.command(const live.Paste('正文'));
        print('AUDIT edge afterPaste=${jsonEncode(session.text)}');
        expect(session.text, '正文\n$raw');
      } else if (mode == 'compact') {
        input.command(const live.PlaceCaret(0, 0));
        await t.pumpAndSettle();
        final inside = s.caretRect;
        print(
          'AUDIT compact inside=$inside flag=${input.fenceBoundaryBefore} offset=${d.selection.extent}',
        );
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        final outside = s.caretRect;
        print(
          'AUDIT compact outside=$outside flag=${input.fenceBoundaryBefore}',
        );
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        input.command(const live.InsertText('x'));
        print('AUDIT compact afterUpType=${jsonEncode(session.text)}');
        expect(session.text, '~~~dart\nx\n~~~');
        expect(inside.top, lessThan(outside.top));
      } else {
        final sc = t.state<ScrollableState>(find.byType(Scrollable)).position;
        sc.jumpTo(sc.maxScrollExtent);
        await t.pumpAndSettle();
        final last = d.document.projection.rows.last;
        input.command(live.PlaceCaret(last.index, last.text.length));
        await t.pumpAndSettle();
        sc.jumpTo(0);
        await t.pumpAndSettle();
        print(
          'AUDIT $mode rows=${s.laidOutLines} offset=${d.selection.extent} last=${last.sourceForDisplay(last.text.length)}',
        );
        await t.sendKeyEvent(
          mode == 'scrollRight'
              ? LogicalKeyboardKey.arrowRight
              : LogicalKeyboardKey.arrowDown,
        );
        await t.pumpAndSettle();
        print('AUDIT $mode after boundary=${input.fenceBoundaryBefore}');
        input.command(const live.InsertText('正文'));
        print(
          'AUDIT $mode tail=${jsonEncode(session.text.substring(session.text.length - 24))}',
        );
        expect(session.text, '$raw\n正文');
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
