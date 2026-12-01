import 'dart:convert';

import 'package:flark_flutter/flark_flutter.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as host;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('source, rendered mode and native input preserve table bytes', (
    t,
  ) async {
    const source =
        '# 标题\r\n\r\n目标 📝 e\u0301  \r\n\n~~~\r\n[[unknown]]\r\n~~~\r\n\r\n'
        '| 领域 | 计划 |\r\n| :--- | ---: |\r\n| 编辑 |  待办  |\r\n\r\n尾行  ';
    const bom = [0xef, 0xbb, 0xbf];
    final bytes = [...bom, ...utf8.encode(source)];
    final c = FlarkController(markdown: utf8.decode(bytes));
    await t.runAsync(() => c.ready);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FlarkEditor(controller: c, autofocus: true)),
      ),
    );
    await t.pump();
    c.setSourceMode(true);
    await t.pump();
    c.setSourceMode(false);
    await t.pump();
    expect(c.state.mode, FlarkMode.rendered);
    expect([...bom, ...utf8.encode(c.markdown)], bytes);
    final start = c.markdown.indexOf('待办');
    c.setSelection(start, start + 2);
    await t.pump();
    expect(t.testTextInput.hasAnyClients, isTrue);
    final ime = TextEditingValue.fromJSON(t.testTextInput.editingState!);
    expect(ime.selection.textInside(ime.text), '待办');
    t.testTextInput.updateEditingValue(ime.replaced(ime.selection, '完成'));
    await t.pump();
    expect(
      [...bom, ...utf8.encode(c.markdown)],
      [...bom, ...utf8.encode(source.replaceFirst('待办', '完成'))],
    );
    c.undo();
    await t.pump();
    expect(c.markdown, source);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  const dense = '## Note\n\nRegular **bold** text and `code`.\n\n';
  const prose =
      '## 开发笔记\n\n'
      '这个文档记录本地编辑器的行为和验收方法。用户在手机上保存原文后，可以在桌面查看同一份记录。'
      '修改一段内容时，其他段落的换行、空格和标记都应保留。编辑期间从源码模式切回原位模式时，'
      '**文档历史**仍保留此前的操作。提交之前可以用 `git diff` 对照修改内容。\n\n'
      '- [ ] 在两个设备上检查变更\n\n';
  for (final (sizeKiB, row, raised) in [
    (10, dense, false),
    (100, dense, false),
    (100, dense, true),
    (100, prose, true),
  ]) {
    final type = row == dense ? 'dense' : 'prose';
    testWidgets('$sizeKiB KiB $type, raised live limits=$raised', (t) async {
      final size = sizeKiB * 1024;
      final rowBytes = utf8.encode(row).length;
      final tail = row == dense
          ? row.substring(0, size % rowBytes)
          : 'a' * (size % rowBytes);
      final source = row * (size ~/ rowBytes) + tail;
      expect(utf8.encode(source).length, size);
      final c = FlarkController(
        markdown: source,
        syncLimit: raised ? 128 * 1024 : null,
        liveLimits: raised
            ? const FlarkLiveLimits(lines: 12000, blocks: 12000, runs: 32768)
            : const FlarkLiveLimits(),
      );
      await t.runAsync(() => c.ready);
      final expectedMode = sizeKiB == 100 && !raised
          ? FlarkMode.source
          : FlarkMode.rendered;
      expect(c.state.mode, expectedMode);
      final bridge = host.FlarkController(c.session.engine!);
      FlarkPaintObservation? paint;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: host.FlarkEditorWidget(
              controller: bridge,
              session: c.session,
              autofocus: true,
              onPaint: (observation) => paint = observation,
            ),
          ),
        ),
      );
      await t.pump();
      // The hidden heading prefix is outside the legal live caret range.
      final heading = row == dense ? 'Note' : '开发笔记';
      final start = source.indexOf(heading);
      c.setSelection(start, start);
      await t.pump();
      var local = TextEditingValue.fromJSON(t.testTextInput.editingState!);
      final samples = <int>[];
      for (int i = 0; i < 21; i++) {
        final caret = local.selection.extentOffset;
        final edited = TextEditingValue(
          text: local.text.replaceRange(caret, caret, 'x'),
          selection: TextSelection.collapsed(offset: caret + 1),
        );
        final sentBefore = t.testTextInput.editingState;
        final timer = Stopwatch()..start();
        t.testTextInput.updateEditingValue(edited);
        await t.pump();
        timer.stop();
        final typed = 'x' * (i + 1);
        final expected = source.replaceRange(start, start, typed);
        expect(
          c.markdown == expected,
          isTrue,
          reason: 'step $i: ${c.markdown.substring(0, 35)}',
        );
        expect(c.state.mode, expectedMode);
        expect(
          paint!.rows.any((line) => line.contains('$typed$heading')),
          isTrue,
        );
        if (i > 0) samples.add(timer.elapsedMicroseconds);
        local = identical(sentBefore, t.testTextInput.editingState)
            ? edited
            : TextEditingValue.fromJSON(t.testTextInput.editingState!);
      }
      samples.sort();
      debugPrint(
        'flark $sizeKiB KiB $type, ${source.split('\n').length} lines, '
        '${c.state.mode} raised=$raised 20 samples '
        'p95=${(samples[18] / 1000).toStringAsFixed(1)} ms',
      );
      await t.pumpWidget(const SizedBox());
      bridge.dispose();
      c.dispose();
    });
  }
}
