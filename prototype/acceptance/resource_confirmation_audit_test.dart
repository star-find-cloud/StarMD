// Copy to app/build/offline-review/ and run flutter test --no-pub on this file.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/ui/workspace_resource_page.dart';
import 'package:starmd/ui/workspace_resource_source.dart';
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/l10n/strings.dart';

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

  for (final narrow in [false, true]) {
    testWidgets(
      'source-change feedback is visible in the active view, narrow=$narrow',
      (t) async {
        await t.runAsync(() => write(page, initial));
        await open(t, page, narrow: narrow);
        await t.runAsync(() => write(page, changed));
        if (narrow) await tap(t, find.text('Local dependencies'));
        await tap(t, find.text('Run offline'));
        final notice = find.text(
          Strings(false).get('offlineHtmlDependenciesChanged'),
        );
        await settleUntil(t, notice);
        await t.pump(const Duration(milliseconds: 550));
        expect(find.byType(OfflineHtmlPage), findsNothing);
        expect(find.text('Run just once'), findsNothing);
        expect(
          notice.hitTestable(),
          findsWidgets,
          reason: 'The refusal must be visible, not behind the modal sheet.',
        );
      },
    );
  }

  testWidgets(
    'a new Find references after closing details excludes a removed reference',
    (t) async {
      await detail(t);
      await tap(t, find.byType(CloseButton));
      await t.runAsync(() => write(page, '<h1>No scripts</h1>'));
      await tap(t, find.text('Find references'));
      await settleUntil(t, find.text('Referencing pages'));
      for (
        var n = 0;
        n < 50 && find.text('No references found.').evaluate().isEmpty;
        n++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 40));
      }
      expect(find.text(page), findsNothing);
      expect(find.text('No references found.'), findsOneWidget);
    },
  );

  testWidgets(
    'a superseded run check cannot overwrite freshly inspected details',
    (t) async {
      final started = Completer<void>(),
          release = Completer<void>(),
          finished = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final parse = refs.parseHtml;
      refs = WorkspaceReferences(
        browser,
        parseHtml: (source, {required scriptsOnly}) async {
          final result = await parse(source, scriptsOnly: scriptsOnly);
          if (!scriptsOnly && source == linked('mid') && !started.isCompleted) {
            started.complete();
            await release.future;
            finished.complete();
          }
          return result;
        },
      );
      await t.runAsync(() => write('demo/mid.css', 'h1{color:grey}'));
      await detail(t);
      await t.runAsync(() => write(page, linked('mid')));
      await tap(t, find.text('Run offline'));
      for (var n = 0; n < 100 && !started.isCompleted; n++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 25));
      }
      expect(started.isCompleted, isTrue);
      await tap(t, find.byType(BackButton).last);
      await t.runAsync(() => write(page, linked('new')));
      await tap(t, find.byIcon(Icons.refresh));
      await settleUntil(t, find.text(page));
      await tap(t, find.text(page));
      await settleUntil(t, find.text('demo/new.css'));
      release.complete();
      for (var n = 0; n < 24; n++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await t.pump(const Duration(milliseconds: 30));
      }
      expect(finished.isCompleted, isTrue);
      expect(find.text('demo/mid.css'), findsNothing);
      expect(find.text('demo/new.css'), findsOneWidget);
      expect(find.text('Run just once'), findsNothing);
    },
  );
}
