import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/inline_html_block.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/ui/offline_html_page.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets('local embeds are mounted in order without editing Markdown', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    await tester.runAsync(() async {
      final root = fixture.store.root.path;
      await Directory('$root/demo').create();
      await Directory('$root/requirements').create();
      await File('$root/demo/seat.js').writeAsString('const seats = [4, 5];');
      await File('$root/demo/seat.html')
          .writeAsString('<script src="seat.js"></script><p>Seats</p>');
    });
    const marker = '![[../demo/seat.html]]';
    final raw =
        'Before\n\n$marker\n\nBetween\n\n$marker\n\nAfter'
        '${List.filled(40, '\n\nFollowing paragraph').join()}';
    final session = DocumentSession(
      'requirements/flow.md',
      raw,
      utf8.encode(raw),
      false,
    );
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });

    final covered = ValueNotifier(false);
    addTearDown(covered.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: covered,
            builder: (_, covered, _) => LiveDocumentEditor(
              controller: controller,
              workspaceReferences: WorkspaceReferences(browser),
              documentPath: session.path,
              coveredByWorkspaceOverlay: covered,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final references = find.byType(InlineHtmlReference);
    expect(references, findsNWidgets(2));
    expect(
      tester.getTopLeft(references.first).dy,
      lessThan(tester.getTopLeft(references.last).dy),
    );
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    final buttons = find.text('Review local dependencies');
    await tester.tap(buttons.first);
    await waitFor(tester, find.text('demo/seat.js'));
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    expect(find.text('Review local dependencies'), findsOneWidget);
    await tester.tap(find.text('Run offline'));
    await waitFor(tester, find.text('Run just once'));
    await tester.tap(find.text('Run just once'));
    await waitFor(tester, find.byType(OfflineHtmlSurface));
    final running = tester.element(find.byType(OfflineHtmlSurface));
    expect(session.text, raw);
    expect(session.dirty, false);
    covered.value = true;
    await tester.pumpAndSettle();
    expect((running.widget as OfflineHtmlSurface).visible, isFalse);
    covered.value = false;
    await tester.pumpAndSettle();
    expect((running.widget as OfflineHtmlSurface).visible, isTrue);

    final hits = await tester.runAsync(
      () => controller.find.scan('Before|After', from: 0, regex: true),
    );
    expect(hits?.matches, hasLength(2));
    expect(controller.find.replaceAll('Replacement').count, 2);
    await tester.pumpAndSettle();
    expect(session.text, raw.replaceAll(RegExp('Before|After'), 'Replacement'));
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    controller.input.command(const live.Undo());
    await tester.pumpAndSettle();
    expect(session.text, raw);
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    controller.input.command(const live.Redo());
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    controller.input.command(const live.Undo());
    await tester.pumpAndSettle();
    expect(session.text, raw);
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));

    controller.input.command(const live.SetSelection(0, 0));
    controller.input.command(const live.InsertText('New\n\n'));
    await tester.pumpAndSettle();
    expect(session.text, 'New\n\n$raw');
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    controller.input.command(const live.Undo());
    await tester.pumpAndSettle();
    expect(session.text, raw);
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    final editor = tester.state<live.FlarkEditorWidgetState>(
      find.byType(live.FlarkEditorWidget),
    );
    editor.revealSource(raw.lastIndexOf(marker), viewportY: 10);
    await tester.pumpAndSettle();
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    expect(running.mounted, true);
    expect(find.text('Review local dependencies'), findsOneWidget);
    await tester.tap(find.text('Review local dependencies'));
    await waitFor(tester, find.text('demo/seat.js'));
    await tester.tap(find.text('Run offline'));
    await waitFor(tester, find.text('Run just once'));
    await tester.tap(find.text('Run just once'));
    await waitFor(tester, find.byType(OfflineHtmlSurface));
    final second = tester.element(find.byType(OfflineHtmlSurface));
    expect(second, isNot(same(running)));
    editor.revealSource(0, viewportY: 0);
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    expect(second.mounted, true);
    await tester.pumpWidget(const SizedBox());
    expect(running.mounted, false);
  });

  testWidgets('missing or changed HTML never runs the unreviewed version', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    final file = File('${fixture.store.root.path}/seat.html');
    const raw = 'Before\n\n![[seat.html]]\n\nAfter';
    final session = DocumentSession('flow.md', raw, utf8.encode(raw), false);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveDocumentEditor(
            controller: controller,
            workspaceReferences: WorkspaceReferences(browser),
            documentPath: session.path,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review local dependencies'));
    await waitFor(tester, find.text('File missing'));
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    await tester.runAsync(() => file.writeAsString('<main>A</main>'));
    await tester.tap(find.text('Review local dependencies'));
    await waitFor(tester, find.text('Run offline'));
    await tester.tap(find.text('Run offline'));
    await waitFor(tester, find.text('Run just once'));
    await tester.runAsync(() => file.writeAsString('<main>B</main>'));
    await tester.tap(find.text('Run just once'));
    await waitFor(
      tester,
      find.text(
        'The page or its dependencies changed. Review the updated list before running.',
      ),
    );
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    expect(session.text, raw);
    expect(session.dirty, false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'native fragments and fenced details remain separate from source',
    (tester) async {
      const markdown =
          'Start\n\n'
          '<div role="status">Choose again.</div>\n\n'
          '```html\n<details><summary>Ticket</summary>38 yuan</details>\n```\n\n'
          '```text\n![[page.html]]\n```\n\n'
          '`![[page.html]]`\n\nEnd';
      final session = DocumentSession(
        'flow.md',
        markdown,
        utf8.encode(markdown),
        false,
      );
      final source = SourceTextController(session);
      final controller = (await tester.runAsync(
        () => LiveDocumentController.create(source),
      ))!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LiveDocumentEditor(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(InlineHtmlReference), findsNothing);
      expect(find.byType(InlineHtmlFragment), findsOneWidget);
      expect(find.text('Choose again.'), findsOneWidget);
      await tester.tap(find.text('Show preview'));
      await tester.pumpAndSettle();
      expect(find.byType(InlineHtmlFragment), findsNWidgets(2));
      await tester.tap(find.text('Ticket'));
      await tester.pumpAndSettle();
      expect(find.text('38 yuan'), findsOneWidget);
      await tester.tap(find.text('View source').last);
      await tester.pumpAndSettle();
      expect(find.text('Ticket'), findsNothing);
      expect(find.text('Show preview'), findsOneWidget);
      expect(session.text, markdown);
      expect(session.dirty, false);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: InlineHtmlFragment(
              source: 'Before <b>middle</b> after<script>hide me</script>',
            ),
          ),
        ),
      );
      expect(find.text('Before'), findsOneWidget);
      expect(find.text('middle'), findsOneWidget);
      expect(find.text('after'), findsOneWidget);
      expect(find.text('hide me'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Before')).dy,
        lessThan(tester.getTopLeft(find.text('middle')).dy),
      );
      expect(
        tester.getTopLeft(find.text('middle')).dy,
        lessThan(tester.getTopLeft(find.text('after')).dy),
      );
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      source.dispose();
      session.dispose();
    },
  );
}

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}
