import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as host;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android rendered GFM cell edit preserves surrounding bytes', (
    tester,
  ) async {
    expect(Platform.isAndroid, isTrue);
    const source =
        '# 标题\r\n\r\n目标 📝 e\u0301  \r\n\n~~~\r\n[[unknown]]\r\n~~~\r\n\r\n'
        '| 领域 | 计划 |\r\n| :--- | ---: |\r\n| 编辑 |  待办  |\r\n\r\n尾行  ';
    final controller = FlarkController(markdown: source);
    // Send deterministic platform-channel updates to the real editor input
    // client. Physical Gboard composition is a separate device check.
    final keyboard = tester.testTextInput..register();
    try {
      await controller.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FlarkEditor(controller: controller, autofocus: true),
          ),
        ),
      );
      await tester.pump();
      expect(controller.state.mode, FlarkMode.rendered);
      final cell = source.indexOf('待办');
      controller.setSelection(cell, cell + '待办'.length);
      await tester.pump();
      expect(keyboard.hasAnyClients, isTrue);
      final state = TextEditingValue.fromJSON(keyboard.editingState!);
      expect(state.selection.textInside(state.text), '待办');
      keyboard.updateEditingValue(state.replaced(state.selection, '完成'));
      await tester.pump();
      expect(
        utf8.encode(controller.markdown),
        utf8.encode(source.replaceFirst('待办', '完成')),
      );
      controller.undo();
      await tester.pump();
      expect(controller.markdown, source);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      keyboard.unregister();
    }
  });

  testWidgets('Android renders a dense 100 KiB document after keyboard input', (
    tester,
  ) async {
    expect(Platform.isAndroid, isTrue);
    const row = '## Note\n\nRegular **bold** text and `code`.\n\n';
    const size = 100 * 1024;
    final source = (row * (size ~/ row.length + 1)).substring(0, size);
    final controller = FlarkController(
      markdown: source,
      syncLimit: 128 * 1024,
      liveLimits: const FlarkLiveLimits(
        lines: 12000,
        blocks: 12000,
        runs: 32768,
      ),
    );
    final keyboard = tester.testTextInput..register();
    host.FlarkController? bridge;
    try {
      await controller.ready;
      expect(controller.state.mode, FlarkMode.rendered);
      bridge = host.FlarkController(controller.session.engine!);
      FlarkPaintObservation? paint;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: host.FlarkEditorWidget(
              controller: bridge,
              session: controller.session,
              autofocus: true,
              onPaint: (observation) => paint = observation,
            ),
          ),
        ),
      );
      await tester.pump();
      final start = source.indexOf('Note');
      controller.setSelection(start, start);
      await tester.pump();
      expect(keyboard.hasAnyClients, isTrue);
      final state = TextEditingValue.fromJSON(keyboard.editingState!);
      final caret = state.selection.extentOffset;
      keyboard.updateEditingValue(
        TextEditingValue(
          text: state.text.replaceRange(caret, caret, 'x'),
          selection: TextSelection.collapsed(offset: caret + 1),
        ),
      );
      await tester.pump();
      expect(
        controller.markdown == source.replaceRange(start, start, 'x'),
        isTrue,
      );
      expect(controller.state.mode, FlarkMode.rendered);
      expect(paint!.rows.any((line) => line.contains('xNote')), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox());
      bridge?.dispose();
      controller.dispose();
      keyboard.unregister();
    }
  });

  testWidgets('Android 1 MiB file round trip through Flark source mode', (
    tester,
  ) async {
    expect(Platform.isAndroid, isTrue);
    const bom = [0xef, 0xbb, 0xbf];
    const fileSize = 1024 * 1024;
    const first = '# Files\r\n\r\n旧词  \r\n';
    const row = 'Trailing spaces  \r\nA second line\n';
    final remaining = fileSize - bom.length - utf8.encode(first).length;
    final source =
        first +
        row * (remaining ~/ row.length) +
        'a' * (remaining % row.length);
    final directory = await Directory.systemTemp.createTemp(
      'starmd-flark-large-',
    );
    FlarkController? controller;
    try {
      final original = File('${directory.path}/original.md');
      await original.writeAsBytes([
        ...bom,
        ...utf8.encode(source),
      ], flush: true);
      final bytes = await original.readAsBytes();
      expect(bytes.length, fileSize);
      final filePrefix = bytes.sublist(0, bom.length);
      expect(filePrefix, bom);
      controller = FlarkController(markdown: utf8.decode(bytes));
      await controller.ready;
      expect(controller.state.mode, FlarkMode.source);
      final start = controller.markdown.indexOf('旧词');
      expect(start, greaterThanOrEqualTo(0));
      controller.setSelection(start, start + '旧词'.length);
      controller.insertText('新词');
      final saved = File('${directory.path}/saved.md');
      await saved.writeAsBytes([
        ...filePrefix,
        ...utf8.encode(controller.markdown),
      ], flush: true);
      final actual = await saved.readAsBytes();
      expect(actual.length, fileSize);
      final expected = [
        ...bom,
        ...utf8.encode(source.replaceFirst('旧词', '新词')),
      ];
      expect(listEquals(actual, expected), isTrue);
    } finally {
      controller?.dispose();
      await directory.delete(recursive: true);
    }
  });
}
