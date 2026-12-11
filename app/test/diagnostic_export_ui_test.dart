import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/diagnostics/diagnostic_log.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

const _channel = MethodChannel('starmd/diagnostics');

void main() {
  testWidgets('Android export can cancel and retry after a failure', (
    tester,
  ) async {
    await _openSettings(
      tester,
      platform: TargetPlatform.android,
      malformedPreferences: true,
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    final requests = <Completer<bool>>[];
    final contents = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) {
      expect(call.method, 'exportDiagnosticLog');
      contents.add(call.arguments as String);
      final reply = Completer<bool>();
      requests.add(reply);
      return reply.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final export = find.text('Export diagnostic log');
    final progress = find.byWidgetPredicate(
      (widget) =>
          widget is CircularProgressIndicator &&
          widget.semanticsLabel == 'Exporting diagnostic log',
    );
    await tester.runAsync(() => tester.tap(export));
    await _until(tester, () => requests.length == 1);
    expect(
      contents.single,
      contains('stage=startup errorCode=preferencesIncompatible'),
    );
    expect(contents.single, isNot(contains('private test data')));
    expect(progress, findsOneWidget);
    await tester.tap(export);
    await tester.pump();
    expect(requests, hasLength(1));

    requests[0].complete(false);
    await _until(tester, () => progress.evaluate().isEmpty);
    expect(find.byType(SnackBar), findsNothing);

    await tester.runAsync(() => tester.tap(export));
    await _until(tester, () => requests.length == 2);
    requests[1].completeError(
      PlatformException(code: 'diagnostic_export_failed', message: 'secret'),
    );
    await _until(tester, () => progress.evaluate().isEmpty);
    expect(
      find.text('Could not save the diagnostic log. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('secret'), findsNothing);
    await _expireSnackBar(tester);

    await tester.runAsync(() => tester.tap(export));
    await _until(tester, () => requests.length == 3);
    expect(contents.last, contains('stage=export errorCode=storageFailed'));
    expect(contents.last, isNot(contains('secret')));
    requests[2].complete(true);
    await _until(tester, () => progress.evaluate().isEmpty);
    expect(find.text('Diagnostic log saved.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Android row and its feedback localize in dark mode', (
    tester,
  ) async {
    await _openSettings(tester, platform: TargetPlatform.android, dark: true);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final export = find.text('导出诊断日志');
    expect(Theme.of(tester.element(export)).brightness, Brightness.dark);
    await tester.runAsync(() => tester.tap(export));
    await _until(tester, () => find.text('诊断日志已保存。').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows settings omit diagnostic export', (tester) async {
    await _openSettings(tester, platform: TargetPlatform.windows);
    expect(find.text('Export diagnostic log'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

Future<void> _openSettings(
  WidgetTester tester, {
  required TargetPlatform platform,
  bool dark = false,
  bool malformedPreferences = false,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
  addTearDown(fixture.dispose);
  final log = DiagnosticLog(fixture.container);
  await tester.runAsync(() async {
    if (dark || malformedPreferences) {
      final manager = WorkspaceManager(fixture.store);
      final file = File('${manager.managed.path}/preferences.json');
      if (malformedPreferences) {
        await file.parent.create(recursive: true);
        await file.writeAsString('private test data');
      } else {
        final settings = PreferencesStore(file);
        await settings.load();
        await settings.save(Preferences(dark: true, language: 'zh'));
      }
    }
    await tester.pumpWidget(StarMdApp(store: fixture.store, diagnostics: log));
  });
  final settingsTab = find.text(dark ? '我的' : 'Me').hitTestable();
  await _until(
    tester,
    () =>
        settingsTab.evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  if (malformedPreferences) {
    expect(find.byType(SnackBar), findsOneWidget);
    await _expireSnackBar(tester);
    expect(find.byType(SnackBar), findsNothing);
  }
  await tester.tap(settingsTab);
  await tester.pumpAndSettle();
  expect(find.text(dark ? '偏好设置' : 'Preferences'), findsOneWidget);
  final about = find.text(dark ? '关于' : 'About');
  expect(about, findsOneWidget);
  final manifest = File('pubspec.yaml').readAsStringSync();
  final version = RegExp(
    r'^version:\s*(\S+)',
    multiLine: true,
  ).firstMatch(manifest)![1]!;
  expect(
    find.descendant(
      of: find.ancestor(of: about, matching: find.byType(InkWell)).first,
      matching: find.text(version),
    ),
    findsOneWidget,
  );
}

Future<void> _expireSnackBar(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  const interval = Duration(milliseconds: 30);
  for (var attempts = 0; attempts < 100; attempts++) {
    await tester.runAsync(() => Future<void>.delayed(interval));
    await tester.pump(interval);
    if (done()) return;
  }
  fail('Diagnostic export UI did not settle');
}
