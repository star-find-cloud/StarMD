import 'dart:convert';
import 'dart:io';

import 'package:starmd/editor/live_document_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android reader renders fenced code and retains original bytes', (
    tester,
  ) async {
    final path = (await filesChannel.invokeMethod<String>('root'))!;
    final root = await Directory(
      '$path/fenced-${DateTime.now().microsecondsSinceEpoch}',
    ).create();
    final store = DocumentStore(root, WorkspaceQueue());
    final samples = <String, List<int>>{};
    for (final entry in {'lf': '\n', 'crlf': '\r\n', 'cr': '\r'}.entries) {
      final source = [
        '# Code',
        '',
        '```',
        'go',
        '```',
        '',
        '```go',
        'package main',
        '',
        'func main() {',
        '\tprintln("hello")',
        '}',
        '```',
        '',
        'after',
      ].join(entry.value);
      samples['${entry.key}.md'] = utf8.encode(source);
      await store.import('${entry.key}.md', samples['${entry.key}.md']!);
    }
    await tester.pumpWidget(StarMdApp(store: store));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pumpAndSettle();
    for (final sample in samples.entries) {
      await tester.tap(find.text(sample.key).first);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();
      final editor = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      final displayed = editor.controller.engine.document.projection.rows
          .map((row) => row.text)
          .join('\n');
      expect(displayed, contains('package main'));
      expect(displayed, isNot(contains('```')));
      expect(
        await File('${root.path}/${sample.key}').readAsBytes(),
        sample.value,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });
}
