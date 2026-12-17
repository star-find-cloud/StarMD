import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/document_review_dialog.dart';
import 'package:starmd/ui/prototype_widgets.dart';

import 'support/isolated_workspace.dart';

void main() {
  final desktop = find.byKey(const ValueKey('document-review-desktop'));
  final strings = Strings(false);
  final editingTitle = find.text(strings.get('editingVersion'));
  final diskTitle = find.text(strings.get('diskVersion'));

  Future<void> resize(WidgetTester tester, double width) async {
    await tester.binding.setSurfaceSize(Size(width, 820));
    await tester.pumpAndSettle();
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('disk review adapts and Escape cancels on $platform', (
      tester,
    ) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final text = List.generate(120, (i) => 'Editing line $i').join('\n');
      final disk = List.generate(120, (i) => 'Saved line $i').join('\n');
      var responded = false;
      DocumentReviewChoice? choice;
      await resize(tester, 1440);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: platform,
            brightness: platform == TargetPlatform.windows
                ? Brightness.dark
                : Brightness.light,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  choice = await showPanelDialog<DocumentReviewChoice>(
                    context: context,
                    builder: (_) => DocumentReviewDialog(
                      path: 'notes/example.md',
                      editing: text,
                      disk: disk,
                      stale: false,
                    ),
                  );
                  responded = true;
                },
                child: const Text('Open review'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open review'));
      await tester.pumpAndSettle();

      final modal = find.byType(AlertDialog);
      final surface = find
          .descendant(of: modal, matching: find.byType(Material))
          .first;
      if (platform == TargetPlatform.windows) {
        expect(desktop, findsOneWidget);
        expect(
          Theme.of(tester.element(editingTitle)).brightness,
          Brightness.light,
        );
        expect(tester.getSize(surface).width, greaterThan(1200));
        expect(
          tester.getTopLeft(editingTitle).dy,
          tester.getTopLeft(diskTitle).dy,
        );
        expect(
          tester.getTopLeft(editingTitle).dx,
          lessThan(tester.getTopLeft(diskTitle).dx),
        );
        final versions = find.descendant(
          of: modal,
          matching: find.byType(SingleChildScrollView),
        );
        expect(versions, findsNWidgets(2));
        ScrollPosition scrollPosition(int index) => tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: versions.at(index),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        await tester.drag(versions.first, const Offset(0, -270));
        await tester.pumpAndSettle();
        expect(scrollPosition(0).pixels, greaterThan(0));
        expect(scrollPosition(1).pixels, 0);
      } else {
        expect(desktop, findsNothing);
        expect(tester.getSize(surface).width, lessThan(1000));
      }

      await resize(tester, 640);
      expect(desktop, findsNothing);
      expect(
        tester.getTopLeft(editingTitle).dy,
        lessThan(tester.getTopLeft(diskTitle).dy),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(modal, findsNothing);
      expect(responded, isTrue);
      expect(choice, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('wide review rechecks disk when a reviewed version expires', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const path = 'note.md';
    final file = File('${fixture.store.root.path}/$path');
    const baseline = 'baseline\r\n';
    const first = 'first external\r\n';
    const second = 'latest external\r\n';
    final editor = find.byType(LiveDocumentEditor);
    final useDisk = find.widgetWithText(TextButton, strings.get('useDisk'));
    final confirm = find.text(strings.get('confirm'));

    Future<void> until(Finder finder) async {
      for (var i = 0; i < 150; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 30));
        if (finder.hitTestable().evaluate().isNotEmpty) {
          await tester.pump(const Duration(milliseconds: 250));
          return;
        }
      }
      fail('Missing review step: $finder');
    }

    Future<void> click(Finder finder) async {
      await until(finder);
      await tester.runAsync(() => tester.tap(finder.hitTestable()));
      await tester.pump();
    }

    await resize(tester, 1440);
    await tester.runAsync(() async {
      await WorkspaceManager(fixture.store).load();
      await file.writeAsString(baseline);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Home(store: fixture.store, onLocale: (_) {}),
        ),
      );
    });
    await click(find.text(path));
    await until(editor);
    final source = tester.widget<LiveDocumentEditor>(editor).controller.source;
    await tester.runAsync(() async {
      source.text = 'local draft\n';
      await file.writeAsString(first);
    });
    await click(find.text(strings.get('compareDisk')));
    await until(desktop);
    expect(find.text(first), findsOneWidget);
    await click(useDisk);
    await until(confirm);
    // The selected snapshot is no longer the exact bytes at this path.
    await tester.runAsync(() => file.writeAsString(second));
    await click(confirm);
    await until(desktop);
    expect(find.text(second), findsOneWidget);
    expect(source.session.text, 'local draft\r\n');
    expect(source.session.dirty, isTrue);
    expect(await tester.runAsync(file.readAsString), second);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(desktop, findsNothing);
    expect(
      tester.widget<LiveDocumentEditor>(editor).controller.source,
      same(source),
    );
    expect(source.session.dirty, isTrue);
    expect(await tester.runAsync(file.readAsString), second);
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
