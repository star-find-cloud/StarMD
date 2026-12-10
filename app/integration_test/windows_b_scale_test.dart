import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/chat_page.dart';

import '../test/b_heading_test.dart' as heading;
import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('Windows editor and tool replay', heading.main);
  for (final size in [32768, 235140, 786432, -1]) {
    testWidgets(
      'AI page without credentials at ${size < 0 ? 'oversize Chinese' : size}',
      (tester) async {
        tester.platformDispatcher.localesTestValue = const [Locale('en')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        final f = await IsolatedWorkspace.create();
        addTearDown(f.dispose);
        const header = '# Overview\n[Go](#end) [Miss](#gone)\n';
        const footer = '\n<a id="end"></a>\n';
        const line =
            'Some neutral documentation for measuring editor startup.\n\n';
        final raw = size < 0
            ? '${'a' * 53}${'文' * (786432 - 53)}'
            : '$header${(line * (size ~/ line.length + 1)).substring(0, size - header.length - footer.length)}$footer';
        final bytes = utf8.encode(raw);
        expect(bytes.length, size < 0 ? 2359190 : size);
        const name = 'sample.md';
        await f.store.import(name, bytes);
        final file = await f.store.resolve(name);
        Future<void> waitFor(Finder finder, {bool settle = true}) async {
          for (var i = 0; i < 750 && finder.evaluate().isEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(finder, findsWidgets);
          if (settle) await tester.pump(const Duration(milliseconds: 350));
        }

        Future<void> click(Finder finder) async {
          await waitFor(finder);
          await tester.ensureVisible(finder.last);
          await tester.pump(const Duration(milliseconds: 150));
          await tester.tap(finder.last);
          await tester.pump(const Duration(milliseconds: 350));
        }

        final boot = Stopwatch()..start();
        await tester.pumpWidget(StarMdApp(store: f.store));
        await waitFor(find.text(name), settle: false);
        boot.stop();
        final open = Stopwatch();
        if (size > 0) {
          await tester.pump(const Duration(milliseconds: 350));
          open.start();
          await tester.tap(find.text(name).last);
          final editor = find.byType(LiveDocumentEditor);
          await waitFor(editor, settle: false);
          open.stop();
          await tester.pump(const Duration(milliseconds: 350));
          expect(
            tester
                .widget<LiveDocumentEditor>(editor)
                .controller
                .source
                .session
                .text,
            raw,
          );
          if (find.text('AI').evaluate().isEmpty) await tester.pageBack();
          await tester.pump(const Duration(milliseconds: 450));
        }
        await click(find.text('AI'));
        await click(find.byTooltip('Attachments and context'));
        await click(find.text('Choose Markdown document'));
        await click(find.widgetWithText(ListTile, name));
        final input = find.byKey(const ValueKey('chatInput'));
        if (!tester.testTextInput.isRegistered) {
          tester.testTextInput.register();
          addTearDown(tester.testTextInput.unregister);
        }
        await tester.enterText(input, '核查文中所有链接');
        await tester.pump();
        await click(find.byKey(const ValueKey('chatSend')));
        await click(find.text('Start check'));
        final chat = tester.widget<ChatPage>(find.byType(ChatPage)).session;
        if (size < 0) {
          await waitFor(find.textContaining('1 MiB'));
          expect(chat.turns.last.request.audit!.complete, isFalse);
        } else {
          final audit = chat.turns.last.request.audit!;
          for (var offset = 65536; offset < size; offset += 65536) {
            await click(find.text('Continue to the next section'));
          }
          await waitFor(find.text('Check complete'));
          expect(audit.references!.coveredUnits, size);
          expect(audit.references!.findings.map((f) => f.status.name), [
            'resolved',
            'missing',
          ]);
        }
        expect(await file.readAsBytes(), bytes);
        debugPrint(
          'B5 units=${raw.length} bytes=${bytes.length} mountMs=${boot.elapsedMilliseconds} editorMs=${open.elapsedMilliseconds} processPeakRss=${ProcessInfo.maxRss} modelRequests=0',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
