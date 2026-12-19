import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show DebugSemanticsDumpOrder, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flark_flutter/src/surface.dart'
    show FlarkSurface, RenderFlarkSurface;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/inline_html_block.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/ui/offline_html_viewport.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets(
    'official light and dark themes keep the HTML more menu visible',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1260, 840);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final workspace = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(workspace.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('starmd/offline-html'),
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('starmd/offline-html'),
          null,
        ),
      );
      await tester.runAsync(() async {
        final root = workspace.store.root.path;
        await File('$root/note.md').writeAsString('![[demo.html]]');
        await File('$root/demo.html').writeAsString('<p>Local HTML</p>');
        await tester.pumpWidget(StarMdApp(store: workspace.store));
      });
      final note = find.byKey(const ValueKey('document:note.md'));
      await waitFor(tester, note.hitTestable());
      await tester.runAsync(() => tester.tap(note.hitTestable()));
      final popup = find.descendant(
        of: find.byType(InlineHtmlReference),
        matching: find.byType(PopupMenuButton<bool>),
      );
      await waitFor(tester, popup.hitTestable());

      void checkContrast(bool dark) {
        final icon = find
            .descendant(of: popup, matching: find.byType(Icon))
            .first;
        final element = tester.element(icon);
        final theme = Theme.of(element);
        expect(theme.brightness, dark ? Brightness.dark : Brightness.light);
        final ink =
            tester.widget<Icon>(icon).color ?? IconTheme.of(element).color!;
        final bg =
            theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow;
        final values = [ink.computeLuminance(), bg.computeLuminance()]..sort();
        expect(
          (values.last + .05) / (values.first + .05),
          greaterThanOrEqualTo(3),
        );
      }

      Future<void> bothThemes() async {
        for (final dark in [false, true]) {
          tester.widget<Home>(find.byType(Home)).onDark!(dark);
          await tester.pumpAndSettle();
          checkContrast(dark);
        }
      }

      await bothThemes();
      await tester.runAsync(
        () => tester.tap(find.text('Review local dependencies')),
      );
      await waitFor(tester, find.text('Run offline'));
      await bothThemes();
      await tester.runAsync(() => tester.tap(find.text('Run offline')));
      await waitFor(tester, find.text('Run just once'));
      await tester.runAsync(() => tester.tap(find.text('Run just once')));
      final page = find.byType(OfflineHtmlSurface, skipOffstage: false);
      await waitFor(tester, page);
      final runtime = tester.state(page);
      await bothThemes();
      await tester.tap(popup);
      await tester.pumpAndSettle();
      expect(find.text('Replace'), findsOneWidget);
      expect(find.text('Remove reference'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.state(page), same(runtime));
      expect(find.text('Remove reference'), findsNothing);
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await workspace.store.queue.run(() async {});
      });
    },
  );

  testWidgets('expansion keeps each browser, reading position and selection', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 840);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    await tester.runAsync(() async {
      await File('${fixture.store.root.path}/counter.html').writeAsString(
        '<meta name="viewport" content="width=960"><p>Ticket counter</p>',
      );
    });
    const marker = '![[counter.html]]';
    const raw = 'Before\n\n$marker\n\nBetween\n\n$marker\n\nAfter';
    final session = DocumentSession('note.md', raw, utf8.encode(raw), false);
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
        theme: ThemeData(platform: TargetPlatform.android),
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
    final browsers = find.byType(OfflineHtmlSurface);
    Future<void> runReference(int count) async {
      await tester.tap(find.text('Review local dependencies').first);
      await waitFor(tester, find.text('Run offline'));
      await tester.tap(find.text('Run offline'));
      await waitFor(tester, find.text('Run just once'));
      await tester.tap(find.text('Run just once'));
      for (var i = 0; i < 100 && browsers.evaluate().length < count; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(browsers, findsNWidgets(count));
    }

    await runReference(1);
    final first = tester.element(browsers);
    final firstState = tester.state(browsers);
    final inlineClip = (first.widget as OfflineHtmlSurface).globalClip;
    final back = find.text('Back to document');
    await tester.tap(find.byTooltip('Expand preview'));
    await tester.pumpAndSettle();
    expect(tester.state(browsers), same(firstState));
    expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 0);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(tester.state(browsers), same(firstState));
    expect((first.widget as OfflineHtmlSurface).globalClip, inlineClip);

    // Simulate the Android native view's measured desktop layout.
    (first.widget as OfflineHtmlSurface).onDesktopViewport!(
      const OfflineHtmlViewport(960, 480),
    );
    await tester.pumpAndSettle();
    // A CSS minimum in vw grows with a fitted native view. Its second
    // measurement cannot resize the same run again.
    (first.widget as OfflineHtmlSurface).onDesktopViewport!(
      const OfflineHtmlViewport(1056, 528),
    );
    await tester.pumpAndSettle();
    expect((first.widget as OfflineHtmlSurface).desktopViewport?.width, 960);
    expect((first.widget as OfflineHtmlSurface).desktopViewport?.height, 480);
    final landscape = find.text('Landscape');
    Focus.of(tester.element(landscape)).requestFocus();
    await tester.pumpAndSettle();
    await _checkKeyboardExpansion(tester, landscape);
    expect(tester.state(browsers), same(firstState));
    await runReference(2);
    expect(browsers, findsNWidgets(2));
    final second = tester.element(browsers.last);
    (second.widget as OfflineHtmlSurface).onDesktopViewport!(
      const OfflineHtmlViewport(800, 360),
    );
    await tester.pumpAndSettle();
    final editor = tester.state<live.FlarkEditorWidgetState>(
      find.byType(live.FlarkEditorWidget),
    );
    final editorFocus = tester
        .widget<live.FlarkEditorWidget>(find.byType(live.FlarkEditorWidget))
        .focusNode!;
    editorFocus.requestFocus();
    controller.input.command(const live.SetSelection(0, 4));
    await tester.pumpAndSettle();
    expect(editorFocus.hasPrimaryFocus, isTrue);
    final selection = controller.engine.selection;
    final revision = controller.engine.revision;
    final positions = editor.hostBlockGeometry!.blocks;
    expect(positions, hasLength(2));
    expect(positions.values.first.height, lessThan(400));

    await tester.tap(find.text('Landscape').first);
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 1);
    expect((first.widget as OfflineHtmlSurface).globalClip, isNull);
    expect((second.widget as OfflineHtmlSurface).visible, isFalse);
    expect(editorFocus.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(session.text, raw);
    expect(controller.engine.revision, revision);
    expect(editor.hostBlockGeometry!.blocks, positions);
    expect(controller.engine.selection, selection);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    expect(tester.element(browsers.first), same(first));
    expect(tester.element(browsers.last), same(second));
    expect((second.widget as OfflineHtmlSurface).visible, isTrue);
    expect(editorFocus.hasPrimaryFocus, isTrue);
    expect(editor.hostBlockGeometry!.blocks, positions);

    tester.view.physicalSize = const Size(840, 390);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Landscape').first);
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 0);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(first.mounted, isTrue);
    expect(second.mounted, isTrue);
    expect(controller.engine.selection, selection);
    expect(controller.engine.revision, revision);
    expect(session.text, raw);
    expect(session.dirty, isFalse);
  });

  const marker = '![[../samples/counter.html]]';
  final editor = find.byType(live.FlarkEditorWidget);
  final offline = find.byType(OfflineHtmlSurface, skipOffstage: false);

  Future<void> tapWhenReady(WidgetTester tester, Finder target) async {
    await waitFor(tester, target.hitTestable());
    await tester.runAsync(() => tester.tap(target.hitTestable()));
    await tester.pump();
  }

  Future<live.FlarkEditorWidgetState> openPreview(
    WidgetTester tester,
    String raw, {
    required TargetPlatform platform,
    double width = 1260,
  }) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1260, 800));
    await tester.runAsync(() async {
      final root = fixture.store.root.path;
      await WorkspaceManager(fixture.store).load();
      await Directory('$root/notes').create();
      await Directory('$root/samples').create();
      await File('$root/notes/preview.md').writeAsString(raw);
      await File('$root/samples/counter.html').writeAsString('<p>Counter</p>');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Home(store: fixture.store, onLocale: (_) {}),
        ),
      );
    });
    await tapWhenReady(tester, find.byKey(const ValueKey('directory:notes')));
    await tapWhenReady(
      tester,
      find.byKey(const ValueKey('document:notes/preview.md')),
    );
    await waitFor(tester, editor);
    await tester.binding.setSurfaceSize(Size(width, 800));
    await tester.pumpAndSettle();
    final surface = tester.state<live.FlarkEditorWidgetState>(editor);
    surface.revealSource(raw.indexOf(marker), viewportY: 55);
    await tester.pumpAndSettle();
    await tapWhenReady(tester, find.text('Review local dependencies'));
    await tapWhenReady(tester, find.text('Run offline'));
    await tapWhenReady(tester, find.text('Run just once'));
    await waitFor(tester, offline);
    await tester.pumpAndSettle();
    return surface;
  }

  testWidgets('Tab to an HTML preview, then reopen with Enter after Esc', (
    tester,
  ) async {
    await openPreview(
      tester,
      'Before\n\n$marker\n\nAfter',
      platform: TargetPlatform.windows,
    );
    final instance = tester.state(offline);
    final close = find.descendant(
      of: find.byType(InlineHtmlReference),
      matching: find.text('Close'),
    );
    Focus.of(tester.element(close)).requestFocus();
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(close)).hasPrimaryFocus, isTrue);
    final expand = find.byIcon(Icons.open_in_full);
    for (
      var i = 0;
      i < 3 && !Focus.of(tester.element(expand)).hasPrimaryFocus;
      i++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    await _checkKeyboardExpansion(tester, expand);
    expect(tester.state(offline), same(instance));
  });

  testWidgets('clipped HTML controls keep their names and keyboard focus', (
    tester,
  ) async {
    final raw = '${'Before\n\n' * 35}$marker\n\n${'After\n\n' * 45}';
    final surface = await openPreview(
      tester,
      raw,
      platform: TargetPlatform.windows,
    );
    final runtime = tester.state(offline);
    final card = find.byType(InlineHtmlReference);
    final buttons = {
      'Close': find.descendant(of: card, matching: find.text('Close')),
      'Expand preview': find.byIcon(Icons.open_in_full),
      'More': find.descendant(
        of: find.byType(PopupMenuButton<bool>),
        matching: find.byType(Icon),
      ),
    };
    final clip = surface.hostBlockGeometry!.clip;
    final start = tester.getTopLeft(card).dy - clip.top;
    final last = clip.height - InlineHtmlReference.toolbarHeight;
    for (final control in buttons.entries) {
      final button = control.value;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final message = find.text(control.key, findRichText: true);
      final before = message.evaluate().length;
      await mouse.addPointer(location: tester.getCenter(button));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(message, findsNWidgets(before + 1));
      _checkTraversal(tester);
      await mouse.removePointer();
      await tester.pumpAndSettle();

      final focus = Focus.of(tester.element(button));
      focus.requestFocus();
      await tester.pumpAndSettle();
      // Clip only one pixel at each edge and return to full visibility.
      for (final top in [-1.0, start, last + 1, start]) {
        surface.revealSource(raw.indexOf(marker), viewportY: 55 + top - start);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(card).dy - clip.top, closeTo(top, .01));
        for (final entry in buttons.entries) {
          expect(entry.value.hitTestable(), findsOneWidget);
          final data = tester.getSemantics(entry.value).getSemanticsData();
          expect(
            '${data.attributedLabel.string} ${data.tooltip}'.trim(),
            entry.key,
          );
        }
        expect(Focus.of(tester.element(button)), same(focus));
        expect(focus.hasPrimaryFocus, isTrue);
        expect(tester.state(offline), same(runtime));
      }
    }
  });

  for (final move in ['top', 'bottom', 'file tree', 'find sheet']) {
    testWidgets('HTML tooltip keeps a traversal parent at the $move', (
      tester,
    ) async {
      final raw = '${'Before\n\n' * 35}$marker\n\n${'After\n\n' * 45}';
      final surface = await openPreview(
        tester,
        raw,
        platform: TargetPlatform.windows,
        width: move == 'file tree' ? 620 : 1260,
      );
      final instance = tester.state(offline);
      final expand = find.byTooltip('Expand preview');
      expect(tester.getSemantics(expand).tooltip, 'Expand preview');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(expand));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final tip = find.text('Expand preview', findRichText: true);
      expect(tip, findsOneWidget);

      final card = find.byType(InlineHtmlReference);
      final clip = surface.hostBlockGeometry!.clip;
      final top = tester.getTopLeft(card).dy - clip.top;
      final target = move == 'top'
          ? 1 - InlineHtmlReference.toolbarHeight
          : clip.height - 1;
      if (move == 'top' || move == 'bottom') {
        // Keep exactly one pixel of the toolbar within the viewport.
        surface.revealSource(raw.indexOf(marker), viewportY: 55 + target - top);
      } else {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(
          move == 'file tree'
              ? LogicalKeyboardKey.keyP
              : LogicalKeyboardKey.keyF,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        if (move == 'find sheet') {
          await tester.binding.setSurfaceSize(const Size(610, 780));
        }
      }
      // pumpAndSettle alone misses the orphaned nodes during tooltip fade-out.
      for (var frame = 0; frame < 24; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        _checkTraversal(tester);
      }
      if (move == 'top' || move == 'bottom') {
        expect(tester.getTopLeft(card).dy - clip.top, closeTo(target, .01));
      } else {
        expect(tester.widget<OfflineHtmlSurface>(offline).visible, isFalse);
      }
      expect(tip, findsNothing);
      expect(tester.state(offline), same(instance));
      await mouse.removePointer();
      await tester.pumpAndSettle();
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('Home restores the layer below expanded HTML ($platform)', (
      tester,
    ) async {
      final android = platform == TargetPlatform.android;
      final raw =
          'Alpha beta\n\n'
          '${android ? List.filled(42, 'Reading paragraph').join('\n\n') : ''}\n\n'
          '$marker\n\nAfter';
      final surface = await openPreview(
        tester,
        raw,
        platform: platform,
        width: android ? 390 : 1260,
      );
      final owner = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      final instance = tester.state(offline);
      final focus = tester.widget<live.FlarkEditorWidget>(editor).focusNode!;
      focus.requestFocus();
      await tester.runAsync(() async {
        owner.controller.input.command(const live.SetSelection(0, 4));
      });
      await tester.pumpAndSettle();
      final selection = owner.controller.engine.selection;
      final back = find.text('Back to document');
      if (android) {
        surface.revealSource(raw.indexOf(marker), viewportY: 61);
        await tester.pumpAndSettle();
        final anchor = surface.viewportAnchor!;
        expect(anchor.offset, greaterThan(32));
        await tapWhenReady(tester, find.byTooltip('Expand preview'));
        await tapWhenReady(tester, back);
        await tester.pumpAndSettle();
        final restored = surface.viewportAnchor!;
        expect(restored.offset, anchor.offset);
        expect(restored.y, closeTo(anchor.y, 1));
        expect(focus.hasPrimaryFocus, isTrue);
      } else {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        final results = find.byKey(const ValueKey('document-find-results'));
        await waitFor(tester, results.hitTestable());
        final expand = find.byTooltip('Expand preview');
        final traversal = tester.semantics.simulatedAccessibilityTraversal;
        expect(traversal(), contains(tester.getSemantics(expand)));
        void checkModal() {
          final taps = traversal().where(
            (node) => node.getSemanticsData().hasAction(SemanticsAction.tap),
          );
          // Flutter may also expose the barrier's own dismiss action.
          expect(taps, contains(tester.getSemantics(back)));
          expect(
            taps.map((node) => node.label),
            everyElement('Back to document'),
          );
          expect(expand.hitTestable(), findsNothing);
        }

        await tapWhenReady(tester, expand);
        await tester.pumpAndSettle();
        checkModal();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(Focus.of(tester.element(back)).hasFocus, isTrue);
        await tester.binding.setSurfaceSize(const Size(617, 660));
        await tester.pumpAndSettle();
        checkModal();
        expect(tester.widget<OfflineHtmlSurface>(offline).visible, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(results.hitTestable(), findsOneWidget);
        expect(
          traversal().map((node) => node.label),
          isNot(contains('Back to document')),
        );
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'Document find results',
        );
        expect(tester.widget<OfflineHtmlSurface>(offline).visible, isFalse);
      }
      expect(back, findsNothing);
      expect(tester.state(offline), same(instance));
      expect(owner.controller.engine.selection, selection);
      expect(owner.controller.engine.source, raw);
    });
  }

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

    await tester.tap(find.byTooltip('Expand preview'));
    await tester.pumpAndSettle();
    covered.value = true;
    await tester.pumpAndSettle();
    expect((running.widget as OfflineHtmlSurface).visible, isTrue);
    final close = controller.dismissExpandedHtml;
    expect(close, isNotNull);
    expect(close!(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.dismissExpandedHtml, isNull);
    expect((running.widget as OfflineHtmlSurface).visible, isFalse);
    covered.value = false;
    await tester.pumpAndSettle();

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
    // Leave the browser partially visible while its toolbar scrolls away.
    // A fading tooltip must not outlive the semantics anchor for a frame.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: tester.getCenter(find.byTooltip('Expand preview')),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final tip = find.text('Expand preview', findRichText: true);
    expect(tip, findsOneWidget);
    editor.revealSource(raw.indexOf('Between'), viewportY: 340);
    await tester.pump();
    await tester.pump();
    expect(tip, findsNothing);
    expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
    await mouse.removePointer();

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
    await tester.tap(find.byTooltip('Expand preview'));
    await tester.pumpAndSettle();
    expect(find.text('Back to document'), findsOneWidget);
    controller.input.sourceMode(true);
    await tester.pumpAndSettle();
    expect(controller.dismissExpandedHtml, isNull);
    expect(find.text('Back to document'), findsNothing);
    expect(find.byType(OfflineHtmlSurface, skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(running.mounted, false);
  });

  testWidgets(
    'in-paragraph cards preserve text positions, IME cancel and language menu',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1110, 1500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final browser = WorkspaceBrowser(fixture.store);
      addTearDown(browser.dispose);
      await tester.runAsync(() async {
        await File('${fixture.store.root.path}/seat.html')
            .writeAsString('<p>Seats</p>');
      });
      const marker = '![[seat.html]]';
      const raw =
          '```dart\nint x = 1;\n```\n\n前文\n$marker\n$marker\n后文\n[详情](other.md)';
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
          theme: ThemeData(platform: TargetPlatform.windows),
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
      final refs = find.byType(InlineHtmlReference);
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final after = raw.indexOf('后文');
      final first = raw.indexOf(marker);
      final second = raw.lastIndexOf(marker);
      void checkLayout() {
        expect(refs, findsNWidgets(2));
        final one = tester.getRect(refs.first);
        final two = tester.getRect(refs.last);
        final caret = surface.caretRectAt(after);
        expect(one.bottom, lessThanOrEqualTo(two.top));
        expect(
          two.bottom,
          lessThanOrEqualTo(surface.localToGlobal(caret.topLeft).dy),
        );
        expect(surface.sourceAt(caret.center), after);
      }

      checkLayout();
      controller.input.command(live.SetSelection(first, first));
      await tester.pumpAndSettle();
      expect(surface.vertical(true), isTrue);
      expect(controller.engine.selection.extent, second);
      await tester.pumpAndSettle();
      expect(surface.vertical(true), isTrue);
      expect(controller.engine.selection.extent, after);
      await tester.pumpAndSettle();
      expect(surface.vertical(false), isTrue);
      expect(controller.engine.selection.extent, second);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Review local dependencies').first);
      await waitFor(tester, find.text('Run offline'));
      await tester.tap(find.text('Run offline'));
      await waitFor(tester, find.text('Run just once'));
      await tester.tap(find.text('Run just once'));
      final pages = find.byType(OfflineHtmlSurface);
      await waitFor(tester, pages);
      await tester.pumpAndSettle();
      checkLayout();
      final page = tester.element(pages);
      final textStart = raw.indexOf('前文');
      final input = controller.input;
      input.command(live.SetSelection(textStart, textStart));
      input.receive(
        input.value
            .replaced(input.value.selection, 'n')
            .copyWith(
              composing: TextRange(start: textStart, end: textStart + 1),
            ),
      );
      await tester.pumpAndSettle();
      expect(tester.element(pages), same(page));
      input.receive(
        input.value
            .replaced(input.value.composing, 'ni')
            .copyWith(
              composing: TextRange(start: textStart, end: textStart + 2),
            ),
      );
      await tester.pumpAndSettle();
      expect(tester.element(pages), same(page));
      input.finishComposition(cancel: true);
      await tester.pumpAndSettle();
      expect(session.text, raw);
      expect(tester.element(pages), same(page));

      final row = controller.engine.document.projection.rows.firstWhere(
        (row) => row.fenced,
      );
      Future<void> languageMenu() async {
        final label = surface.codeLanguageRect(row.index)!;
        await tester.tapAt(
          surface.localToGlobal(label.centerLeft + const Offset(10, 0)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        expect((page.widget as OfflineHtmlSurface).visible, isFalse);
      }

      await languageMenu();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect((page.widget as OfflineHtmlSurface).visible, isTrue);
      await languageMenu();
      await tester.enterText(find.byType(TextField), 'py');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Python'));
      await tester.pumpAndSettle();
      expect(session.text, raw.replaceFirst('dart', 'python'));
      expect(tester.element(pages), same(page));
      expect((page.widget as OfflineHtmlSurface).visible, isTrue);
      final link = controller.engine.document.resources.single;
      final rect = surface.linkRect(link, nearSource: link.contentStart)!;
      await tester.tapAt(surface.localToGlobal(rect.center));
      await tester.pumpAndSettle();
      expect(find.text('Remove link'), findsOneWidget);
      expect((page.widget as OfflineHtmlSurface).visible, isFalse);
      await tester.tap(find.byTooltip('Close link actions'));
      await tester.pumpAndSettle();
      expect(find.text('Remove link'), findsNothing);
      expect(tester.element(pages), same(page));
      expect((page.widget as OfflineHtmlSurface).visible, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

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

void _checkTraversal(WidgetTester tester) {
  final root = tester
      .binding
      .renderViews
      .single
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  // Hit testing already filters out portals without a traversal parent.
  // Compare against the original tree before that filtering.
  final nodes = <int>{};
  bool collect(SemanticsNode node) {
    nodes.add(node.id);
    node.visitChildren(collect);
    return true;
  }

  final reading = <int>{};
  void traverse(SemanticsNode node) {
    if (!reading.add(node.id)) return;
    for (final child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      traverse(child);
    }
  }

  collect(root);
  traverse(root);
  expect(nodes.difference(reading), isEmpty);
}

Future<void> _checkKeyboardExpansion(WidgetTester tester, Finder button) async {
  final original = Focus.of(tester.element(button));
  expect(original.hasPrimaryFocus, isTrue);
  final back = find.text('Back to document');
  // Reopen with Enter without moving focus back to the button ourselves.
  for (var i = 0; i < 2; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
    expect(original.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    expect(Focus.of(tester.element(button)), same(original));
    expect(original.hasPrimaryFocus, isTrue);
  }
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
