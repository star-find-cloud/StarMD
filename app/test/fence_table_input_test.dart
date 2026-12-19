import 'dart:convert';

import 'package:flark_flutter/code.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  const table = '| 分类 | 示例 |\n| --- | --- |\n| 一 | `+` |';
  const following = '$table\n\n```dart\nold();\n```';
  const initial = '说明\n\n$following';
  for (final (description, sourceText, after) in [
    ('unknown language', '```m\n\n```', ''),
    ('before a table', '前文\n```m\n\n```\n$following', '前文\n\n$following'),
    ('without a body line', '~~~python\n~~~', ''),
    ('unclosed at EOF', '```m', ''),
    ('whitespace body', '~~~\n  \n\t\n~~~', ''),
    ('unclosed whitespace body', '```m\n  \n\t', ''),
  ]) {
    for (final key in [
      const live.Newline(),
      const live.DeleteBackward(),
      const live.DeleteForward(),
    ]) {
      test(
        'remove empty fence with ${key.runtimeType}: $description',
        () async {
          final session = DocumentSession(
            'empty.md',
            sourceText,
            Uint8List.fromList(utf8.encode(sourceText)),
            false,
          );
          final source = SourceTextController(session);
          final doc = await LiveDocumentController.create(source);
          addTearDown(() {
            doc.dispose();
            source.dispose();
            session.dispose();
          });
          final fence = doc.engine.document.projection.rows.firstWhere(
            (r) => r.fenced,
          );
          doc.input.command(live.SetSelection.caret(fence.sourceForDisplay(0)));
          expect(doc.input.command(key), isTrue);
          expect(doc.input.notice, isNull);
          expect(source.text, after);
          doc.input.command(const live.Undo());
          expect(source.text, sourceText);
        },
      );
    }
  }
  testWidgets(
    'open the fence picker, filter and click a language before a table',
    (tester) async {
      final session = DocumentSession(
        'menu.md',
        initial,
        Uint8List.fromList(utf8.encode(initial)),
        false,
      );
      final source = SourceTextController(session);
      final doc = (await tester.runAsync(
        () => LiveDocumentController.create(source),
      ))!;
      final theme = ThemeData(
        platform: TargetPlatform.windows,
        fontFamily: 'TestBodyFont',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: LiveDocumentEditor(controller: doc)),
        ),
      );
      final focus = tester
          .widget<live.FlarkEditorWidget>(find.byType(live.FlarkEditorWidget))
          .focusNode!;
      focus.requestFocus();
      await tester.pump();
      doc.input.command(const live.SetSelection.caret(3));
      Future<void> type(String text) async {
        final value = doc.input.value;
        tester.testTextInput.updateEditingValue(
          value.replaced(value.selection, text),
        );
        await tester.pumpAndSettle();
      }

      await type('``');
      expect(find.text('代码块语言'), findsNothing);
      await type('`');
      expect(find.text('代码块语言'), findsOneWidget);
      TextStyle renderedStyle(String label) => tester
          .widget<RichText>(
            find.descendant(
              of: find.text(label),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style!;
      final titleStyle = renderedStyle('代码块语言');
      expect(titleStyle.fontFamily, theme.textTheme.bodyMedium!.fontFamily);
      expect(titleStyle.fontWeight, FontWeight.normal);
      for (final label in ['JavaScript', 'TypeScript', 'JSON', 'Python']) {
        expect(renderedStyle(label), titleStyle, reason: label);
      }
      final list = tester.widget<ListView>(find.byType(ListView).last);
      expect(
        list.childrenDelegate.estimatedChildCount,
        FlarkCodeMirror().languages.length +
            1, // Includes the Mermaid renderer.
      );
      await type('py');
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        contains(tester.getSemantics(find.text('Python'))),
      );
      await tester.tap(find.text('Python'));
      await tester.pumpAndSettle();
      expect(find.text('代码块语言'), findsNothing);
      expect(doc.engine.source, '说明\n```python\n\n```\n$following');
      expect(doc.engine.selection.extent, '说明\n```python\n'.length);
      expect(focus.hasFocus, true);
      expect(
        doc.engine.document.projection.rows.where(
          (row) => row.kind == live.RowKind.tableCell,
        ),
        hasLength(4),
      );
      doc.input.command(const live.Undo());
      expect(doc.engine.source, '说明\n```py\n$following');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('代码块语言'), findsNothing);
      expect(doc.engine.source, '说明\n```py\n$following');
      await tester.pumpWidget(const SizedBox());
      doc.dispose();
      source.dispose();
      session.dispose();
    },
  );
  testWidgets(
    'the paint surface keeps table cells throughout fence entry for every language',
    (tester) async {
      final session = DocumentSession(
        'paint.md',
        initial,
        Uint8List.fromList(utf8.encode(initial)),
        false,
      );
      final source = SourceTextController(session);
      final doc = (await tester.runAsync(
        () => LiveDocumentController.create(source),
      ))!;
      live.FlarkPaintObservation? frame;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: live.FlarkEditorWidget(
              controller: doc.input,
              showToolbar: false,
              onPaint: (value) => frame = value,
            ),
          ),
        ),
      );
      for (final language in [
        '',
        ...FlarkCodeMirror().languages.map((l) => l.name),
        'unknown',
      ]) {
        source.text = initial;
        doc.input.command(const live.SetSelection.caret(3));
        for (final part in ['```', if (language.isNotEmpty) language]) {
          doc.input.command(live.InsertText(part));
          await tester.pump();
          expect(
            frame!.rows,
            containsAllInOrder(['分类', '示例', '一', '+']),
            reason: language,
          );
          expect(frame!.rows.join('\n'), contains('```'), reason: language);
        }
        doc.input.command(const live.Newline());
        doc.input.command(const live.InsertText('x'));
        doc.input.command(const live.Newline());
        doc.input.command(const live.Newline());
        doc.input.command(const live.InsertText('y'));
        await tester.pump();
        expect(
          frame!.rows.map((row) => row.replaceAll(RegExp(r'[ \t]+'), '')),
          containsAllInOrder(['x\n\ny', '分类', '示例', '一', '+']),
          reason: language,
        );
      }
      await tester.pumpWidget(const SizedBox());
      doc.dispose();
      source.dispose();
      session.dispose();
    },
  );
  for (final marker in ['```', '~~~']) {
    for (final language in {
      '',
      ...FlarkCodeMirror().languages.map((language) => language.name),
      'c++',
      'custom-lang',
    }) {
      for (final platform in [false, true]) {
        test(
          'type $marker$language before table, platform=$platform',
          () async {
            final session = DocumentSession(
              'test.md',
              initial,
              Uint8List.fromList(utf8.encode(initial)),
              false,
            );
            final source = SourceTextController(session);
            final doc = await LiveDocumentController.create(source);
            addTearDown(() {
              doc.dispose();
              source.dispose();
              session.dispose();
            });
            final input = doc.input;
            void type(String chars) {
              if (platform) {
                input.receive(
                  input.value.replaced(input.value.selection, chars),
                );
              } else if (chars == '\n') {
                input.command(const live.Newline());
              } else {
                input.command(live.InsertText(chars));
              }
            }

            void checkTable() {
              expect(doc.engine.sourceMode, isFalse);
              expect(
                doc.engine.document.projection.rows
                    .where((r) => r.kind == live.RowKind.tableCell)
                    .map((r) => r.text),
                ['分类', '示例', '一', '+'],
              );
              expect(session.text, endsWith(following));
            }

            input.command(const live.SetSelection.caret(3));
            var opener = '';
            for (final c in '$marker$language'.split('')) {
              type(c);
              opener += c;
              expect(source.text, '说明\n$opener\n$following');
              checkTable();
            }
            type('\n');
            final emptyBlock = source.text;
            type('\n');
            expect(source.text, initial);
            expect(input.notice, isNull);
            checkTable();
            input.command(const live.Undo());
            expect(source.text, emptyBlock);
            type('package main');
            type('\n');
            type('\n');
            expect(source.text.split('\n').take(6).map((line) => line.trim()), [
              '说明',
              opener,
              'package main',
              '',
              '',
              marker,
            ]);
            expect(
              doc.engine.document.rowAt(doc.engine.selection.extent).kind,
              live.RowKind.codeBlock,
            );
            type('func main() {');
            type('\n');
            expect(
              doc.engine.document.rowAt(doc.engine.selection.extent).kind,
              live.RowKind.codeBlock,
            );
            type('}');
            checkTable();
            expect(
              doc.engine.document.projection.rows
                  .where((r) => r.kind == live.RowKind.codeBlock)
                  .first
                  .text
                  .split('\n')
                  .map((line) => line.trim())
                  .take(3),
              ['package main', '', 'func main() {'],
            );
          },
        );
      }
    }
  }
}
