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
  testWidgets(
    'Tab at once only edits that line; nested var and user retain their columns and baselines',
    (tester) async {
      const raw =
          '```go\nvar (\n    _mysql = &MySQL{}\nonce   sync.Once\n)\nfunc initMysql() {\n\tvar (\n\t\t_db DB\n\t)\n\t\tuser := conf.User\n\t\tpasswd := conf.Password\n}\n```';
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
          home: Scaffold(body: LiveDocumentEditor(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      Rect caret(String token) =>
          surface.caretRectAt(source.text.indexOf(token));
      final before = caret('var (\n\t\t_db');
      final passwordBefore = caret('passwd');
      await tester.tapAt(surface.localToGlobal(caret('once').center));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(session.text, raw.replaceFirst('once', '\tonce'));
      expect(caret('var (\n\t\t_db'), before);
      expect(caret('once').left, closeTo(caret('_mysql').left, .1));
      final user = source.text.indexOf('user');
      final line = surface.caretRectAt(user + 1);
      for (final offset in [user - 2, user - 1, user]) {
        final position = surface.caretRectAt(offset);
        expect(position.top, closeTo(line.top, .1));
        expect(position.height, closeTo(line.height, .1));
        await tester.tapAt(surface.localToGlobal(position.center));
        await tester.pump();
        expect(controller.engine.selection.extent, offset);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        session.text,
        raw.replaceFirst('once', '\tonce').replaceFirst('user', '\tuser'),
      );
      expect(caret('passwd'), passwordBefore);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      source.dispose();
      session.dispose();
    },
  );
  testWidgets('Go tabs and spaces share stops and source caret offsets', (
    tester,
  ) async {
    const raw =
        '```go\r\n    a()\r\n\tb()\r\n \tc()\r\n        d()\r\n\t\te()\r\n```';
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
        home: Scaffold(body: LiveDocumentEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    double x(String marker) {
      final offset = source.text.indexOf(marker);
      final rect = surface.caretRectAt(offset);
      expect(surface.sourceAt(rect.center), offset);
      return rect.left;
    }

    expect(x('b()'), closeTo(x('a()'), 0.1));
    expect(x('c()'), closeTo(x('a()'), 0.1));
    expect(x('e()'), closeTo(x('d()'), 0.1));
    expect(x('e()'), greaterThan(x('b()')));
    expect(session.dirty, false);
    controller.input.command(
      live.SetSelection.caret(source.text.indexOf('e()')),
    );
    controller.input.command(const live.InsertText('x'));
    expect(session.text, raw.replaceFirst('e()', 'xe()'));
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });
}
