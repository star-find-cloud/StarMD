import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/ui/html_reference_picker.dart';

class Store extends DocumentStore {
  Store() : super(Directory.systemTemp, WorkspaceQueue());
  Completer<void>? gate;
  @override
  Future<DirectoryPage> listDirectory(
    String relative, {
    bool Function(String absolutePath)? excludeDirectory,
  }) async {
    if (relative == 'prototype' && gate != null) await gate!.future;
    if (relative.isEmpty) {
      return DirectoryPage(['prototype', 'mobile'], [], false);
    }
    return DirectoryPage([], [], false, resourceFiles: ['$relative/seat.html']);
  }
}

Finder key(String label) => find.byKey(ValueKey('html-reference-$label'));
void main() {
  Future<Store> open(
    WidgetTester t, {
    bool slow = false,
    bool small = false,
  }) async {
    final store = Store();
    final browser = WorkspaceBrowser(store);
    addTearDown(browser.dispose);
    for (final dir in ['', 'prototype', 'mobile']) {
      await browser.load(dir);
    }
    if (slow) store.gate = Completer<void>();
    await t.binding.setSurfaceSize(
      small ? const Size(390, 640) : const Size(1260, 800),
    );
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          platform: small ? TargetPlatform.android : TargetPlatform.windows,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                htmlReferencePickerRoute(
                  context,
                  browser: browser,
                  document: 'requirements/a.md',
                  initialDirectory: 'prototype',
                  initialSelection: 'prototype/seat.html',
                ),
              ),
              child: const Text('show'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('show'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    return store;
  }

  for (final slow in [false, true]) {
    testWidgets('explicit selection wins over initial folder (slow=$slow)', (
      t,
    ) async {
      final store = await open(t, slow: slow);
      final folder = key('directory:mobile').hitTestable();
      final fromTree = key('tree:mobile').hitTestable();
      final choice = key('file:mobile/seat.html').hitTestable();
      final preview = key('preview');
      if (slow && folder.evaluate().isEmpty && fromTree.evaluate().isEmpty) {
        store.gate!.complete();
        await t.pumpAndSettle();
      }
      await t.tap(folder.evaluate().isEmpty ? fromTree : folder);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      await t.tap(choice);
      await t.pump();
      expect(t.widget<Text>(preview).data, '![[../mobile/seat.html]]');
      if (slow && !store.gate!.isCompleted) store.gate!.complete();
      await t.pumpAndSettle();
      expect(t.widget<Text>(preview).data, '![[../mobile/seat.html]]');
    });
  }
  testWidgets('compact keyboard leaves room for a result and the action', (
    t,
  ) async {
    await open(t, small: true);
    await t.tap(key('search'));
    await t.enterText(key('search'), 'seat');
    await t.pumpAndSettle();
    expect(key('file:mobile/seat.html').hitTestable(), findsOneWidget);
    t.view.viewInsets = FakeViewPadding(bottom: 320 * t.view.devicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(ListTile).hitTestable(), findsWidgets);
    expect(key('apply').hitTestable(), findsOneWidget);
  });
}
