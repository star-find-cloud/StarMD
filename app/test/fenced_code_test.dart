import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  for (final ending in ['\n', '\r\n', '\r']) {
    testWidgets(
      'reader parses fenced code with separator ${ending.codeUnits}',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('starmd_fence_'),
        ))!;
        addTearDown(() => root.delete(recursive: true));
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
        ].join(ending);
        final bytes = utf8.encode(source);
        final store = DocumentStore(root, WorkspaceQueue());
        await tester.runAsync(() => store.import('code.md', bytes));
        await tester.runAsync(() async {
          await tester.pumpWidget(StarMdApp(store: store));
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text('code.md').first);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
        final editor = tester.widget<LiveDocumentEditor>(
          find.byType(LiveDocumentEditor),
        );
        final rendered = editor.controller.engine.document.projection.rows
            .map((row) => row.text)
            .join('\n');
        expect(rendered, contains('package main'));
        expect(rendered, isNot(contains('```')));
        expect(editor.controller.source.text, contains('```go'));
        for (final label in ['Read', 'Source', 'Edit']) {
          expect(find.text(label), findsNothing);
        }
        expect(
          await tester.runAsync(
            () => File('${root.path}/code.md').readAsBytes(),
          ),
          bytes,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
