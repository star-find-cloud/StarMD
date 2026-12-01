import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livemd_flutter/livemd_flutter.dart';
import 'package:starmd_editor_probe/editor_probe.dart';

void main() {
  const dense = '## Note\n\nRegular **bold** text and `code`.\n\n';
  const prose =
      '## 开发笔记\n\n'
      '这个文档记录本地编辑器的行为和验收方法。用户在手机上保存原文后，可以在桌面查看同一份记录。'
      '修改一段内容时，其他段落的换行、空格和标记都应保留。编辑期间从源码模式切回原位模式时，'
      '**文档历史**仍保留此前的操作。提交之前可以用 `git diff` 对照修改内容。\n\n'
      '- [ ] 在两个设备上检查变更\n\n';
  for (final (sizeKiB, type, row) in [
    (10, 'dense', dense),
    (100, 'dense', dense),
    (100, 'prose', prose),
  ]) {
    testWidgets('edit a rendered $sizeKiB KiB $type Markdown document', (
      tester,
    ) async {
      final bytes = sizeKiB * 1024;
      final rowBytes = utf8.encode(row).length;
      final tail = type == 'dense'
          ? row.substring(0, bytes % rowBytes)
          : ('a' * (bytes % rowBytes));
      final initial = row * (bytes ~/ rowBytes) + tail;
      expect(utf8.encode(initial).length, bytes);
      final document = LiveMarkdownController(text: initial);
      await tester.pumpWidget(
        MaterialApp(home: EditorProbePage(controller: document)),
      );
      final field = find.byType(EditableText);
      await tester.showKeyboard(field);
      final latencies = <int>[];
      final watch = Stopwatch();
      var source = initial;
      for (var i = 0; i < 21; i++) {
        source = 'x$source';
        watch
          ..reset()
          ..start();
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: source,
            selection: TextSelection.collapsed(offset: i + 1),
          ),
        );
        await tester.pump();
        watch.stop();
        if (i > 0) latencies.add(watch.elapsedMicroseconds);
        expect(document.text, source);
        final surface = tester.allRenderObjects
            .whereType<RenderEditable>()
            .single;
        expect(surface.plainText.startsWith('x' * (i + 1)), isTrue);
      }
      latencies.sort();
      debugPrint(
        'Widget input + pump, $sizeKiB KiB $type, ${initial.split('\n').length} lines, 20 samples: '
        'p95=${(latencies[18] / 1000).toStringAsFixed(1)} ms',
      );
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    });
  }
}
