import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets('Windows restores each document reading position independently', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1440, 740));

    final editor = find.byType(LiveDocumentEditor);
    final scrollable = find.descendant(
      of: editor,
      matching: find.byType(Scrollable),
    );
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollable).position;

    Future<void> until(bool Function() condition, String description) async {
      const tick = Duration(milliseconds: 30);
      for (var step = 0; step < 200; step++) {
        await tester.runAsync(() => Future<void>.delayed(tick));
        await tester.pump(tick);
        if (condition() && !tester.binding.hasScheduledFrame) return;
      }
      fail('Timed out waiting for $description');
    }

    String content(String name) => [
      '# $name',
      if (name == 'A') '[Go to chapter](b.md#chapter-b)',
      for (var i = 0; i < 90; i++)
        if (i == 60) '## Chapter $name' else 'Paragraph $name $i',
    ].join('\n\n');
    await tester.runAsync(() async {
      await fixture.store.import('a.md', utf8.encode(content('A')));
      await fixture.store.import('b.md', utf8.encode(content('B')));
      await WorkspaceManager(fixture.store).load();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Home(store: fixture.store, onLocale: (_) {}),
        ),
      );
    });

    Finder file(String path) => find.byKey(ValueKey('document:$path'));
    await until(
      () => file('a.md').hitTestable().evaluate().isNotEmpty,
      'the file list',
    );

    Future<void> open(String path) async {
      await tester.runAsync(() => tester.tap(file(path).hitTestable()));
      await until(
        () =>
            editor.evaluate().isNotEmpty &&
            tester
                    .widget<LiveDocumentEditor>(editor)
                    .controller
                    .source
                    .session
                    .path ==
                path,
        '$path to open',
      );
    }

    await open('a.md');
    final a = tester.widget<LiveDocumentEditor>(editor).controller;
    position().jumpTo(700);
    await tester.pumpAndSettle();
    final aPixels = position().pixels;
    final aSelection = a.engine.selection;
    expect(aPixels, greaterThan(600));

    await open('b.md');
    expect(position().pixels, 0);
    final b = tester.widget<LiveDocumentEditor>(editor).controller;
    b.input.command(const live.SetSelection(2, 3));
    await tester.pumpAndSettle();
    position().jumpTo(1200);
    await tester.pumpAndSettle();
    final bPixels = position().pixels;
    final bSelection = b.engine.selection;

    await open('a.md');
    expect(position().pixels, closeTo(aPixels, 1));
    expect(a.engine.selection, aSelection);

    // A relative link explicitly targeting a heading takes precedence over
    // the inactive document's remembered scroll position.
    await tester.runAsync(
      () async => tester.widget<LiveDocumentEditor>(editor).onOpenLink!(
        'b.md#chapter-b',
      ),
    );
    await until(
      () =>
          editor.evaluate().isNotEmpty &&
          tester
                  .widget<LiveDocumentEditor>(editor)
                  .controller
                  .source
                  .session
                  .path ==
              'b.md',
      'the linked chapter',
    );
    expect(position().pixels, greaterThan(bPixels + 500));
    expect(b.engine.selection, bSelection);
    final linkedPixels = position().pixels;

    await open('a.md');
    expect(position().pixels, closeTo(aPixels, 1));
    await open('b.md');
    expect(position().pixels, closeTo(linkedPixels, 1));
    expect(b.engine.selection, bSelection);
    await tester.pumpWidget(const SizedBox());
  });
}
