import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livemd_flutter/livemd_flutter.dart';

void main() {
  testWidgets(
    'edit a GFM table cell in place without rewriting adjacent source',
    (tester) async {
      const original = '| 领域 | 计划 |\n| :--- | ---: |\n| 编辑 |  待办  |\n\n尾行  ';
      final document = LiveMarkdownController(
        text: original,
        selection: const TextSelection.collapsed(offset: original.length),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LiveMarkdownEditor(controller: document)),
        ),
      );
      // Keys locate the real cell surface supplied by the pinned library.
      await tester.tap(find.byKey(const ValueKey('table-cell-0-2-1')));
      await tester.pump();
      final cell = find.byKey(const ValueKey('table-editor-0-2-1'));
      expect(cell, findsOneWidget);
      final localText = tester.widget<TextField>(cell).controller!.text;
      final start = localText.indexOf('待办');
      expect(start, greaterThanOrEqualTo(0));
      // Preserve even the cell-local padding exposed by the component.
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: localText.replaceFirst('待办', '完成'),
          selection: TextSelection.collapsed(offset: start + 2),
        ),
      );
      await tester.pump();
      expect(document.text, original.replaceFirst('待办', '完成'));
      document.undo();
      await tester.pump();
      expect(document.text, original);
      await tester.pumpWidget(const SizedBox());
      document.dispose();
    },
  );
}
