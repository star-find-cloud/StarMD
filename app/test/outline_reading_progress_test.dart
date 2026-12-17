import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  for (final windows in [true, false]) {
    testWidgets(
      windows
          ? 'Windows outline follows the reading viewport and the actual end'
          : 'Android outline keeps its navigation-only behavior',
      (tester) async {
        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(Size(windows ? 1440 : 390, 740));

        final editor = find.byType(LiveDocumentEditor);
        final outline = find.byKey(const ValueKey('document-outline'));
        final file = find.byKey(const ValueKey('document:sections.md'));
        final short = find.byKey(const ValueKey('document:plain.md'));

        Future<void> until(bool Function() predicate) async {
          const tick = Duration(milliseconds: 30);
          for (var i = 0; i < 200; i++) {
            await tester.runAsync(() => Future<void>.delayed(tick));
            await tester.pump(tick);
            if (predicate() && !tester.binding.hasScheduledFrame) return;
          }
          fail('The document and its outline did not settle');
        }

        String group(String name) =>
            List.generate(26, (i) => '$name paragraph $i.').join('\n\n');
        final raw =
            '# Opening\n\n'
            '${group('Opening')}\n\n'
            '## Middle\n\n'
            '${group('Middle')}\n\n'
            '## Closing\n\n'
            'Short last section.';
        await tester.runAsync(() async {
          final store = fixture.store;
          await store.import('sections.md', utf8.encode(raw));
          await store.import('plain.md', utf8.encode('No heading.'));
          await WorkspaceManager(store).load();
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                platform: windows
                    ? TargetPlatform.windows
                    : TargetPlatform.android,
              ),
              home: Home(store: store, onLocale: (_) {}),
            ),
          );
        });
        await until(() => file.hitTestable().evaluate().isNotEmpty);
        await tester.runAsync(() => tester.tap(file.hitTestable()));
        await until(() => editor.evaluate().isNotEmpty);

        if (!windows) {
          await tester.tap(find.byTooltip('Document outline'));
          await tester.pumpAndSettle();
        }
        expect(outline, findsOneWidget);
        Finder tiles() =>
            find.descendant(of: outline, matching: find.byType(ListTile));
        List<String?> highlighted() => [
          for (final tile in tester.widgetList<ListTile>(tiles()))
            if (tile.selected) (tile.title as Text?)?.data,
        ];
        if (!windows) {
          expect(highlighted(), isEmpty);
          await tester.tap(find.text('Middle'));
          await tester.pumpAndSettle();
          expect(outline, findsNothing);
          await tester.tap(find.byTooltip('Document outline'));
          await tester.pumpAndSettle();
          expect(highlighted(), isEmpty);
          await tester.pumpWidget(const SizedBox());
          return;
        }

        final document = tester.widget<LiveDocumentEditor>(editor).controller;
        final surface = tester.state<live.FlarkEditorWidgetState>(
          find.byType(live.FlarkEditorWidget),
        );
        final position = tester
            .state<ScrollableState>(
              find.descendant(of: editor, matching: find.byType(Scrollable)),
            )
            .position;
        final filePane = find.byKey(const ValueKey('desktop-workspace-files'));
        document.input.command(const live.SetSelection(2, 5));
        await tester.pumpAndSettle();
        final selection = document.engine.selection;
        final filePaneWidget = tester.widget(filePane);
        expect(highlighted(), ['Opening']);

        final middle = raw.indexOf('Middle\n');
        surface.revealSource(middle, viewportY: 55);
        await tester.pumpAndSettle();
        expect(highlighted(), ['Opening']);
        surface.revealSource(middle, viewportY: 41);
        await tester.pumpAndSettle();
        expect(highlighted(), ['Middle']);
        expect(tester.widget(filePane), same(filePaneWidget));
        expect(document.engine.selection, selection);

        position.jumpTo(position.maxScrollExtent - 40);
        await tester.pumpAndSettle();
        expect(highlighted(), ['Middle']);
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(position.extentAfter, lessThanOrEqualTo(1));
        expect(highlighted(), ['Closing']);
        expect(document.engine.selection, selection);

        await tester.tap(find.text('Opening'));
        await tester.pumpAndSettle();
        expect(highlighted(), ['Opening']);
        expect(document.engine.selection, selection);

        await tester.runAsync(() => tester.tap(short.hitTestable()));
        await until(
          () =>
              tester
                  .widget<LiveDocumentEditor>(editor)
                  .controller
                  .source
                  .session
                  .path ==
              'plain.md',
        );
        expect(
          find.descendant(of: outline, matching: find.text('No heading.')),
          findsOneWidget,
        );
        expect(highlighted(), isEmpty);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
