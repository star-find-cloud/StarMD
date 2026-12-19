import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/html_preview_page.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/workspace_resource_page.dart';
import 'package:starmd/ui/offline_html_page.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets(
    'project search and the inspector never open a resource as Markdown',
    (tester) async {
      await _openWorkspace(tester);
      await _wait(tester, _directory('scripts'));
      await _tap(tester, _directory('scripts'));
      await _wait(tester, _file('scripts/seats.js'));

      await _tap(tester, find.byTooltip('Search filenames'));
      await _wait(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField).first, 'scripts/seats.js');
      await _wait(tester, _file('scripts/seats.js'));
      expect(_file('other/seats.js'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'seat.html');
      await _wait(tester, _file('demo/seat.html'));
      expect(_file('other/seat.html'), findsOneWidget);
      expect(find.text('demo/seat.html'), findsOneWidget);
      expect(find.text('other/seat.html'), findsOneWidget);

      await _tap(tester, _file('demo/seat.html'));
      await _wait(tester, find.text('scripts/seats.js'));
      expect(find.text('External dependency blocked'), findsOneWidget);
      expect(find.byType(WorkspaceResourcePage), findsOneWidget);
      expect(find.byType(LiveDocumentEditor), findsNothing);
      expect(find.byType(HtmlPreviewPage), findsNothing);

      await _tap(tester, find.text('scripts/seats.js'));
      final script = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            widget.textSpan?.toPlainText() == 'const seats = 1;',
      );
      await _wait(tester, script.hitTestable());
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) =>
                widget is WorkspaceResourcePage &&
                widget.path == 'scripts/seats.js',
          ),
          matching: find.text('Read-only source'),
        ),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      await _tap(tester, find.text('Find references'));
      await _wait(tester, find.text('demo/seat.html'));
      expect(find.text('1 referencing page'), findsOneWidget);
      expect(find.text('other/seat.html'), findsNothing);
      await _tap(tester, find.text('demo/seat.html'));
      await _wait(tester, find.text('View source'));
      final currentScript = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .singleWhere(
            (tile) =>
                tile.selected &&
                tile.title is Text &&
                (tile.title! as Text).data == 'scripts/seats.js',
          );
      expect(currentScript.onTap, isNull);
      expect(currentScript.trailing, isNull);
      expect(find.text('Current script'), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(760, 850));
      await tester.pump(const Duration(milliseconds: 350));
      expect(script.hitTestable(), findsOneWidget);
      expect(find.text('View source'), findsNothing);
      await tester.binding.setSurfaceSize(const Size(1150, 850));
      await _wait(tester, find.text('View source'));
      expect(script.hitTestable(), findsOneWidget);
      await _tap(tester, find.byType(CloseButton));
      await _tap(tester, find.text('Find references'));
      expect(find.text('Referencing pages'), findsOneWidget);
      expect(find.text('View source'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('partial script lookup keeps matches and names skipped pages', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    await tester.runAsync(() async {
      final base = fixture.store.root.path;
      await File('$base/main.js').writeAsString('const seats = [];');
      const html = '<script src="main.js"></script>';
      await File('$base/found.html').writeAsString(html);
      final missing = await File('$base/missing.html').writeAsString(html);
      await browser.discover();
      await missing.delete();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: WorkspaceResourcePage(
            references: WorkspaceReferences(browser),
            path: 'main.js',
            current: () => true,
          ),
        ),
      );
    });
    await _tap(tester, find.text('Find references'));
    await _wait(tester, find.text('found.html'));
    expect(find.text('missing.html'), findsOneWidget);
    expect(
      find.text(
        'Results are incomplete. Some pages or folders could not be checked.',
      ),
      findsOneWidget,
    );
    expect(find.text('No references found.'), findsNothing);
    expect(find.text('Find again'), findsOneWidget);
    // Leaving via Close and explicitly finding again must not restore a
    // prior match. Back within the panel is a different operation.
    await _tap(tester, find.byType(CloseButton));
    await tester.runAsync(
      () =>
          File('${fixture.store.root.path}/found.html')
              .writeAsString('<h1>No script</h1>'),
    );
    await _tap(tester, find.text('Find references'));
    await _wait(tester, find.text('No references found.'));
    expect(find.text('found.html'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'unparseable pages are named without a storage or empty message',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final browser = WorkspaceBrowser(fixture.store);
      addTearDown(browser.dispose);
      await tester.runAsync(() async {
        final base = fixture.store.root.path;
        await File('$base/main.js').writeAsString('const seats = [];');
        await File('$base/sample.html').writeAsString('<p>Sample</p>');
        final references = WorkspaceReferences(
          browser,
          parseHtml: (source, {required scriptsOnly}) async {
            throw const FormatException('Injected parser failure');
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            home: WorkspaceResourcePage(
              references: references,
              path: 'main.js',
              current: () => true,
            ),
          ),
        );
      });
      await _tap(tester, find.text('Find references'));
      await _wait(tester, find.text('HTML pages that could not be parsed:'));
      expect(find.text('sample.html'), findsOneWidget);
      expect(find.text('No references found.'), findsNothing);
      expect(find.textContaining('Check storage'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('offline execution is an explicit per-open choice', (
    tester,
  ) async {
    await _openWorkspace(tester);
    await _tap(tester, _directory('demo'));
    await _tap(tester, _file('demo/seat.html'));
    final run = find.text('Run offline');
    await _wait(tester, find.text('scripts/seats.js'));
    expect(find.byType(OfflineHtmlPage), findsNothing);
    await _tap(tester, run);
    await _wait(tester, find.byType(AlertDialog));
    expect(find.byType(AlertDialog), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(find.byType(OfflineHtmlPage), findsNothing);
    await _tap(tester, run);
    await _tap(tester, find.widgetWithText(FilledButton, 'Run just once'));
    await _wait(tester, find.byType(OfflineHtmlPage));
    await tester.pumpWidget(const SizedBox());
  });

  for (final duringDialog in [false, true]) {
    testWidgets('changed HTML needs fresh confirmation ($duringDialog)', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final browser = WorkspaceBrowser(fixture.store);
      addTearDown(browser.dispose);
      final root = fixture.store.root.path;
      final entry = File('$root/index.html');
      Future<void> page(String name) => tester.runAsync(() async {
        await File('$root/$name.js').writeAsString('const ready = true;');
        await entry.writeAsString('<script src="$name.js"></script>');
      });
      await page('old');
      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            home: WorkspaceResourcePage(
              references: WorkspaceReferences(browser),
              path: 'index.html',
              current: () => true,
            ),
          ),
        ),
      );
      final run = find.text('Run offline');
      final confirm = find.widgetWithText(FilledButton, 'Run just once');
      await _tap(tester, find.text('Local dependencies'));
      await _wait(tester, find.text('old.js'));
      if (duringDialog) {
        await _tap(tester, run);
        await _wait(tester, confirm);
      }
      await page('new');
      await _tap(tester, duringDialog ? confirm : run);
      await _wait(tester, find.text('new.js'));
      expect(find.text('old.js'), findsNothing);
      await _wait(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              widget.textSpan?.toPlainText() ==
                  '<script src="new.js"></script>',
        ),
      );
      expect(find.byType(OfflineHtmlPage), findsNothing);
      expect(confirm, findsNothing);
      await _tap(tester, run);
      await _tap(tester, confirm);
      await _wait(tester, find.byType(OfflineHtmlPage));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('first narrow dependency view uses the visible HTML snapshot', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final browser = WorkspaceBrowser(fixture.store);
    addTearDown(browser.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 840));
    final entry = File('${fixture.store.root.path}/index.html');
    await tester.runAsync(() async {
      await entry.writeAsString('<h1>A</h1>');
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          theme: ThemeData(platform: TargetPlatform.windows),
          home: WorkspaceResourcePage(
            references: WorkspaceReferences(browser),
            path: 'index.html',
            current: () => true,
          ),
        ),
      );
    });
    Finder matchingSource(String source) => find.byWidgetPredicate(
      (widget) =>
          widget is SelectableText && widget.textSpan?.toPlainText() == source,
      skipOffstage: false,
    );
    await _wait(tester, matchingSource('<h1>A</h1>'));
    await tester.runAsync(() => entry.writeAsString('<h1>B</h1>'));
    await _tap(tester, find.text('Local dependencies'));
    await _tap(tester, find.text('Run offline'));
    await _wait(tester, matchingSource('<h1>B</h1>'));
    final warning = find.text(
      'The page or its dependencies changed. Review the updated list before running.',
    );
    await _wait(tester, warning.hitTestable());
    expect(
      find.ancestor(of: warning, matching: find.byType(BottomSheet)),
      findsOneWidget,
    );
    expect(find.text('Run just once'), findsNothing);
    expect(find.byType(OfflineHtmlPage), findsNothing);
    await _tap(tester, find.text('Run offline'));
    await _tap(tester, find.text('Run just once'));
    await _wait(tester, find.byType(OfflineHtmlPage));
    final runtime = tester.widget<OfflineHtmlPage>(
      find.byType(OfflineHtmlPage),
    );
    expect(String.fromCharCodes(runtime.approvedBytes!), '<h1>B</h1>');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'phone keeps source behind dependency sheet, copies original text without line numbers',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final browser = WorkspaceBrowser(fixture.store);
      addTearDown(browser.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(410, 780));
      const original =
          '<p title="copy">Original</p>\r\n<script src="main.js"></script>\r\n';
      String? actual;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            actual = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.runAsync(() async {
        final root = fixture.store.root.path;
        await File('$root/index.html').writeAsString(original);
        await File('$root/main.js').writeAsString('const loaded = true;');
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            theme: ThemeData(
              platform: TargetPlatform.android,
              brightness: Brightness.dark,
            ),
            home: WorkspaceResourcePage(
              references: WorkspaceReferences(browser),
              path: 'index.html',
              current: () => true,
            ),
          ),
        );
      });
      final source = find.byKey(const ValueKey(('project-script-source', 0)));
      await _wait(tester, source);
      expect(find.text('main.js'), findsNothing);
      await _tap(tester, find.byTooltip('Copy source'));
      expect(actual, original);
      await _tap(tester, find.text('Local dependencies'));
      await _wait(tester, find.text('main.js'));
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        tester.widget<BottomSheet>(find.byType(BottomSheet)).backgroundColor,
        Colors.white,
      );
      expect(find.text('Scripts'), findsOneWidget);
      expect(
        Theme.of(tester.element(find.text('Scripts'))).brightness,
        Brightness.light,
      );
      final sheet = tester.getRect(find.byType(BottomSheet));
      await tester.dragFrom(
        Offset(sheet.center.dx, sheet.top + 10),
        const Offset(0, 550),
      );
      await tester.pumpAndSettle();
      await _wait(tester, source);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Markdown HTML references use current source without modifying it',
    (tester) async {
      const original = '# Seat selection\n\n![[../demo/seat.html]]';
      await _openWorkspace(tester, markdown: original);
      await _tap(tester, _directory('notes'));
      await _tap(tester, _file('notes/guide.md'));
      final editor = find.byType(LiveDocumentEditor);
      await _wait(tester, editor);
      final controller = tester.widget<LiveDocumentEditor>(editor).controller;
      expect(controller.source.session.text, original);
      await _tap(
        tester,
        find.byKey(const ValueKey('file-menu:notes/guide.md')).first,
      );
      await _tap(tester, find.text('HTML references'));
      await _wait(tester, find.text('demo/seat.html'));
      await _tap(tester, find.text('demo/seat.html'));
      await _wait(tester, find.text('scripts/seats.js'));
      expect(controller.source.session.text, original);
      expect(controller.source.session.dirty, isFalse);
      expect(find.byType(HtmlPreviewPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

Finder _directory(String path) => find.byKey(ValueKey('directory:$path'));
Finder _file(String path) => find.byKey(ValueKey('document:$path'));

Future<void> _openWorkspace(
  WidgetTester tester, {
  String markdown = '# Notes',
}) async {
  final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
  addTearDown(fixture.dispose);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.binding.setSurfaceSize(const Size(1150, 850));
  await tester.runAsync(() async {
    for (final (path, text) in [
      ('notes/guide.md', markdown),
      (
        'demo/seat.html',
        '<script src="../scripts/seats.js"></script>'
            '<script src="https://example.org/blocked.js"></script>',
      ),
      ('other/seat.html', '<script src="seats.js"></script>'),
      ('other/seats.js', 'const seats = 2;'),
      ('scripts/seats.js', 'const seats = 1;'),
    ]) {
      final file = File('${fixture.store.root.path}/$path');
      await file.parent.create(recursive: true);
      await file.writeAsString(text);
    }
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Home(store: fixture.store, onLocale: (_) {}),
      ),
    );
  });
  await _wait(tester, _directory('notes'));
}

Future<void> _tap(WidgetTester t, Finder finder) async {
  await _wait(t, finder.hitTestable());
  await t.runAsync(() => t.tap(finder.hitTestable().first));
  await t.pump(const Duration(milliseconds: 350));
}

Future<void> _wait(WidgetTester t, Finder finder) async {
  for (var attempt = 0; attempt < 160; attempt++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await t.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}
