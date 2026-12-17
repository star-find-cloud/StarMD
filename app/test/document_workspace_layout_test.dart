import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets('resizing an open outline does not affect Back or AI history', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final outline = find.byKey(const ValueKey('document-outline'));
    final outlineButton = find.byTooltip('Document outline');
    final editor = find.byType(LiveDocumentEditor);
    final surface = find.byType(live.FlarkEditorWidget);
    final home = find
        .descendant(of: find.byType(Home), matching: find.byType(Scaffold))
        .first;
    ScaffoldState scaffold() => tester.state<ScaffoldState>(home);

    Future<void> resize(double width) async {
      await tester.binding.setSurfaceSize(Size(width, 760));
      await tester.pumpAndSettle();
    }

    Future<void> tapAndWait(Finder finder) async {
      await tester.runAsync(() async {
        await tester.tap(finder);
        await Future<void>.delayed(const Duration(milliseconds: 350));
      });
      await tester.pumpAndSettle();
    }

    await resize(859);
    await tester.runAsync(() async {
      await fixture.store.import(
        'note.md',
        utf8.encode('# Heading\\n\\nDraft'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Home(store: fixture.store, onLocale: (_) {}),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 350));
    });
    await tester.pumpAndSettle();
    await tapAndWait(find.text('note.md').hitTestable());
    final editorState = tester.state<live.FlarkEditorWidgetState>(surface);

    for (var pass = 0; pass < 2; pass++) {
      await tester.tap(outlineButton);
      await tester.pumpAndSettle();
      expect(outline.hitTestable(), findsOneWidget);
      await resize(860);
      expect(outline, findsNothing);
      expect(scaffold().isDrawerOpen, isFalse);
      expect(
        tester.state<live.FlarkEditorWidgetState>(surface),
        same(editorState),
      );
      await resize(859);
      expect(outline, findsNothing);
    }

    // Narrow Back only closes the outline. After widening, one Back exits
    // the document as before instead of getting trapped in stale drawer state.
    await tester.tap(outlineButton);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(outline, findsNothing);
    expect(editor, findsOneWidget);
    await tester.tap(outlineButton);
    await tester.pumpAndSettle();
    await resize(860);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(editor, findsNothing);
    expect(find.text('note.md').hitTestable(), findsOneWidget);

    await tapAndWait(find.text('note.md').hitTestable());
    await tester.tap(outlineButton);
    await tester.pumpAndSettle();
    expect(outline, findsOneWidget);
    await resize(859);
    expect(outline, findsNothing);
    await tester.tap(outlineButton);
    await tester.pumpAndSettle();
    expect(outline, findsOneWidget);
    await resize(860);
    expect(outline, findsOneWidget); // The inline pin survives the drawer.
    await tapAndWait(find.byTooltip('Back'));
    expect(editor, findsNothing);

    await tapAndWait(find.text('AI').hitTestable());
    expect(scaffold().isDrawerOpen, isFalse);
    final history = find.byTooltip('Conversation history');
    expect(history.hitTestable(), findsOneWidget);
    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(scaffold().isDrawerOpen, isTrue);
    await tester.tap(find.byType(CloseButton).hitTestable());
    await tester.pumpAndSettle();
    expect(scaffold().isDrawerOpen, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    final desktop = platform == TargetPlatform.windows;
    testWidgets('document panes and edit state survive resizing on $platform', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const original = '# Heading\r\n\r\nDraft';
      final file = File('${fixture.store.root.path}/note.md');
      final editor = find.byType(LiveDocumentEditor);
      final surface = find.byType(live.FlarkEditorWidget);
      final outline = find.byKey(const ValueKey('document-outline'));
      final list = find.byKey(const PageStorageKey(('document-list', 'local')));
      final title = find.byTooltip('Document outline');
      Future<void> resize(double width) async {
        await tester.binding.setSurfaceSize(Size(width, 760));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      Future<void> until(bool Function() condition) async {
        for (var step = 0; step < 200; step++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 30));
          final error = find.byType(SnackBar);
          if (error.evaluate().isNotEmpty) {
            final content = tester.widget<SnackBar>(error.first).content;
            fail('Workspace action failed: ${(content as Text).data}');
          }
          // Real file I/O can outlast the visible state change (e.g. the
          // session becomes clean before the previous version is pruned).
          // Let the I/O complete between frames instead of fast-forwarding a
          // progress indicator with pumpAndSettle.
          if (condition() && !tester.binding.hasScheduledFrame) return;
        }
        fail('Document workspace did not settle');
      }

      await resize(1440);
      await tester.runAsync(() async {
        await fixture.store.import('note.md', utf8.encode(original));
        await fixture.store.import('other.md', utf8.encode('Second document'));
        // Existing workspaces start in manual-save mode.
        await WorkspaceManager(fixture.store).load();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Home(store: fixture.store, onLocale: (_) {}),
          ),
        );
      });
      await until(
        () => find.text('note.md').hitTestable().evaluate().isNotEmpty,
      );
      if (desktop) {
        expect(tester.getSize(list).width, lessThan(318));
      } else {
        expect(tester.getSize(list).width, 820);
      }
      await tester.runAsync(() => tester.tap(find.text('note.md')));
      await until(() => editor.evaluate().isNotEmpty);

      final originalState = tester.state<live.FlarkEditorWidgetState>(surface);
      final controller = tester.widget<LiveDocumentEditor>(editor).controller;
      final focus = tester.widget<live.FlarkEditorWidget>(surface).focusNode!;
      if (desktop) {
        expect(tester.getSize(editor).width, greaterThan(740));
        expect(
          tester.getRect(editor).left,
          greaterThan(tester.getRect(list).right),
        );
        expect(find.byType(Drawer), findsNothing);
      } else {
        expect(tester.getSize(editor).width, 828);
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsOneWidget);
      }
      expect(outline, findsOneWidget);
      if (!desktop) {
        await tester.tap(find.byTooltip('Close outline'));
        await tester.pumpAndSettle();
      }

      focus.requestFocus();
      await tester.pump();
      await tester.runAsync(() async {
        final start = controller.engine.source.indexOf('Draft');
        controller.input.command(live.SetSelection(start, start + 5));
        controller.input.command(const live.InsertText('Unsaved 中文🙂'));
        controller.input.command(live.SetSelection(start, start + 7));
      });
      await tester.pump();
      final selection = controller.engine.selection;
      final session = controller.source.session;
      final revision = session.revision;
      expect(session.text, '# Heading\r\n\r\nUnsaved 中文🙂');
      expect(session.dirty, isTrue);

      for (final width in [1200.0, 1199.0, 860.0, 859.0, 360.0, 1440.0]) {
        await resize(width);
        final cap = desktop || width < 860 ? width : 860;
        final inlineOutline = desktop && width >= 1200;
        expect(outline, inlineOutline ? findsOneWidget : findsNothing);
        if (desktop && width >= 860) {
          expect(list, findsOneWidget);
          expect(
            tester.getRect(editor).left,
            greaterThan(tester.getRect(list).right),
          );
        } else {
          expect(tester.getSize(editor).width, cap - 32);
        }
        expect(
          tester.state<live.FlarkEditorWidgetState>(surface),
          same(originalState),
        );
        expect(
          tester.widget<LiveDocumentEditor>(editor).controller,
          same(controller),
        );
        expect(focus.hasFocus, isTrue);
        expect(controller.engine.selection, selection);
        expect(session.revision, revision);
        expect(session.dirty, isTrue);
      }
      expect(await tester.runAsync(file.readAsString), original);
      await tester.runAsync(
        () => tester.tap(find.widgetWithText(FilledButton, 'Save')),
      );
      await until(() => !session.dirty);
      expect(await tester.runAsync(file.readAsString), session.text);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('other.md').hitTestable(), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('other.md')));
      await until(() => editor.evaluate().isNotEmpty);
      expect(
        tester.widget<LiveDocumentEditor>(editor).controller.source.text,
        'Second document',
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
