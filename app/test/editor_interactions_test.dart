import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_links.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

Future<LiveDocumentController> mount(
  WidgetTester tester,
  String text, {
  double width = 320,
}) async {
  final session = DocumentSession(
    'doc.md',
    text,
    Uint8List.fromList(utf8.encode(text)),
    false,
  );
  final source = SourceTextController(session);
  final controller = (await tester.runAsync(
    () => LiveDocumentController.create(source),
  ))!;
  addTearDown(() {
    controller.dispose();
    source.dispose();
    session.dispose();
  });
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
  return controller;
}

void main() {
  testWidgets('dragging to the bottom keeps the last wrapped row visible', (
    tester,
  ) async {
    final raw = '${'长段落换行 ' * 18}\n\n' * 400 + '末尾';
    final doc = await mount(tester, raw);
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      surface.visibleRect.overlaps(surface.caretRectAt(raw.length)),
      isTrue,
    );
    expect(doc.source.session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'long tables and fenced code use global hit coordinates after jumps',
    (tester) async {
      final raw = [
        '# Top',
        '',
        '| Key | Value |',
        '| --- | --- |',
        for (var i = 0; i < 600; i++) '| key$i | value$i |',
        '',
        '```dart',
        for (var i = 0; i < 40; i++) 'final x$i = $i;',
        '```',
        '',
        '## End',
        for (var i = 0; i < 250; i++) 'tail $i\n',
      ].join('\n');
      final doc = await mount(tester, raw, width: 600);
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final editor = tester.state<live.FlarkEditorWidgetState>(
        find.byType(live.FlarkEditorWidget),
      );
      for (final token in ['value320', 'final x39', 'value210', 'value590']) {
        final offset = raw.indexOf(token);
        editor.revealSource(offset);
        await tester.pumpAndSettle();
        final caret = surface.caretRectAt(offset);
        expect(surface.visibleRect.overlaps(caret), isTrue, reason: token);
        expect(surface.sourceAt(caret.center), offset);
        if (token.startsWith('value')) {
          final left = surface.caretRectAt(raw.lastIndexOf('key', offset));
          expect(left.top, closeTo(caret.top, 1));
          expect(left.left, lessThan(caret.left));
        }
        expect(doc.outlineRows.last.text, 'End');
        expect(doc.source.session.dirty, isFalse);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('document links stay within workspace', () async {
    expect(
      linkedMarkdownPath('docs/a.md', Uri.parse('../中文%20名称.md#test')),
      '中文 名称.md',
    );
    for (final path in [
      '../../secret.md',
      '/other.md',
      'file:///bad.md',
      'a.exe',
      '//host/file.md',
      '%2Fbad.md',
    ]) {
      expect(
        () => linkedMarkdownPath('docs/a.md', Uri.parse(path)),
        throwsA(isA<AppError>()),
      );
    }
    await expectLater(
      openWebLink(Uri.parse('javascript:alert(1)')),
      throwsA(isA<AppError>()),
    );
  });
  testWidgets('unwrap inline code at leading edge and undo once', (
    tester,
  ) async {
    const raw = '前 📝 `starmd` 后';
    final controller = await mount(tester, raw);
    final caret = raw.indexOf('starmd');
    controller.input.command(live.SetSelection.caret(caret));
    controller.input.command(const live.DeleteBackward());
    expect(controller.source.session.text, '前 📝 starmd 后');
    expect(controller.engine.selection.extent, caret - 1);
    controller.input.command(const live.Undo());
    expect(controller.source.session.text, raw);
    controller.input.command(live.SetSelection.caret(caret));
    controller.input.receive(
      TextEditingValue(
        text: raw.replaceFirst('`', ''),
        selection: TextSelection.collapsed(offset: caret - 1),
      ),
    );
    expect(controller.source.session.text, '前 📝 starmd 后');
    await tester.pumpWidget(const SizedBox());
  });
  for (final key in [LogicalKeyboardKey.backspace, LogicalKeyboardKey.delete]) {
    testWidgets('remove standalone code with ${key.keyLabel}', (tester) async {
      final c = await mount(tester, '`starmd`');
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      await tester.tapAt(surface.localToGlobal(surface.caretRectAt(1).center));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(c.engine.source, 'starmd');
      expect(c.engine.selection.extent, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('code fits as one span on next line', (tester) async {
    const raw = '123456789 `abc def ghi` tail';
    await mount(tester, raw, width: 256);
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final start = surface.caretRectAt(raw.indexOf('abc'));
    expect(start.top, greaterThan(surface.caretRectAt(0).top + 10));
    expect(
      surface.caretRectAt(raw.indexOf('ghi') + 2).top,
      closeTo(start.top, 1),
    );
    expect(surface.sourceAt(start.center), raw.indexOf('abc'));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('wide table scroll shifts columns, hits and caret together', (
    tester,
  ) async {
    const raw =
        '| A | B |\n| --- | --- |\n| `long code with spaces and more` | end |\n\nAfter';
    final c = await mount(tester, raw);
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    Rect at(String text) => surface.caretRectAt(raw.indexOf(text));
    expect(at('long').top, closeTo(at('more').top, 1));
    expect(at('end').left, greaterThan(320));
    expect(at('B').left, closeTo(at('end').left, 1));
    final after = at('After');
    final bar = surface.localToGlobal(Offset(36, at('long').bottom + 14));
    await tester.dragFrom(bar, const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(at('end').left, lessThan(300));
    expect(at('B').left, closeTo(at('end').left, 1));
    expect(surface.sourceAt(at('end').center), raw.indexOf('end'));
    expect(at('After'), after);
    expect(c.source.session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Chinese menu edits and opens a relative Markdown document', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    Future<void> io(Future<void> Function() action) async {
      await tester.runAsync(() async {
        await action();
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await tester.pumpAndSettle();
    }

    await io(() async {
      await fixture.store.import('a.md', utf8.encode('[入口](架构决策登记.md)'));
      await fixture.store.import('架构决策登记.md', utf8.encode('# 已打开'));
      await tester.pumpWidget(StarMdApp(store: fixture.store));
    });
    await io(() => tester.tap(find.text('a.md').first));
    Future<void> menu() async {
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      await tester.tapAt(surface.localToGlobal(surface.caretRectAt(2).center));
      await tester.pumpAndSettle();
      expect(find.text('移除链接'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
    }

    await menu();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('编辑链接'), findsOneWidget);
    expect(find.text('链接地址'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '新入口');
    await tester.tap(find.text('保存').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .engine
          .source,
      '[新入口](<架构决策登记.md>)',
    );
    await menu();
    await io(() => tester.tap(find.text('打开')));
    expect(
      tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .engine
          .source,
      '# 已打开',
    );
    await tester.pumpWidget(const SizedBox());
  });
}
