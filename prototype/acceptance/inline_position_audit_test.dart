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

  for (final ime in [false, true]) {
    testWidgets(
      'undo and redo above a running reference retain its page, composing=$ime',
      (t) async {
        const raw = '正文\n\n$marker\n\n末尾';
        await open(t, raw);
        final page = await start(t);
        final input = controller.input;
        input.command(const live.SetSelection(0, 0));
        if (ime) {
          final v = input.value;
          input.receive(
            v
                .replaced(v.selection, 'ni')
                .copyWith(composing: const TextRange(start: 0, end: 2)),
          );
          await t.pumpAndSettle();
          final c = input.value;
          expect(c.composing, const TextRange(start: 0, end: 2));
          input.receive(
            c.replaced(c.composing, '你').copyWith(composing: TextRange.empty),
          );
        } else {
          input.command(const live.InsertText('你'));
        }
        await t.pumpAndSettle();
        expect(session.text, '你$raw');
        expect(t.element(surfaces), same(page));
        input.command(const live.Undo());
        await t.pumpAndSettle();
        expect(session.text, raw);
        expect(
          page.mounted,
          isTrue,
          reason: 'Undo of unrelated text removed the running page',
        );
        expect(t.element(surfaces), same(page));
        input.command(const live.Redo());
        await t.pumpAndSettle();
        expect(session.text, '你$raw');
        expect(t.element(surfaces), same(page));
      },
    );
  }

  testWidgets(
    'a standalone-looking line inside a multiline code span remains inert',
    (t) async {
      const raw = '示例 `begin\n$marker\nend` 结束';
      await open(t, raw);
      expect(session.text, raw);
      expect(surfaces, findsNothing);
      expect(
        all,
        findsNothing,
        reason: 'The reference is inside Markdown inline code',
      );
    },
  );
  testWidgets('an independent reference stays above the following body line', (
    t,
  ) async {
    const raw = '前文\n$marker\n后文';
    await open(t, raw);
    expect(all, findsOneWidget);
    final dynamic surface = t.allRenderObjects.firstWhere(
      (o) => o.runtimeType.toString() == 'RenderFlarkSurface',
    );
    double top(int offset) {
      final Rect rect = surface.caretRectAt(offset);
      final Offset global = surface.localToGlobal(rect.topLeft);
      return global.dy;
    }

    final bounds = t.getRect(all);
    final before = top(0);
    final after = top(raw.indexOf('后文'));
    expect(before, lessThan(after));
    expect(bounds.top, greaterThan(before));
    expect(
      bounds.bottom,
      lessThanOrEqualTo(after),
      reason: 'The card must precede the following body line',
    );
  });
}
