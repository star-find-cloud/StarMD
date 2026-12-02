import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/models_page.dart';

class _RecordingRegistry extends ModelRegistry {
  _RecordingRegistry() : super(PreferencesStore(File('unused')));

  final presets = <ModelProvider>[];
  final rememberChoices = <bool>[];
  Completer<void>? pending;
  int cancellations = 0;

  @override
  Future<String> addPreset(ModelProvider provider) async {
    presets.add(provider);
    return 'test-preset';
  }

  @override
  Future<void> signInChatGpt({
    ModelConfig? expected,
    required bool remember,
    required Future<void> Function(Uri) openBrowser,
    VoidCallback? onAuthorized,
  }) async {
    expect(expected, isNull);
    rememberChoices.add(remember);
    final attempt = Completer<void>();
    pending = attempt;
    await openBrowser(Uri.https('auth.openai.com', '/api/accounts/authorize'));
    await attempt.future;
    onAuthorized?.call();
  }

  @override
  void cancelSignIn() {
    if (pending == null || pending!.isCompleted) return;
    cancellations++;
    pending!.completeError(const AppError(AppErrorCode.operationCancelled));
  }
}

void main() {
  const strings = Strings(false);
  const browser = MethodChannel('starmd/credentials');
  late _RecordingRegistry registry;
  late List<MethodCall> launches;

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.text(strings.get('connect')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('ChatGPT API'), findsOneWidget);
    expect(find.text(strings.get('chatGptSubscription')), findsOneWidget);
  }

  Future<void> boot(WidgetTester tester) async {
    registry = _RecordingRegistry();
    launches = [];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(browser, (call) async {
      launches.add(call);
      expect(call.method, 'openChatGptAuthorization');
      expect(call.arguments, 'https://auth.openai.com/api/accounts/authorize');
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(browser, null);
      registry.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelsPage(registry: registry)),
      ),
    );
    expect(find.text('Continue with ChatGPT'), findsNothing);
    await openMenu(tester);
  }

  // The progress indicator animates while sign-in is pending.
  Future<void> startSignIn(WidgetTester tester) async {
    await tester.tap(find.text(strings.get('chatGptSubscription')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  testWidgets('ChatGPT API keeps the API key preset path', (tester) async {
    await boot(tester);
    await tester.tap(find.text('ChatGPT API'));
    await tester.pumpAndSettle();
    expect(registry.presets, [ModelProvider.openai]);
    expect(registry.rememberChoices, isEmpty);
    expect(launches, isEmpty);
  }, skip: !Platform.isWindows);

  testWidgets(
    'one subscription tap opens the browser; cancellation allows a new attempt',
    (tester) async {
      await boot(tester);
      await startSignIn(tester);
      expect(registry.rememberChoices, [false]);
      expect(launches, hasLength(1));
      expect(registry.presets, isEmpty);
      await tester.tap(find.text(strings.get('cancel')));
      await tester.pumpAndSettle();
      expect(registry.cancellations, 1);
      await openMenu(tester);
      await startSignIn(tester);
      expect(registry.rememberChoices, [false, false]);
      expect(launches, hasLength(2));
      registry.pending!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
    skip: !Platform.isWindows,
  );

  testWidgets('remember device is explicit and the failed attempt can retry', (
    tester,
  ) async {
    await boot(tester);
    await tester.tap(find.text(strings.get('rememberCredential')));
    await tester.pump();
    await startSignIn(tester);
    expect(registry.rememberChoices, [true]);
    registry.pending!.completeError(
      const AppError(AppErrorCode.chatGptSignInFailed),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      find.text(strings.error(AppErrorCode.chatGptSignInFailed)),
      findsOneWidget,
    );
    await tester.tap(find.text(strings.get('chatGptRetry')));
    await tester.pump();
    expect(registry.rememberChoices, [true, true]);
    expect(launches, hasLength(2));
    registry.pending!.complete();
    await tester.pumpAndSettle();
    expect(registry.presets, isEmpty);
  }, skip: !Platform.isWindows);
}
