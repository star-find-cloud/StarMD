// Copy into app/build/offline-review/ and run flutter test --no-pub.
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

import '../../test/support/isolated_workspace.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 35));
  }
  expect(finder, findsWidgets);
}

void main() {
  const marker = '![[seat.html]]';
  const pair = 'start\n\n$marker\n\n$marker\n\nend';
  late LiveDocumentController controller;
  late WorkspaceReferences refs;
  late DocumentSession session;
  final all = find.byType(InlineHtmlReference, skipOffstage: false);
  final surfaces = find.byType(OfflineHtmlSurface, skipOffstage: false);
  Future<void> open(WidgetTester t, String raw) async {
    await t.binding.setSurfaceSize(const Size(1200, 1500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final fixture = (await t.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    refs = WorkspaceReferences(browser);
    await t.runAsync(() async {
      for (final path in ['seat.html', 'other.html']) {
        await File('${fixture.store.root.path}/$path')
            .writeAsString('<p>$path</p>');
      }
    });
    session = DocumentSession('flow.md', raw, utf8.encode(raw), false);
    final source = SourceTextController(session);
    controller = (await t.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    addTearDown(() {
      controller.dispose();
      source.dispose();
      session.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveDocumentEditor(
            controller: controller,
            workspaceReferences: refs,
            documentPath: session.path,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<Element> start(WidgetTester t) async {
    await t.tap(find.text('Review local dependencies').first);
    await waitFor(t, find.text('Run offline'));
    await t.tap(find.text('Run offline'));
    await waitFor(t, find.text('Run just once').hitTestable());
    await t.tap(find.text('Run just once'));
    await waitFor(t, surfaces);
    await t.pumpAndSettle();
    expect(session.dirty, isFalse);
    return t.element(surfaces);
  }

  testWidgets('deleting the first equal reference retires only its approval', (
    t,
  ) async {
    await open(t, pair);
    expect(all, findsNWidgets(2));
    final first = await start(t);
    final survivor = t.element(all.last);
    expect(
      controller.engine.replaceSourceRange(
        pair.indexOf(marker),
        pair.lastIndexOf(marker),
        '',
      ),
      isTrue,
    );
    await t.pumpAndSettle();
    expect(session.text, 'start\n\n$marker\n\nend');
    expect(first.mounted, isFalse, reason: 'Deleted page is still running');
    expect(surfaces, findsNothing);
    expect(t.element(all), same(survivor));
  });
  testWidgets(
    'prepending a duplicate keeps the original page in second position',
    (t) async {
      const raw = 'start\n\n$marker\n\nend';
      await open(t, raw);
      final old = await start(t);
      final at = raw.indexOf(marker);
      controller.input.command(live.SetSelection(at, at));
      controller.input.command(const live.InsertText('$marker\n\n'));
      await t.pumpAndSettle();
      expect(session.text, pair);
      expect(all, findsNWidgets(2));
      expect(
        find.descendant(of: all.first, matching: surfaces, skipOffstage: false),
        findsNothing,
      );
      expect(
        t.element(
          find.descendant(
            of: all.last,
            matching: surfaces,
            skipOffstage: false,
          ),
        ),
        same(old),
      );
    },
  );
  testWidgets(
    'replace all on both sides preserves an untouched running instance',
    (t) async {
      const raw = 'old\n\n$marker\n\nold';
      await open(t, raw);
      final old = await start(t);
      final hits = await t.runAsync(() => controller.find.scan('old', from: 0));
      expect(hits?.matches.length, 2);
      controller.find.replaceAll('new');
      await t.pumpAndSettle();
      expect(session.text, 'new\n\n$marker\n\nnew');
      expect(
        old.mounted,
        isTrue,
        reason: 'An unrelated replacement disposed the active page',
      );
      expect(t.element(surfaces), same(old));
    },
  );
  testWidgets('two standalone reference lines agree with file inspection', (
    t,
  ) async {
    const raw = '# Title\n$marker\n![[other.html]]\n\nend';
    await open(t, raw);
    final inspected = await t.runAsync(
      () => refs.markdownReferences('flow.md', raw),
    );
    expect(inspected?.length, 2);
    expect(all, findsNWidgets(2));
    expect(session.text, raw);
    expect(session.dirty, isFalse);
  });
  testWidgets('text after a raw HTML element remains visible', (t) async {
    const raw = 'start\n\n<div>Notice</div>Following text\n\nend';
    await open(t, raw);
    expect(find.byType(InlineHtmlFragment), findsOneWidget);
    expect(find.textContaining('Notice'), findsWidgets);
    expect(session.text, raw);
    expect(find.textContaining('Following text'), findsWidgets);
  });
  testWidgets(
    'normal link, inline code, and text fence stay inert with project enabled',
    (t) async {
      const raw =
          '[doc](seat.html)\n\n`$marker`\n\n```text\n$marker\n```\n\nend';
      await open(t, raw);
      expect(all, findsNothing);
      expect(surfaces, findsNothing);
      expect(session.text, raw);
      expect(session.dirty, isFalse);
    },
  );
}
