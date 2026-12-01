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

void main() {
  for (final width in [320.0, 110.0]) {
    testWidgets('inline code paints rounded fill and outline at width $width', (
      tester,
    ) async {
      const raw =
          '前 `a🙂b` 后\n\n甲`x`乙\n\n`long code with spaces wraps across lines`';
      final session = DocumentSession(
        'a.md',
        raw,
        Uint8List.fromList(utf8.encode(raw)),
        false,
      );
      final source = SourceTextController(session);
      final controller = (await tester.runAsync(
        () => LiveDocumentController.create(source),
      ))!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: width,
              child: LiveDocumentEditor(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      expect(
        surface,
        paints
          ..rrect(color: const Color(0xfff5f5f5))
          ..drrect(color: Colors.black)
          ..rrect(color: const Color(0xfff5f5f5))
          ..drrect(color: Colors.black),
      );
      final caret = surface.caretRectAt(6);
      expect(surface.sourceAt(caret.center), 6);
      final x = raw.indexOf('`x`') + 1;
      final beforeCode = surface.caretRectAt(x - 1);
      final codeStart = surface.caretRectAt(x);
      final codeEnd = surface.caretRectAt(x + 1);
      final afterCode = surface.caretRectAt(x + 2);
      final leftGap = codeStart.left - beforeCode.left;
      final rightGap = afterCode.left - codeEnd.left;
      expect(leftGap, greaterThan(7));
      if (afterCode.top == codeEnd.top) {
        expect(rightGap, closeTo(leftGap, 0.1));
      } else {
        expect(afterCode.top, greaterThan(codeEnd.top));
      }
      expect(surface.sourceAt(beforeCode.center), x - 1);
      expect(surface.sourceAt(codeStart.center), x);
      expect(surface.sourceAt(codeEnd.center), x + 1);
      expect(surface.sourceAt(afterCode.center), x + 2);
      expect(
        surface.caretRectAt(raw.length - 1).top,
        greaterThan(surface.caretRectAt(raw.indexOf('long')).top),
      );
      expect(session.dirty, false);
      controller.input.command(const live.SetSelection.caret(6));
      controller.input.command(const live.InsertText('x'));
      await tester.pump();
      expect(session.text, raw.replaceFirst('🙂b', '🙂xb'));
      controller.input.command(const live.Undo());
      await tester.pump();
      expect(session.text, raw);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      source.dispose();
      session.dispose();
    });
  }
}
