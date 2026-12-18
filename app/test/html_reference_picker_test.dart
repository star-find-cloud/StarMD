import 'dart:async';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/inline_html_block.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/html_reference_picker.dart';
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/ui/workspace_resource_page.dart';

import 'support/isolated_workspace.dart';

const document = 'requirements/flow.md';
const seat = '![[../prototype/seat.html]]';
const otherSeat = '![[../prototype/mobile/seat.html]]';
const receipt = '![[../prototype/orders/receipt.html]]';

Finder key(String value) => find.byKey(ValueKey(value));
final editor = find.byType(LiveDocumentEditor);
final search = key('html-reference-search');
final apply = key('html-reference-apply');
final insert = key('html-reference-insert');

class _SlowPickerStore extends DocumentStore {
  _SlowPickerStore() : super(Directory.systemTemp, WorkspaceQueue());
  Completer<void>? preselectedRead;

  @override
  Future<DirectoryPage> listDirectory(
    String path, {
    bool Function(String absolutePath)? excludeDirectory,
  }) async {
    if (path == 'original') await preselectedRead?.future;
    return path.isEmpty
        ? DirectoryPage(['original', 'updated'], [], false)
        : DirectoryPage([], [], false, resourceFiles: ['$path/seat.html']);
  }
}

class Fixture {
  Fixture(this.tester, this.workspace);
  final WidgetTester tester;
  final IsolatedWorkspace workspace;

  LiveDocumentEditor get view => tester.widget<LiveDocumentEditor>(editor);
  LiveDocumentController get controller => view.controller;
  String get text => controller.source.session.text;

  static Future<Fixture> open(
    WidgetTester tester,
    String source, {
    double width = 1260,
    Brightness brightness = Brightness.light,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    final ws = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(ws.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1260, 800));
    await tester.runAsync(() async {
      final root = ws.store.root.path;
      await WorkspaceManager(ws.store).load();
      Future<void> file(String path, String contents) async {
        final file = File('$root/$path');
        await file.parent.create(recursive: true);
        await file.writeAsString(contents);
      }

      await file(document, source);
      await file('prototype/seat.html', '<h1>Seats</h1>');
      await file('prototype/mobile/seat.html', '<h1>Mobile</h1>');
      await file('prototype/orders/receipt.html', '<h1>Receipt</h1>');
      await file('prototype/seat.js', 'throw 1;');
      await file('.starmd-private/secret.html', '<h1>Private</h1>');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform, brightness: brightness),
          home: Home(store: ws.store, onLocale: (_) {}),
        ),
      );
    });
    final fixture = Fixture(tester, ws);
    await fixture.visible(key('directory:requirements'));
    await fixture.tap(key('directory:requirements'));
    await fixture.visible(key('document:$document'));
    await fixture.tap(key('document:$document'));
    await fixture.wait(() => editor.evaluate().isNotEmpty, 'document to open');
    expect(fixture.controller.source.session.path, document);
    if (width != 1260) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpAndSettle();
    }
    return fixture;
  }

  Future<void> wait(bool Function() done, String label) async {
    for (var i = 0; i < 120; i++) {
      const step = Duration(milliseconds: 25);
      await tester.runAsync(() => Future<void>.delayed(step));
      await tester.pump(step);
      if (done() && !tester.binding.hasScheduledFrame) return;
    }
    final snacks = tester.widgetList<SnackBar>(find.byType(SnackBar));
    fail(
      'Timed out waiting for $label. '
      '${snacks.map((snack) => (snack.content as Text).data).join('; ')}',
    );
  }

  Future<void> tap(Finder target) async {
    await tester.runAsync(() => tester.tap(target.hitTestable()));
  }

  Future<void> visible(Finder target) => wait(
    () => target.hitTestable().evaluate().isNotEmpty,
    '${target.description}',
  );

  Future<void> closed() =>
      wait(() => search.evaluate().isEmpty, 'picker to close');

  Future<void> enterSearch(String value) async {
    await tester.runAsync(() => tester.enterText(search, value));
  }

  Future<void> step(live.FlarkCommand command) async {
    // The real Home editor records undo/redo changes in its disk backup.
    // Run the input outside the widget test clock so Windows closes the
    // asynchronous backup file handle before fixture teardown.
    await tester.runAsync(() async {
      expect(controller.input.command(command), isTrue);
    });
    await tester.pumpAndSettle();
  }
}

