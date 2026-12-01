import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('OPPO live fence completion, Go colors and safe save', (
    tester,
  ) async {
    final path = (await filesChannel.invokeMethod<String>('root'))!;
    final root = await Directory(
      '$path/live-${DateTime.now().microsecondsSinceEpoch}',
    ).create();
    final store = DocumentStore(root, WorkspaceQueue());
    await store.import('go.md', [
      239,
      187,
      191,
      ...utf8.encode('# Go\r\n\r\n'),
    ]);
    final session = await store.open('go.md');
    final source = SourceTextController(session);
    final controller = await LiveDocumentController.create(source);
    final focus = FocusNode();
    live.FlarkPaintObservation? paint;
    final keyboard = tester.testTextInput..register();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: live.FlarkEditorWidget(
                controller: controller.input,
                focusNode: focus,
                showToolbar: false,
                showImagePreviews: false,
                onPaint: (value) => paint = value,
              ),
            ),
          ),
        ),
      );
      focus.requestFocus();
      controller.input.command(live.SetSelection.caret(source.text.length));
      await tester.pump();
      expect(keyboard.hasAnyClients, true);
      var platformValue = TextEditingValue.fromJSON(keyboard.editingState!);
      for (final character in '```go'.split('')) {
        platformValue = platformValue.replaced(
          platformValue.selection,
          character,
        );
        keyboard.updateEditingValue(platformValue);
        await tester.pump();
        // Flutter need not echo a value the IME already sent. Preserve the
        // platform's own updated value, including an explicit engine rebase.
        platformValue = controller.input.value;
      }
      expect(controller.engine.source, '# Go\n\n```go');
      final state = controller.input.value;
      keyboard.updateEditingValue(state.replaced(state.selection, '\n'));
      await tester.pump();
      expect(controller.engine.source, '# Go\n\n```go\n\n```');
      expect(controller.engine.selection.extent, '# Go\n\n```go\n'.length);
      final code = controller.input.value;
      keyboard.updateEditingValue(
        code.replaced(
          code.selection,
          'package main\n\nfunc main() {\n  println("hello")\n}',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(paint!.rows.join('\n'), contains('package main'));
      expect(
        paint!.resolvedStyles
            .expand((styles) => styles)
            .map((style) => style.color)
            .toSet()
            .length,
        greaterThan(1),
      );
      expect(
        controller.engine.codeEditing!.highlight('package main', 'go').tokens,
        isNotEmpty,
      );
      await store.save(session);
      expect((await store.open('go.md')).text, session.text);
      expect(session.text, contains('```go\r\npackage main\r\n'));
      expect(await File('${root.path}/go.md').readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode(session.text),
      ]);
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
      await binding.takeScreenshot('oppo-live-go');
    } finally {
      await tester.pumpWidget(const SizedBox());
      keyboard.unregister();
      focus.dispose();
      controller.dispose();
      source.dispose();
      session.dispose();
    }
  });
}
