import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livemd_flutter/livemd_flutter.dart';
import 'package:starmd_editor_probe/editor_probe.dart';

void main() {
  test('strict UTF-8 and lossless 1 MiB source through controller', () {
    expect(
      () => MarkdownSnapshot.fromBytes([0xc3, 0x28]),
      throwsFormatException,
    );
    final sample = List.filled(65536, '12345678901234\r\n').join();
    final bytes = utf8.encode(sample);
    expect(bytes.length, 1024 * 1024);
    final opened = MarkdownSnapshot.fromBytes(bytes);
    final controller = LiveMarkdownController(text: opened.text);
    addTearDown(controller.dispose);
    expect(opened.encode(controller.text), orderedEquals(bytes));
  });

  testWidgets(
    'one styled native field reveals syntax at the caret and accepts composing input',
    (tester) async {
      const initial = '# Topic\n\n**bold**\n\nA📝 ';
      final document = LiveMarkdownController(text: initial);
      await tester.pumpWidget(
        MaterialApp(home: EditorProbePage(controller: document)),
      );
      expect(find.byType(EditableText), findsOneWidget);
      final field = find.byType(EditableText);
      final render = tester.allRenderObjects.whereType<RenderEditable>().single;
      List<TextSpan> spansFor(String text) {
        final spans = <TextSpan>[];
        render.text!.visitChildren((span) {
          if (span is TextSpan && span.text == text) spans.add(span);
          return true;
        });
        return spans;
      }

      expect(
        spansFor('bold').single.style!.fontWeight!.value,
        greaterThanOrEqualTo(600),
      );
      final collapsedSize = spansFor('**').first.style!.fontSize!;
      document.setSelection(const TextSelection.collapsed(offset: 12));
      await tester.pump();
      expect(spansFor('**').first.style!.fontSize!, greaterThan(collapsedSize));
      expect(document.text, initial);
      await tester.showKeyboard(field);
      final configuration = tester.testTextInput.setClientArgs!;
      expect(configuration['enableSuggestions'], isTrue);
      expect(configuration['obscureText'], isFalse);
      expect(configuration['autocorrect'], isFalse);
      expect(configuration['inputType']['name'], 'TextInputType.multiline');

      Future<void> update(String suffix, TextRange range) async {
        final next = TextEditingValue(
          text: initial + suffix,
          selection: TextSelection.collapsed(
            offset: initial.length + suffix.length,
          ),
          composing: range,
        );
        tester.testTextInput.updateEditingValue(next);
        await tester.pump();
        expect(document.value, next);
      }

      await update(
        'ni',
        TextRange(start: initial.length, end: initial.length + 2),
      );
      await update('你', TextRange.empty);
      await update('你，', TextRange.empty);
      await update('你', TextRange.empty);
      final finalValue = document.value;
      expect(document.canUndo, isTrue);
      document.undo();
      await tester.pump();
      // The editor may group consecutive keystrokes into one undo transaction.
      expect(document.text, isIn([initial, '${initial}ni', '${initial}你，']));
      document.redo();
      await tester.pump();
      expect(document.value, finalValue);
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    },
  );

  testWidgets(
    'hardware backspace preserves grapheme boundaries for combined accents and emoji',
    (tester) async {
      const prefix = '# Heading\n\n';
      const accented = 'e\u0301';
      const source = '${prefix}${accented}👩‍💻';
      final document = LiveMarkdownController(text: source);
      await tester.pumpWidget(
        MaterialApp(home: EditorProbePage(controller: document)),
      );
      await tester.showKeyboard(find.byType(EditableText));
      document.setSelection(
        const TextSelection.collapsed(offset: source.length),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(document.text, '${prefix}${accented}');
      expect(document.selection.extentOffset, prefix.length + accented.length);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(document.text, prefix);
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    },
  );

  testWidgets(
    'live source-table adapter edits only the selected word and preserves undo',
    (tester) async {
      const original =
          '| 领域 | 计划 |\r\n| :--- | ---: |\r\n| 编辑 |  待办  |\r\n\n**仍为粗体**';
      final snapshot = MarkdownSnapshot.fromBytes([
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode(original),
      ]);
      final document = LiveMarkdownController(text: snapshot.text);
      await tester.pumpWidget(
        MaterialApp(home: EditorProbePage(controller: document)),
      );
      final field = find.byType(EditableText);
      expect(field, findsOneWidget);
      expect(find.byKey(const ValueKey('table-cell-0-2-1')), findsNothing);
      await tester.showKeyboard(field);
      final configuration = tester.testTextInput.setClientArgs!;
      expect(configuration['enableSuggestions'], isTrue);
      expect(configuration['obscureText'], isFalse);
      expect(configuration['autocorrect'], isFalse);
      expect(configuration['inputType']['name'], 'TextInputType.multiline');
      final offset = original.indexOf('待办');
      document.setSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 2),
      );
      await tester.pump();
      final surface = tester.allRenderObjects
          .whereType<RenderEditable>()
          .single;
      expect(surface.selection, document.selection);
      bool styled = false;
      surface.text!.visitChildren((span) {
        if (span is TextSpan && span.text == '仍为粗体') {
          styled = (span.style?.fontWeight?.value ?? 0) >= 600;
        }
        return true;
      });
      expect(styled, isTrue);

      final expected = original.replaceFirst('待办', '完成');
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: expected,
          selection: TextSelection.collapsed(offset: offset + 2),
        ),
      );
      await tester.pump();
      expect(snapshot.encode(document.text), [
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode(expected),
      ]);
      document.undo();
      await tester.pump();
      expect(document.text, original);
      document.redo();
      await tester.pump();
      expect(document.text, expected);
      await tester.tap(find.byKey(const ValueKey(ProbeMode.read)));
      await tester.pumpAndSettle();
      expect(find.byType(Table), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey(ProbeMode.live)));
      await tester.pumpAndSettle();
      expect(document.text, expected);
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    },
  );

  testWidgets(
    'source mode replaces only selected table text and retains irregular padding',
    (tester) async {
      const original = '| A | B |\r\n| --- | --- |\r\n| 左 |  待办  |';
      final document = LiveMarkdownController(text: original);
      await tester.pumpWidget(
        MaterialApp(home: EditorProbePage(controller: document)),
      );
      await tester.tap(find.byKey(const ValueKey(ProbeMode.source)));
      await tester.pumpAndSettle();
      await tester.showKeyboard(find.byType(EditableText));
      final next = original.replaceFirst('待办', '完成');
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.indexOf('完成') + 2),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey(ProbeMode.live)));
      await tester.pumpAndSettle();
      expect(document.text, next);
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    },
  );

  testWidgets(
    'three modes and local edit preserve original file bytes and Git diff',
    (tester) async {
      const original =
          '# 标题\r\n\r\n目标 📝 e\u0301  \r\n\n~~~\r\n[[unknown]]\r\n~~~';
      final before = [0xef, 0xbb, 0xbf, ...utf8.encode(original)];
      final dir = Directory.systemTemp.createTempSync('starmd-editor-test-');
      try {
        final file = File('${dir.path}/probe.md')..writeAsBytesSync(before);
        String git(List<String> args) {
          final r = Process.runSync('git', [
            '-c',
            'core.autocrlf=false',
            ...args,
          ], workingDirectory: dir.path);
          if (r.exitCode != 0) fail('git ${args.first} failed: ${r.stderr}');
          return r.stdout as String;
        }

        git(['init', '-q']);
        // Disable system attributes and CRLF conversion for this synthetic file.
        File('${dir.path}/.gitattributes')
            .writeAsStringSync('probe.md -text\n');
        git(['add', '--', 'probe.md']);
        final snapshot = MarkdownSnapshot.fromBytes(file.readAsBytesSync());
        final document = LiveMarkdownController(text: snapshot.text);
        await tester.pumpWidget(
          MaterialApp(home: EditorProbePage(controller: document)),
        );
        for (final mode in [ProbeMode.source, ProbeMode.read, ProbeMode.live]) {
          await tester.tap(find.byKey(ValueKey(mode)));
          await tester.pumpAndSettle();
        }
        expect(document.canUndo, isFalse);
        file.writeAsBytesSync(snapshot.encode(document.text));
        expect(file.readAsBytesSync(), before);
        expect(git(['diff', '--', 'probe.md']), isEmpty);

        final changed = original.replaceFirst('目标', '完成');
        await tester.showKeyboard(find.byType(EditableText));
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: changed,
            selection: TextSelection.collapsed(
              offset: changed.indexOf('完成') + 2,
            ),
          ),
        );
        await tester.pump();
        file.writeAsBytesSync(snapshot.encode(document.text));
        expect(file.readAsBytesSync(), [
          0xef,
          0xbb,
          0xbf,
          ...utf8.encode(changed),
        ]);
        expect(
          git(['diff', '--numstat', '--', 'probe.md']).trim(),
          '1\t1\tprobe.md',
        );
        await tester.pumpWidget(const SizedBox());
        document.dispose();
      } finally {
        dir.deleteSync(recursive: true);
      }
    },
  );
}
