import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'OPPO single editor long-press menu, blocks and automatic Markdown recognition',
    (tester) async {
      final path = (await filesChannel.invokeMethod<String>('root'))!;
      final root = await Directory(
        '$path/menu-${DateTime.now().microsecondsSinceEpoch}',
      ).create();
      final store = DocumentStore(root, WorkspaceQueue());
      await store.import('menu.md', [239, 187, 191]);
      await tester.pumpWidget(StarMdApp(store: store));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('menu.md').first);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pumpAndSettle();
      for (final label in ['源码', '即时编辑', '阅读', 'Source', 'Edit', 'Read']) {
        expect(find.text(label), findsNothing);
      }
      final editor = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      final controller = editor.controller;
      Future<void> menu() async {
        await tester.longPressAt(
          tester.getTopLeft(find.byType(LiveDocumentEditor)) +
              const Offset(24, 24),
        );
        await tester.pumpAndSettle();
      }

      Finder label(String en, String zh) =>
          find.byWidgetPredicate((w) => w is Text && [en, zh].contains(w.data));
      await menu();
      for (final pair in [
        ('Table', '表格'),
        ('Code block', '代码块'),
        ('Quote', '引用'),
      ]) {
        expect(label(pair.$1, pair.$2), findsOneWidget);
      }
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
      await binding.takeScreenshot('oppo-insert-menu');
      await tester.tap(label('Table', '表格'));
      await tester.pumpAndSettle();
      expect(
        controller.engine.document.projection.rows.any(
          (r) => r.kind == live.RowKind.tableCell,
        ),
        true,
      );
      await binding.takeScreenshot('oppo-insert-table');
      controller.input.command(const live.Undo());
      await tester.pumpAndSettle();
      expect(controller.source.text, '');
      await menu();
      await tester.tap(label('Code block', '代码块'));
      await tester.pumpAndSettle();
      expect(controller.source.text, contains('```\n\n```'));
      expect(controller.engine.selection.extent, 4);
      controller.input.command(
        const live.InsertText(
          'package main\n\nfunc main() { println("hello") }',
        ),
      );
      await tester.pumpAndSettle();
      await binding.takeScreenshot('oppo-insert-code');
      await menu();
      await tester.tap(label('Quote', '引用'));
      await tester.pumpAndSettle();
      expect(controller.source.text, contains('> '));
      expect(controller.source.text, contains('package main'));
      await tester.tap(label('Save', '保存'));
      await tester.pumpAndSettle();
      final saved = (await store.open('menu.md')).text;
      expect(saved, controller.source.session.text);
      // Paste through the same platform clipboard/menu path used by the app.
      const markdown =
          '| A | B |\n| --- | --- |\n| x | y |\n\n```go\npackage main\n```';
      await Clipboard.setData(const ClipboardData(text: markdown));
      controller.input.command(const live.SelectAll());
      await tester.pump();
      // Keep the explicit selection and open the host menu at a harmless position.
      tester
          .widget<live.FlarkEditorWidget>(find.byType(live.FlarkEditorWidget))
          .onContextMenuRequested!
          .call(
            tester.getTopLeft(find.byType(LiveDocumentEditor)) +
                const Offset(24, 24),
          );
      await tester.pumpAndSettle();
      await tester.tap(label('Paste', '粘贴'));
      await tester.pumpAndSettle();
      final rows = controller.engine.document.projection.rows;
      expect(rows.any((r) => r.kind == live.RowKind.tableCell), true);
      expect(rows.any((r) => r.kind == live.RowKind.codeBlock), true);
      expect(controller.source.text, markdown);
      await binding.takeScreenshot('oppo-recognized-markdown');
      await tester.pumpWidget(const SizedBox());
    },
  );
}