void main() {
  for (final desktop in [true, false]) {
    testWidgets(
      'menu opens the existing project picker and preserves runtime ($desktop)',
      (tester) async {
        const raw = 'Before preview\n\n$seat\n\nAfter';
        final app = await Fixture.open(
          tester,
          raw,
          width: desktop ? 1260 : 390,
          platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
          brightness: Brightness.dark,
        );
        for (final button in [
          'Review local dependencies',
          'Run offline',
          'Run just once',
        ]) {
          final target = find.text(button);
          await app.visible(target);
          await app.tap(target);
        }
        final page = find.byType(OfflineHtmlSurface, skipOffstage: false);
        await app.wait(
          () => page.evaluate().isNotEmpty,
          'inline preview running',
        );
        final instance = tester.state(page);
        final editorSurface = find.byType(live.FlarkEditorWidget);
        final menu = key(desktop ? 'editor-desktop-menu' : 'editor-touch-menu');
        final html = key('editor-menu-referenceHtml');

        Future<void> openPicker() async {
          final point = tester.getTopLeft(editorSurface) + const Offset(38, 23);
          if (desktop) {
            final pointer = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
              buttons: kSecondaryMouseButton,
            );
            await pointer.down(point);
            await pointer.up();
            await pointer.removePointer();
            await app.visible(menu);
            final insertGroup = key('editor-menu-group-insert');
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: tester.getCenter(insertGroup));
            await mouse.moveTo(tester.getCenter(insertGroup));
            await tester.pumpAndSettle();
            await app.visible(html);
            expect(tester.widget<OfflineHtmlSurface>(page).visible, isFalse);
            final popup = tester.getRect(key('editor-desktop-submenu'));
            expect(popup.left, greaterThanOrEqualTo(0));
            expect(popup.right, lessThanOrEqualTo(1260));
            await mouse.removePointer();
          } else {
            await tester.longPressAt(point);
            await app.visible(menu);
          }
          await app.tap(html);
          await app.visible(search);
          expect(tester.state(page), same(instance));
        }

        await openPicker();
        await app.tap(find.text('Cancel'));
        await app.closed();
        expect(app.text, raw);
        expect(tester.state(page), same(instance));
        await openPicker();
        await app.enterSearch('receipt');
        final receiptResult = key(
          'html-reference-file:prototype/orders/receipt.html',
        );
        await app.visible(receiptResult);
        await app.tap(receiptResult);
        await app.wait(
          () =>
              apply.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(apply).onPressed != null,
          'receipt selection verified',
        );
        await app.tap(apply);
        await app.closed();
        expect(app.text, contains(receipt));
        expect(tester.state(page), same(instance));
        await app.step(const live.Undo());
        expect(app.text, raw);
        await app.step(const live.Redo());
        expect(app.text, contains(receipt));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('browse, search the project, resize, then insert and save', (
    tester,
  ) async {
    const source = '# Heading\n\nBefore\n\nAfter';
    final app = await Fixture.open(tester, source);
    await app.step(live.SetSelection.caret(source.indexOf('Before')));
    await app.tap(insert);
    await app.visible(key('html-reference-directory:prototype'));
    expect(find.text('Current Markdown: $document'), findsOneWidget);
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);

    await app.tap(key('html-reference-directory:prototype'));
    await app.visible(key('html-reference-file:prototype/seat.html'));
    expect(key('html-reference-file:prototype/seat.js'), findsNothing);
    await app.tap(key('html-reference-file:prototype/seat.html'));
    await app.visible(find.text(seat));
    await app.tap(key('html-reference-directory:prototype/orders'));
    await app.visible(key('html-reference-file:prototype/orders/receipt.html'));
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);

    await app.enterSearch('seat');
    await app.visible(key('html-reference-file:prototype/mobile/seat.html'));
    expect(find.text('prototype/seat.html'), findsOneWidget);
    expect(find.text('prototype/mobile/seat.html'), findsOneWidget);
    expect(
      key('html-reference-file:.starmd-private/secret.html'),
      findsNothing,
    );
    await app.tap(key('html-reference-file:prototype/mobile/seat.html'));
    await app.visible(find.text(otherSeat));
    await tester.binding.setSurfaceSize(const Size(430, 800));
    await tester.pumpAndSettle();
    expect(find.text(otherSeat), findsOneWidget);
    expect(key('html-reference-tree:'), findsNothing);
    await app.tap(find.byTooltip('Clear search'));
    await app.visible(key('html-reference-file:prototype/orders/receipt.html'));
    await app.tap(find.byTooltip('Parent folder'));
    await app.visible(key('html-reference-file:prototype/seat.html'));
    await app.tap(key('html-reference-directory:prototype/orders'));
    await app.visible(key('html-reference-file:prototype/orders/receipt.html'));
    await app.tap(key('html-reference-file:prototype/orders/receipt.html'));
    await app.visible(find.text(receipt));
    await app.tap(apply);
    await app.closed();
    await app.wait(() => app.text.contains(receipt), 'insertion');

    final expected = '# Heading\n\nBefore\n\n$receipt\n\nAfter';
    expect(app.text, expected);
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    await app.step(const live.Undo());
    expect(app.text, source);
    await app.step(const live.Redo());
    expect(app.text, expected);
    // Save through the document session and reopen from the actual store.
    final saved = await tester.runAsync(() async {
      await app.workspace.store.save(app.controller.source.session);
      final reopened = await app.workspace.store.open(document);
      try {
        return reopened.text;
      } finally {
        reopened.dispose();
      }
    });
    expect(saved, expected);
  });

  testWidgets(
    'narrow dark picker cancels without selection or history changes',
    (tester) async {
      const source = 'First paragraph\n\nSecond paragraph';
      final app = await Fixture.open(
        tester,
        source,
        width: 420,
        brightness: Brightness.dark,
        platform: TargetPlatform.android,
      );
      await app.step(const live.SetSelection(1, 8));
      final selection = app.controller.engine.selection;
      final revision = app.controller.engine.revision;
      await app.tap(insert);
      await app.visible(key('html-reference-directory:prototype'));
      final dialog = tester.widget<Dialog>(find.byType(Dialog));
      expect(dialog.alignment, Alignment.bottomCenter);
      expect(Theme.of(tester.element(apply)).colorScheme.surface, Colors.white);
      await app.tap(key('html-reference-directory:prototype'));
      await app.visible(key('html-reference-file:prototype/seat.html'));
      await app.tap(key('html-reference-file:prototype/seat.html'));
      await app.visible(find.text(seat));
      await app.tap(find.text('Cancel'));
      await app.closed();
      expect(app.text, source);
      expect(app.controller.source.session.dirty, isFalse);
      expect(app.controller.engine.revision, revision);
      expect(app.controller.engine.selection, selection);
      expect(app.controller.engine.history.canUndo, isFalse);
    },
  );

  testWidgets(
    'missing occurrence can be changed and removed without touching a running reference',
    (tester) async {
      const missing = '![[../prototype/orders/gone.html]]';
      const source = '$seat\n\nBetween\n\n$missing\n\nAfter';
      final app = await Fixture.open(tester, source);
      await app.visible(find.text('Choose another file'));
      await app.tap(find.text('Review local dependencies').first);
      await app.visible(find.text('Run offline'));
      await app.tap(find.text('Run offline'));
      await app.visible(find.text('Run just once'));
      await app.tap(find.text('Run just once'));
      await app.visible(find.byType(OfflineHtmlSurface));
      final running = tester.element(find.byType(OfflineHtmlSurface));

      await app.tap(insert);
      await app.visible(search);
      expect((running.widget as OfflineHtmlSurface).visible, isFalse);
      await app.tap(find.text('Cancel'));
      await app.closed();
      expect(tester.element(find.byType(OfflineHtmlSurface)), same(running));
      expect((running.widget as OfflineHtmlSurface).visible, isTrue);
      expect(app.text, source);

      // Bring the second card on screen independently of the running page.
      final surface = tester.state<live.FlarkEditorWidgetState>(
        find.byType(live.FlarkEditorWidget),
      );
      surface.revealSource(source.indexOf(missing), viewportY: 50);
      await tester.pumpAndSettle();
      await app.visible(find.text('Choose another file'));
      await app.tap(find.text('Choose another file'));
      await app.visible(
        key('html-reference-file:prototype/orders/receipt.html'),
      );
      await app.tap(key('html-reference-file:prototype/orders/receipt.html'));
      await app.visible(find.text(receipt));
      await app.tap(apply);
      await app.closed();
      final edited = source.replaceFirst(missing, receipt);
      await app.wait(() => app.text == edited, 'replacement');
      expect(
        tester.element(find.byType(OfflineHtmlSurface, skipOffstage: false)),
        same(running),
      );
      await app.step(const live.Undo());
      expect(app.text, source);
      await app.step(const live.Redo());
      expect(app.text, edited);

      final card = find.byType(InlineHtmlReference).last;
      final menu = find.descendant(
        of: card,
        matching: find.byType(PopupMenuButton<bool>),
      );
      surface.revealSource(edited.indexOf(receipt), viewportY: 50);
      await tester.pumpAndSettle();
      await app.tap(menu);
      await app.visible(find.text('Remove reference'));
      await app.tap(find.text('Remove reference'));
      await app.wait(() => !app.text.contains(receipt), 'removal');
      expect(
        File('${app.workspace.store.root.path}/prototype/orders/receipt.html')
            .existsSync(),
        isTrue,
      );
      expect(
        tester.element(find.byType(OfflineHtmlSurface, skipOffstage: false)),
        same(running),
      );
      await app.step(const live.Undo());
      expect(app.text, edited);
      await app.step(const live.Redo());
      expect(app.text, edited.replaceFirst('$receipt\n', ''));
      // Dispose the still-running preview and workspace watcher before the
      // fixture removes its files (Windows will not unlink a live handle).
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await app.workspace.store.queue.run(() async {});
      });
    },
  );

  testWidgets('the HTML source action inserts in an empty document', (
    tester,
  ) async {
    final app = await Fixture.open(tester, '');
    await app.visible(key('directory:prototype'));
    await app.tap(key('directory:prototype'));
    final file = key('document:prototype/seat.html');
    await app.visible(file);
    await app.tap(file);
    await app.visible(find.byType(WorkspaceResourcePage));
    await app.tap(key('html-reference-insert-from-source'));
    await app.visible(find.text(seat));
    await app.tap(apply);
    await app.closed();
    await app.wait(
      () => editor.evaluate().isNotEmpty && app.text == '$seat\n',
      'return to edited document',
    );
    expect(find.byType(WorkspaceResourcePage), findsNothing);
    expect(find.byType(OfflineHtmlSurface), findsNothing);
    await app.step(const live.Undo());
    expect(app.text, '');
  });
  testWidgets(
    'drag from the Windows project tree inserts after the drop block',
    (tester) async {
      const source = 'Drop here\n\nNot here';
      final app = await Fixture.open(tester, source);
      await app.step(live.SetSelection.caret(source.length));
      await app.visible(key('directory:prototype'));
      await app.tap(key('directory:prototype'));
      final file = key('document:prototype/seat.html');
      await app.visible(file);
      final target =
          tester.getTopLeft(find.byType(live.FlarkEditorWidget)) +
          const Offset(48, 26);
      await tester.runAsync(
        () => tester.dragFrom(
          tester.getCenter(file),
          target - tester.getCenter(file),
        ),
      );
      await app.wait(() => app.text.contains(seat), 'drop insertion');
      expect(app.text, 'Drop here\n\n$seat\n\nNot here');
      expect(search, findsNothing);
      await app.step(const live.Undo());
      expect(app.text, source);
    },
  );

  testWidgets('invalidated selected file cannot authorize an insert', (
    tester,
  ) async {
    const source = 'No changes';
    final app = await Fixture.open(tester, source);
    await app.tap(insert);
    await app.visible(key('html-reference-directory:prototype'));
    await app.tap(key('html-reference-directory:prototype'));
    final file = key('html-reference-file:prototype/seat.html');
    await app.visible(file);
    await app.tap(file);
    await app.visible(find.text(seat));
    final root = app.workspace.store.root.path;
    await tester.runAsync(() async {
      await File('$root/prototype/seat.html').delete();
    });
    await app.tap(apply);
    await app.closed();
    await app.visible(find.text('File missing'));
    expect(app.text, source);
    expect(app.controller.engine.history.canUndo, isFalse);
  });
  testWidgets('HTML reached from the Markdown file menu can be inserted', (
    tester,
  ) async {
    const original = 'Start\n\n$seat';
    final app = await Fixture.open(tester, original);
    await app.tap(key('file-menu:$document').first);
    await app.visible(find.text('HTML references'));
    await app.tap(find.text('HTML references'));
    await app.visible(find.text('prototype/seat.html'));
    await app.tap(find.text('prototype/seat.html'));
    final sourceInsert = key('html-reference-insert-from-source');
    await app.visible(sourceInsert);
    await app.tap(sourceInsert);
    await app.visible(find.text(seat));
    await app.tap(apply);
    await app.closed();
    await app.wait(
      () => editor.evaluate().isNotEmpty && app.text.split(seat).length == 3,
      'one new reference',
    );
    await app.step(const live.Undo());
    expect(app.text, original);
  });

  testWidgets('compact search result is selectable above the keyboard', (
    tester,
  ) async {
    final app = await Fixture.open(
      tester,
      'Draft',
      platform: TargetPlatform.android,
    );
    await tester.binding.setSurfaceSize(const Size(390, 640));
    await app.tap(insert);
    await app.visible(search);
    await app.enterSearch('seat');
    await app.visible(key('html-reference-file:prototype/mobile/seat.html'));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 320 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await app.tap(key('html-reference-file:prototype/mobile/seat.html'));
    await app.visible(find.text(otherSeat));
    expect(apply.hitTestable(), findsOneWidget);
    await app.tap(find.text('Cancel'));
    await app.closed();
    expect(app.text, 'Draft');
  });
  testWidgets(
    'search selection outlives the initial preselected directory read',
    (tester) async {
      final store = _SlowPickerStore();
      final browser = WorkspaceBrowser(store);
      addTearDown(browser.dispose);
      for (final path in ['', 'original', 'updated']) {
        await browser.load(path);
      }
      final gate = store.preselectedRead = Completer<void>();
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await Navigator.of(context).push(
                    htmlReferencePickerRoute(
                      context,
                      browser: browser,
                      document: document,
                      initialDirectory: 'original',
                      initialSelection: 'original/seat.html',
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(search, 'updated');
      await tester.pump();
      await tester.tap(key('html-reference-file:updated/seat.html'));
      await tester.pump();
      expect(find.text('![[../updated/seat.html]]'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('![[../updated/seat.html]]'), findsOneWidget);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(result, 'updated/seat.html');
    },
  );
  testWidgets(
    'clear search after a live directory rename returns to its parent',
    (tester) async {
      final app = await Fixture.open(tester, 'Draft');
      await app.tap(insert);
      await app.visible(key('html-reference-directory:prototype'));
      await app.tap(key('html-reference-directory:prototype'));
      await app.visible(key('html-reference-directory:prototype/orders'));
      await app.tap(key('html-reference-directory:prototype/orders'));
      await app.visible(
        key('html-reference-file:prototype/orders/receipt.html'),
      );
      final root = app.workspace.store.root.path;
      await tester.runAsync(
        () =>
            Directory('$root/prototype/orders')
                .rename('$root/prototype/tickets'),
      );
      await app.enterSearch('receipt');
      await app.visible(
        key('html-reference-file:prototype/tickets/receipt.html'),
      );
      await app.tap(find.byTooltip('Clear search'));
      await app.visible(key('html-reference-directory:prototype/tickets'));
      expect(key('html-reference-crumb:prototype/orders'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.widget<FilledButton>(apply).onPressed, isNull);
      await app.tap(find.text('Cancel'));
      await app.closed();
      expect(app.text, 'Draft');
    },
  );
}
