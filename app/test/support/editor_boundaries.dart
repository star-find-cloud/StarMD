import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';

import 'isolated_workspace.dart';

String _technicalDocument() {
  final description = '这一段用于验证多字节字符和连续排版。' * 7;
  return [
    for (var section = 0; section < 252; section++) ...[
      '## 示例 $section',
      '',
      '$description  ',
      '',
      '| 参数 | 说明 |',
      '| --- | --- |',
      '| a | $description |',
      '| b | $description |',
      '| c | $description |',
      '',
      '```json',
      '{"section": $section}',
      '```',
      '',
      '结束 📝',
      '',
    ],
    'TAIL',
  ].join('\r\n');
}

void editorBoundaryTests() {
  testWidgets('viewport warms 100 source lines and evicts distant layouts', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final raw = [
      for (var i = 0; i < 1200; i++)
        if (i % 100 == 0) '## H$i' else if (i.isEven) '正文 $i 📝' else '',
    ].join('\r\n');
    final session = (await tester.runAsync(() async {
      await fixture.store.import('viewport.md', utf8.encode(raw));
      return fixture.store.open('viewport.md');
    }))!;
    addTearDown(session.dispose);
    final source = SourceTextController(session);
    addTearDown(source.dispose);
    final doc = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    addTearDown(doc.dispose);
    final key = GlobalKey<live.FlarkEditorWidgetState>();
    final before = RenderFlarkSurface.shapedRows;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: LiveDocumentEditor(controller: doc, surfaceKey: key),
          ),
        ),
      ),
    );
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    expect(doc.outlineRows.length, 12);
    expect(doc.outlineRows.last.text, 'H1100');
    expect(RenderFlarkSurface.shapedRows - before, lessThan(50));
    await tester.pumpAndSettle();
    expect(surface.laidOutLines!.$1, 0);
    expect(surface.laidOutLines!.$2, inInclusiveRange(100, 130));
    final target = doc.outlineRows[6].sourceForDisplay(0);
    final selection = doc.engine.selection;
    key.currentState!.revealSource(target);
    await tester.pumpAndSettle();
    expect(surface.visibleRect.overlaps(surface.caretRectAt(target)), isTrue);
    expect(surface.laidOutLines!.$1, inInclusiveRange(496, 500));
    expect(surface.laidOutLines!.$2, inInclusiveRange(700, 730));
    expect(doc.engine.selection, selection);
    final shaped = RenderFlarkSurface.shapedRows;
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(scroll.pixels + 160);
    await tester.pumpAndSettle();
    expect(RenderFlarkSurface.shapedRows - shaped, inInclusiveRange(1, 12));
    expect(surface.laidOutLines!.$1, greaterThan(500));
    expect(session.dirty, isFalse);
    await tester.tapAt(
      surface.localToGlobal(surface.visibleRect.topLeft + const Offset(36, 48)),
    );
    await tester.pumpAndSettle();
    final caret = doc.engine.selection.extent;
    expect(caret, greaterThan(target));
    final rawCaret = source.rawOffsetForLogical(caret);
    doc.input.command(const live.InsertText('改'));
    await tester.pumpAndSettle();
    expect(session.text, raw.replaceRange(rawCaret, rawCaret, '改'));
    doc.input.command(const live.Undo());
    await tester.pumpAndSettle();
    expect(session.text, raw);
    doc.input.command(live.SetSelection(0, source.text.length));
    await tester.pumpAndSettle();
    expect(doc.copySelectionText(), raw);
    expect(surface.laidOutLines!.$2, 1199);
    expect(surface.visibleRect.overlaps(surface.caretRect), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'composing, cancellation, graphemes and cross-block undo preserve bytes',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      const raw = 'A\r\nword  \rB\n📝';
      final session = (await tester.runAsync(() async {
        await fixture.store.import('unicode.md', [
          239,
          187,
          191,
          ...utf8.encode(raw),
        ]);
        return fixture.store.open('unicode.md');
      }))!;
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
          home: Scaffold(body: LiveDocumentEditor(controller: doc)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getTopLeft(find.byType(LiveDocumentEditor)) +
            const Offset(24, 18),
      );
      await tester.pump(const Duration(milliseconds: 350));
      if (!tester.testTextInput.isRegistered) tester.testTextInput.register();
      doc.input.command(const live.SetSelection(2, 6));
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'A\nni  \nB\n📝',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 2, end: 4),
        ),
      );
      await tester.pump();
      expect(doc.input.value.composing, const TextRange(start: 2, end: 4));
      expect(source.value.composing, doc.input.value.composing);
      expect(session.text, 'A\r\nni  \rB\n📝');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'A\n你好  \nB\n📝',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
      expect(source.value.composing, TextRange.empty);
      expect(session.text, 'A\r\n你好  \rB\n📝');
      doc.input.command(const live.Undo());
      expect(session.text, raw);
      doc.input.command(const live.Redo());
      expect(session.text, 'A\r\n你好  \rB\n📝');
      doc.input.command(const live.SetSelection(2, 4));
      doc.input.receive(
        const TextEditingValue(
          text: 'A\nqu  \nB\n📝',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 2, end: 4),
        ),
      );
      doc.input.finishComposition(cancel: true);
      expect(session.text, 'A\r\n你好  \rB\n📝');
      expect(source.value.composing, TextRange.empty);
      for (final grapheme in ['📝', '👨‍👩‍👧‍👦', 'e\u0301', '🇨🇳', '👍🏽']) {
        doc.input.command(live.SetSelection.caret(source.text.length));
        final before = session.text;
        doc.input.command(live.InsertText(grapheme));
        doc.input.command(const live.DeleteBackward());
        expect(session.text, before, reason: grapheme);
      }
      final beforePaste = session.text;
      doc.input.command(live.SetSelection(2, source.text.indexOf('B') + 1));
      doc.input.command(const live.InsertText('粘贴\n# 新段落'));
      expect(session.text, 'A\r\n粘贴\r\n# 新段落\n📝');
      doc.input.command(const live.Undo());
      expect(session.text, beforePaste);
      doc.input.command(const live.Redo());
      await tester.runAsync(() => fixture.store.save(session));
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/unicode.md').readAsBytes(),
        ),
        [239, 187, 191, ...utf8.encode(session.text)],
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('live byte budget and structural limits apply independently', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    // Each logical paragraph is 1024 UTF-8 bytes, including two LF bytes.
    final raw = '${'字' * 340}ab\r\n\r\n' * 768;
    await fixture.store.import('limit.md', utf8.encode(raw));
    final session = await fixture.store.open('limit.md');
    addTearDown(session.dispose);
    final source = SourceTextController(session);
    addTearDown(source.dispose);
    final doc = await LiveDocumentController.create(source);
    addTearDown(doc.dispose);
    expect(doc.engine.sourceMode, isFalse);
    doc.input.command(const live.InsertText('x'));
    expect(doc.engine.sourceMode, isFalse);
    expect(session.text, 'x$raw');
    doc.input.command(const live.Undo());
    expect(doc.engine.sourceMode, isFalse);
    expect(session.text, raw);
    for (final complex in ['x' * 4097, 'x\n' * 12000, '> ' * 9 + 'x']) {
      source.text = complex;
      expect(doc.engine.sourceMode, isTrue);
      expect(doc.engine.source, complex);
    }
  });

  for (final (target, fallback) in [
    (10 * 1024, false),
    (100 * 1024, false),
    (null, false),
    (1024 * 1024, true),
  ]) {
    testWidgets(
      '${target ?? "technical"} document opens, edits, undoes and saves without truncation',
      (tester) async {
        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        const line =
            'paragraph 0123456789 abcdefghijklmnopqrstuvwxyz 0123456789 0123456789  \r\n\r\n';
        final raw = target == null
            ? _technicalDocument()
            : '${(line * (target ~/ line.length + 1)).substring(0, target - 4)}TAIL';
        final bytes = utf8.encode(raw);
        final size = bytes.length;
        final watch = Stopwatch()..start();
        final session = (await tester.runAsync(() async {
          await fixture.store.import('large.md', bytes);
          return fixture.store.open('large.md');
        }))!;
        final source = SourceTextController(session);
        final doc = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        final openUs = watch.elapsedMicroseconds;
        addTearDown(() {
          doc.dispose();
          source.dispose();
          session.dispose();
        });
        expect(session.text, raw);
        expect(session.dirty, false);
        expect(doc.engine.sourceMode, fallback);
        if (target == null) {
          expect(size, inInclusiveRange(400 * 1024, 512 * 1024));
          final rows = doc.engine.document.projection.rows;
          expect(rows.any((r) => r.kind == live.RowKind.tableCell), isTrue);
          expect(rows.any((r) => r.kind == live.RowKind.codeBlock), isTrue);
          expect(rows.last.text, 'TAIL');
        }
        // Same controller survives width, locale and system text scale changes.
        for (final (width, locale) in [(320.0, 'zh'), (1000.0, 'en')]) {
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(locale),
              supportedLocales: const [Locale('zh'), Locale('en')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 800),
                  textScaler: TextScaler.linear(2),
                ),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      child: LiveDocumentEditor(controller: doc),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('editor-fallback-notice')),
            fallback ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
          final nextPage = find.byTooltip(
            locale == 'zh' ? '原文下一页' : 'Next source page',
          );
          if (fallback) {
            final beforePage = session.text;
            await tester.tap(nextPage);
            await tester.pumpAndSettle();
            expect(doc.engine.selection.extent, greaterThan(0));
            expect(session.text, beforePage);
          } else {
            expect(nextPage, findsNothing);
          }
          expect(
            identical(
              tester
                  .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
                  .controller,
              doc,
            ),
            true,
          );
        }
        watch.reset();
        doc.input.command(
          live.SetSelection(source.text.length - 4, source.text.length),
        );
        doc.input.command(const live.InsertText('末尾 📝'));
        expect(session.text, '${raw.substring(0, raw.length - 4)}末尾 📝');
        doc.input.command(const live.Undo());
        expect(session.text, raw);
        doc.input.command(const live.Redo());
        final editUs = watch.elapsedMicroseconds;
        await tester.pumpAndSettle();
        expect(doc.engine.sourceMode, fallback);
        expect(session.text, '${raw.substring(0, raw.length - 4)}末尾 📝');
        watch.reset();
        await tester.runAsync(() => fixture.store.save(session));
        final saveUs = watch.elapsedMicroseconds;
        expect(
          await tester.runAsync(
            () => File('${fixture.store.root.path}/large.md').readAsBytes(),
          ),
          utf8.encode(session.text),
        );
        expect(session.dirty, false);
        final evidence = Platform.environment['STARMDS_EVIDENCE'];
        if (evidence != null) {
          await tester.runAsync(
            () => File('$evidence/editor-$size.json').writeAsString(
              jsonEncode({
                'mode': 'Windows Debug; timings are diagnostic, not Profile',
                'pid': pid,
                'bytes': size,
                'fallback': doc.engine.sourceMode,
                'openUs': openUs,
                'editUndoRedoUs': editUs,
                'saveUs': saveUs,
                'completeBytesVerified': true,
              }),
            ),
          );
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
