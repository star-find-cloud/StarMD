// Copy into app/build/offline-review/ and run flutter test --no-pub.
import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show FlarkSurface, RenderFlarkSurface;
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
      await File('${fixture.store.root.path}/seat.html')
          .writeAsString('<p>Seats</p>');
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
        theme: ThemeData(platform: TargetPlatform.windows),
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

  RenderFlarkSurface editorSurface(WidgetTester t) =>
      t.renderObject<RenderFlarkSurface>(find.byType(FlarkSurface));

  for (final before in [false, true]) {
    for (final ime in [false, true]) {
      testWidgets(
        'keep the running page across first input outside a fence, before=$before IME=$ime',
        (t) async {
          const fence = '~~~dart\ncode\n~~~';
          final raw = before ? '$fence\n\n$marker' : '$marker\n\n$fence';
          await open(t, raw);
          final page = await start(t);
          final i = controller.input;
          expect(i.placeAtFenceBoundary(before: before), isTrue);
          await t.pumpAndSettle();
          expect(i.fenceBoundaryBefore, before);
          final v = i.value;
          final at = v.selection.start;
          if (ime) {
            i.receive(
              v
                  .replaced(v.selection, 'ni')
                  .copyWith(
                    composing: TextRange(start: at, end: at + 2),
                  ),
            );
            await t.pumpAndSettle();
            final c = i.value;
            expect(c.composing.isCollapsed, isFalse);
            i.receive(
              c.replaced(c.composing, '你').copyWith(composing: TextRange.empty),
            );
          } else {
            i.receive(v.replaced(v.selection, '你'));
          }
          await t.pumpAndSettle();
          final edited = before ? '你\n$raw' : '$raw\n你';
          expect(session.text, edited);
          expect(t.element(surfaces), same(page));
          i.command(const live.Undo());
          await t.pumpAndSettle();
          expect(session.text, raw);
          expect(
            page.mounted,
            isTrue,
            reason: 'Undo cleared an unrelated page',
          );
          expect(t.element(surfaces), same(page));
          i.command(const live.Redo());
          await t.pumpAndSettle();
          expect(session.text, edited);
          expect(t.element(surfaces), same(page));
        },
      );
    }
  }
  testWidgets('move the caret to finish a composition, type and undo twice', (
    t,
  ) async {
    const raw = '前文\n\n$marker';
    await open(t, raw);
    final page = await start(t);
    final i = controller.input;
    i.command(const live.SetSelection(0, 0));
    final v = i.value;
    i.receive(
      v
          .replaced(v.selection, 'ni')
          .copyWith(composing: const TextRange(start: 0, end: 2)),
    );
    await t.pumpAndSettle();
    i.command(const live.SetSelection(4, 4));
    await t.pumpAndSettle();
    expect(i.composing, isFalse);
    expect(session.text, 'ni$raw');
    final w = i.value;
    i.receive(w.replaced(w.selection, 'x'));
    await t.pumpAndSettle();
    expect(session.text, 'ni前文x\n\n$marker');
    i.command(const live.Undo());
    await t.pumpAndSettle();
    expect(session.text, 'ni$raw');
    expect(t.element(surfaces), same(page));
    i.command(const live.Undo());
    await t.pumpAndSettle();
    expect(session.text, raw);
    expect(
      page.mounted,
      isTrue,
      reason: 'Undo of an implicitly committed composition removed a page',
    );
  });

  for (final suffix in ['后文', '**后文**', '[后文](other.md)', '`后文`']) {
    testWidgets('the Home key stays below the card before $suffix', (t) async {
      final raw = '$marker\n$suffix';
      await open(t, raw);
      final surface = editorSurface(t);
      final mid = raw.indexOf('后文') + 1;
      controller.input.command(live.SetSelection(mid, mid));
      await t.pumpAndSettle();
      surface.lineEdge(false);
      await t.pumpAndSettle();
      final target = controller.engine.selection.extent;
      final Rect caret = surface.caretRectAt(target);
      final Offset pos = surface.localToGlobal(caret.topLeft);
      final bottom = t.getRect(all).bottom;
      expect(target, greaterThanOrEqualTo(marker.length + 1));
      expect(
        pos.dy,
        greaterThanOrEqualTo(bottom),
        reason: 'Home offset $target at $pos, card bottom $bottom',
      );
    });
  }
  for (final (name, raw) in [
    ('destination', '[示例](\n$marker\n)'),
    ('title', '[示例](page.md "\n$marker\n")'),
  ]) {
    testWidgets(
      'a multiline Markdown link $name does not create an HTML card',
      (t) async {
        await open(t, raw);
        expect(t.takeException(), isNull);
        expect(all, findsNothing);
        expect(session.text, raw);
      },
    );
  }
  testWidgets('replacing a reference and waiting one frame before Home', (
    t,
  ) async {
    const raw = '$marker\n后文';
    await open(t, raw);
    final surface = editorSurface(t);
    controller.input.command(live.SetSelection(0, raw.length));
    controller.input.command(const live.InsertText('X'));
    await t.pumpAndSettle();
    surface.lineEdge(false);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(controller.engine.source, 'X');
    expect(all, findsNothing);
  });
  testWidgets('a single frame may include replacement and Home', (t) async {
    const raw = '$marker\n后文';
    await open(t, raw);
    final surface = editorSurface(t);
    controller.input.command(live.SetSelection(0, raw.length));
    controller.input.command(const live.InsertText('X'));
    expect(controller.engine.source, 'X');
    surface.lineEdge(false);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(all, findsNothing);
  });
}
