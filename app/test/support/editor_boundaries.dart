import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';

import 'isolated_workspace.dart';

void editorBoundaryTests() {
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

  for (final size in [10 * 1024, 100 * 1024, 1024 * 1024]) {
    testWidgets(
      '$size byte document opens, edits, undoes and saves without truncation',
      (tester) async {
        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        const line =
            'paragraph 0123456789 abcdefghijklmnopqrstuvwxyz 0123456789 0123456789  \r\n\r\n';
        final raw =
            '${(line * (size ~/ line.length + 1)).substring(0, size - 4)}TAIL';
        final watch = Stopwatch()..start();
        final session = (await tester.runAsync(() async {
          await fixture.store.import('large.md', utf8.encode(raw));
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
        expect(doc.engine.sourceMode, size > 128 * 1024);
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
            size > 128 * 1024 ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
          if (size > 128 * 1024) {
            final beforePage = session.text;
            await tester.tap(
              find.byTooltip(locale == 'zh' ? '原文下一页' : 'Next source page'),
            );
            await tester.pumpAndSettle();
            expect(doc.engine.selection.extent, greaterThan(0));
            expect(session.text, beforePage);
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
