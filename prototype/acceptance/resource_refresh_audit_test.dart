// Copy to app/build/offline-review/ and run flutter test --no-pub on this file.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/ui/workspace_resource_page.dart';
import 'package:starmd/ui/workspace_resource_source.dart';
import 'package:starmd/ui/offline_html_page.dart';

import '../../test/support/isolated_workspace.dart';

Future<void> settleUntil(WidgetTester t, Finder finder) async {
  for (var i = 0; i < 90; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await t.pump(const Duration(milliseconds: 35));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}

Future<void> tap(WidgetTester t, Finder finder) async {
  await settleUntil(t, finder.hitTestable());
  await t.runAsync(() => t.tap(finder.hitTestable().first));
  await t.pump(const Duration(milliseconds: 450));
}

void main() {
  late IsolatedWorkspace ws;
  late WorkspaceBrowser browser;
  late WorkspaceReferences refs;
  late Directory base;
  Future<void> write(String path, String value) async {
    final file = File('${base.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(value);
  }

  const page = 'demo/view.html';
  const js = 'main.js';
  const initial = '<h1>A</h1>';
  const changed = '<h1>B</h1>';
  String linked(String style) =>
      '<script src="../main.js"></script><link rel="stylesheet" href="$style.css">';
  setUp(() async {
    ws = await IsolatedWorkspace.create();
    base = ws.store.root;
    browser = WorkspaceBrowser(ws.store);
    refs = WorkspaceReferences(browser);
    await write(js, 'const n=21;');
    await write(page, linked('old'));
    await write('demo/old.css', 'h1{font-size:20px}');
    await write('demo/new.css', 'h1{font-size:26px}');
  });
  tearDown(() async {
    browser.dispose();
    await ws.dispose();
  });
  Future<void> open(WidgetTester t, String path, {bool narrow = false}) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(Size(narrow ? 390 : 1280, 840));
    await t.runAsync(
      () => t.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          locale: const Locale('en'),
          home: WorkspaceResourcePage(
            references: refs,
            path: path,
            current: () => true,
          ),
        ),
      ),
    );
    await settleUntil(t, find.byType(WorkspaceResourceSource));
  }

  Future<void> detail(WidgetTester t) async {
    await open(t, js);
    await tap(t, find.text('Find references'));
    await tap(t, find.text(page));
    await settleUntil(t, find.text('demo/old.css'));
  }

  testWidgets(
    'a narrow view cannot confirm a different source from the one shown',
    (t) async {
      await t.runAsync(() => write(page, initial));
      await open(t, page, narrow: true);
      String shown() => t
          .widget<WorkspaceResourceSource>(
            find.byType(WorkspaceResourceSource, skipOffstage: false).first,
          )
          .source;
      expect(shown(), initial);
      await t.runAsync(() => write(page, changed));
      await tap(t, find.text('Local dependencies'));
      await tap(t, find.text('Run offline'));
      final approve = find.text('Run just once');
      for (var i = 0; i < 30 && approve.evaluate().isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 40));
      }
      if (approve.evaluate().isNotEmpty) {
        final before = shown();
        await tap(t, approve);
        await settleUntil(t, find.byType(OfflineHtmlPage));
        final actual = String.fromCharCodes(
          t
              .widget<OfflineHtmlPage>(find.byType(OfflineHtmlPage))
              .approvedBytes!,
        );
        expect(
          actual,
          before,
          reason: 'The only source shown before confirmation must be the version actually approved.',
        );
      } else {
        expect(shown(), changed);
        expect(find.byType(OfflineHtmlPage), findsNothing);
      }
    },
  );
  testWidgets(
    'refresh of script references also refreshes dependency details',
    (t) async {
      await detail(t);
      await tap(t, find.byType(BackButton).last);
      await t.runAsync(() => write(page, linked('new')));
      await tap(t, find.byIcon(Icons.refresh));
      await settleUntil(t, find.text(page));
      await tap(t, find.text(page));
      await settleUntil(t, find.text('View source'));
      expect(find.text('demo/old.css'), findsNothing);
      expect(find.text('demo/new.css'), findsOneWidget);
    },
  );
  testWidgets('closing detail and finding references again shows the list', (
    t,
  ) async {
    await detail(t);
    await tap(t, find.byType(CloseButton));
    await tap(t, find.text('Find references'));
    expect(find.text('View source'), findsNothing);
    expect(find.text('Referencing pages'), findsOneWidget);
  });
  testWidgets('current script is a label, not an inoperative navigation', (
    t,
  ) async {
    await detail(t);
    final current = t
        .widgetList<ListTile>(
          find.descendant(
            of: find.byKey(const PageStorageKey(('project-html-deps', page))),
            matching: find.byType(ListTile),
          ),
        )
        .singleWhere(
          (tile) =>
              tile.selected &&
              tile.title is Text &&
              (tile.title as Text).data == js,
        );
    expect(current.onTap, isNull);
    expect(current.trailing, isNot(isA<Icon>()));
  });
  testWidgets('number gutter does not count the following page twice', (
    t,
  ) async {
    await t.runAsync(() => write(js, 'x;\n' * 2001));
    await open(t, js);
    String gutter() => t
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? '')
        .singleWhere((s) => s.startsWith('1\n2\n'));
    final pageOne = gutter();
    await tap(t, find.byTooltip('Next source page'));
    expect(find.textContaining('2001'), findsOneWidget);
    expect(pageOne.split('\n').last, '2000');
  });
  testWidgets('source and run are consistent for an unchanged page', (t) async {
    await t.runAsync(() => write(page, initial));
    await open(t, page, narrow: true);
    await tap(t, find.text('Local dependencies'));
    await tap(t, find.text('Run offline'));
    await tap(t, find.text('Run just once'));
    await settleUntil(t, find.byType(OfflineHtmlPage));
    expect(
      String.fromCharCodes(
        t.widget<OfflineHtmlPage>(find.byType(OfflineHtmlPage)).approvedBytes!,
      ),
      initial,
    );
    await t.pumpWidget(const SizedBox());
  });
  test('refresh after renaming a folder forgets the former folder', () async {
    Future<ScriptUsers> users() => refs.scriptUsers(js, current: () => true);
    expect((await users()).pages, [page]);
    await Directory('${base.path}/demo').rename('${base.path}/updated');
    for (var i = 0; i < 2; i++) {
      await browser.refreshIndex(current: () => true);
      final found = await users();
      expect(found.pages, ['updated/view.html']);
      if (i == 1) expect(found.unreadableDirectories, isEmpty);
    }
  });
}
