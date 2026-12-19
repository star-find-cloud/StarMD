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

  for (final narrow in [false, true]) {
    for (final approved in [false, true]) {
      testWidgets(
        'Dismissing a panel cancels a slow check on unchanged HTML, narrow=$narrow, approved=$approved',
        (t) async {
          final started = Completer<void>(),
              release = Completer<void>(),
              finished = Completer<void>();
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          final parse = refs.parseHtml;
          var hold = false;
          refs = WorkspaceReferences(
            browser,
            parseHtml: (source, {required scriptsOnly}) async {
              final result = await parse(source, scriptsOnly: scriptsOnly);
              if (hold && !scriptsOnly && !started.isCompleted) {
                started.complete();
                await release.future;
                finished.complete();
              }
              return result;
            },
          );
          await open(t, page, narrow: narrow);
          if (narrow) await tap(t, find.text('Local dependencies'));
          await settleUntil(t, find.text('demo/old.css'));
          hold = !approved;
          await tap(t, find.text('Run offline'));
          if (approved) {
            await settleUntil(t, find.text('Run just once').hitTestable());
            hold = true;
            await tap(t, find.text('Run just once'));
          }
          for (var i = 0; i < 90 && !started.isCompleted; i++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)),
            );
            await t.pump(const Duration(milliseconds: 35));
          }
          expect(started.isCompleted, isTrue);
          await tap(t, find.byType(CloseButton));
          await t.pumpAndSettle();
          await tap(t, find.text('Local dependencies'));
          await settleUntil(t, find.text('demo/old.css').hitTestable());
          release.complete();
          for (var i = 0; i < 20; i++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)),
            );
            await t.pump(const Duration(milliseconds: 35));
          }
          expect(finished.isCompleted, isTrue);
          expect(find.byType(OfflineHtmlPage), findsNothing);
          expect(find.text('Run just once'), findsNothing);
          expect(
            find.text(Strings(false).get('offlineHtmlDependenciesChanged')),
            findsNothing,
          );
          await tap(t, find.text('Run offline'));
          await settleUntil(t, find.text('Run just once').hitTestable());
          await tap(t, find.text('Cancel'));
          expect(find.byType(OfflineHtmlPage), findsNothing);
        },
      );
    }
  }
}
