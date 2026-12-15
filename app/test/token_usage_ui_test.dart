import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';
import 'package:starmd/ui/models_page.dart';

import 'support/isolated_workspace.dart';

class _Models extends ModelRegistry {
  _Models() : super(PreferencesStore(File('unused')));

  @override
  final value = Preferences(
    models: [
      modelPreset(ModelProvider.deepseek).withModel('Atlas', 'Atlas'),
      modelPreset(ModelProvider.openai).withModel('Lumen', 'Lumen'),
    ],
  );

  @override
  bool isAuthorized(ModelConfig config) => true;
}

class _Responder implements ChatResponder {
  const _Responder({this.unknown = false, this.read = false});
  final bool unknown, read;

  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancellation,
    void Function(String) onDelta,
  ) async {
    final report = cancellation.beginUsage(1024);
    if (unknown) return const ChatReply('The ferry leaves at dawn.');
    report({
      'prompt_tokens': 100,
      'completion_tokens': 20,
      'total_tokens': 120,
      'prompt_cache_hit_tokens': 30,
      'completion_tokens_details': {'reasoning_tokens': 10},
    });
    if (read) {
      cancellation.recordTool(read: true, repeated: false);
      cancellation.beginUsage(2048)({
        'prompt_tokens': 200,
        'completion_tokens': 50,
        'total_tokens': 250,
        'prompt_cache_hit_tokens': 50,
        'completion_tokens_details': {'reasoning_tokens': 15},
      });
    }
    return const ChatReply('It reaches the island at noon.');
  }
}

Future<ChatSession> _pastConversation(
  ModelConfig atlas,
  ModelConfig lumen,
) async {
  final chat = ChatSession('workspace');
  addTearDown(chat.dispose);
  for (final model in [atlas, atlas, lumen]) {
    chat.draft.text = 'Island map';
    await chat.send(model, const _Responder());
  }
  // Simulate a conversation crossing midnight, without relying on the host clock.
  final data = chat.toHistoryJson();
  for (final (i, turn) in (data['turns'] as List).indexed) {
    final at = DateTime(2025, 2, 3, 23, 59 + i).toUtc().toIso8601String();
    turn['at'] = at;
    turn['usage'].single['at'] = at;
  }
  return ChatSession.fromHistoryJson(data);
}

void main() => tokenUsageUiTests();

void tokenUsageUiTests() {
  testWidgets('Me opens retained request totals inside LLM management', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(390, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final history = ChatHistoryStore(
      Directory('${fixture.container.path}/history'),
    );
    final chat = ChatSession(fixture.store.root.absolute.path)
      ..draft.text = '比较两个版本';
    addTearDown(chat.dispose);
    await chat.send(
      modelPreset(ModelProvider.deepseek),
      const _Responder(read: true),
    );
    await tester.runAsync(() async {
      await history.load();
      await history.save([chat.toHistoryJson()]);
    });
    final boundary = GlobalKey();
    await tester.runAsync(
      () => tester.pumpWidget(
        Center(
          child: SizedBox(
            width: 390,
            height: 840,
            child: RepaintBoundary(
              key: boundary,
              child: StarMdApp(store: fixture.store, chatHistoryStore: history),
            ),
          ),
        ),
      ),
    );
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (finder.evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
      expect(finder, findsWidgets);
      await tester.pump(const Duration(milliseconds: 350));
    }

    for (final label in ['我的', 'LLM 模型管理', 'Token 用量']) {
      final target = find.text(label);
      await waitFor(target);
      if (label == 'Token 用量') {
        expect(find.byType(ModelsPage), findsOneWidget);
        await _capture(tester, boundary, 'management');
      } else {
        expect(find.byKey(const ValueKey('usage-summary')), findsNothing);
      }
      await tester.ensureVisible(target.last);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.runAsync(() => tester.tap(target.last));
      await tester.pump();
    }
    await waitFor(find.textContaining('370 Token'));
    expect(find.textContaining('2 次请求'), findsOneWidget);
    await _capture(tester, boundary, 'restored');
    await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
  });

  for (final zh in [false, true]) {
    final scenario = zh ? 'zh-dark-narrow' : 'en-light-wide';
    testWidgets('reply usage, history filters and estimate ($scenario)', (
      tester,
    ) async {
      final size = zh ? const Size(360, 800) : const Size(1040, 800);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final models = _Models();
      addTearDown(models.dispose);
      final [atlas, lumen] = models.value.models;
      final chat = ChatSession('workspace')..draft.text = 'Ferry schedule';
      addTearDown(chat.dispose);
      await chat.send(lumen, const _Responder(unknown: true));
      chat.chooseModel(atlas, null);
      chat.draft.text = 'When does it arrive?';
      final captureKey = GlobalKey();
      Future<void> render(Widget body) async {
        await tester.pumpWidget(
          Center(
            child: SizedBox.fromSize(
              size: size,
              child: RepaintBoundary(
                key: captureKey,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  locale: Locale(zh ? 'zh' : 'en'),
                  supportedLocales: const [Locale('en'), Locale('zh')],
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  theme: ThemeData(
                    brightness: zh ? Brightness.dark : Brightness.light,
                  ),
                  home: Scaffold(body: body),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> capture(String stage) =>
          _capture(tester, captureKey, '$scenario-$stage');

      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Finder key(String name) => find.byKey(ValueKey('usage-$name'));
      Future<void> choose(String name, String value) async {
        await tap(key(name));
        await tap(find.text(value).hitTestable());
      }

      await render(
        ChatPage(
          session: chat,
          models: models,
          responder: const _Responder(read: true),
          configure: () {},
          switchFolder: (_, {composer}) {},
        ),
      );
      expect(
        find.textContaining(zh ? 'Token 未知' : 'Tokens unknown'),
        findsOneWidget,
      );
      await tap(find.byKey(const ValueKey('chatSend')));
      expect(chat.turns, hasLength(2));
      expect(
        find.text(
          zh
              ? '370 Token · 2 次请求 · 1 次工具调用'
              : '370 tokens · 2 requests · 1 tool call',
        ),
        findsOneWidget,
      );
      await capture('replies');
      await tap(find.byKey(ValueKey(('usage-turn', chat.turns.last))));
      expect(find.text(zh ? '输入 300' : 'Input 300'), findsWidgets);
      expect(find.text(zh ? '输出 70' : 'Output 70'), findsWidgets);
      expect(find.text(zh ? '缓存命中 80' : 'Cache hits 80'), findsWidgets);
      expect(find.text(zh ? '推理 25' : 'Reasoning 25'), findsWidgets);
      expect(find.text(zh ? '读取请求 1' : 'Read requests 1'), findsWidgets);
      expect(
        find.textContaining(zh ? '已知 370 Token' : '370 known tokens'),
        findsOneWidget,
      );
      await capture('details');
      final details = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(ListView),
      );
      await tester.drag(details, const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(zh ? '120 Token' : '120 tokens'),
        findsOneWidget,
      );
      expect(
        find.textContaining(zh ? '250 Token' : '250 tokens'),
        findsOneWidget,
      );
      await tap(find.byType(CloseButton));

      final past = await _pastConversation(atlas, lumen);
      addTearDown(past.dispose);
      await render(ModelsPage(registry: models, sessions: [chat, past]));
      await tap(key('summary'));
      expect(
        find.textContaining(zh ? '已知 730 Token' : '730 known tokens'),
        findsOneWidget,
      );
      expect(key('input-rate'), findsNothing);
      await capture('summary');
      await choose('model', 'Lumen');
      expect(
        find.text(
          zh ? '用量不完整，无法试算。' : 'Cannot estimate with incomplete usage.',
        ),
        findsOneWidget,
      );
      expect(key('input-rate'), findsNothing);
      await choose('model', 'Atlas');
      expect(
        find.textContaining(zh ? '610 Token' : '610 tokens'),
        findsOneWidget,
      );
      await choose('session', past.title);
      expect(
        find.textContaining(zh ? '240 Token' : '240 tokens'),
        findsOneWidget,
      );
      final locale = MaterialLocalizations.of(tester.element(key('date')));
      await choose('date', locale.formatCompactDate(DateTime(2025, 2, 3)));
      expect(
        find.textContaining(zh ? '120 Token' : '120 tokens'),
        findsOneWidget,
      );
      for (final (kind, rate) in [
        ('input', '2'),
        ('cached', '0.5'),
        ('output', '5'),
      ]) {
        final field = key('$kind-rate');
        await tester.ensureVisible(field);
        await tester.enterText(field, rate);
        await tester.pumpAndSettle();
      }
      // 70 uncached inputs, 30 cached and 20 outputs. Reasoning is included.
      final estimate = key('estimate');
      expect(tester.widget<Text>(estimate).data, contains('0.000255'));
      await tester.ensureVisible(estimate);
      await tester.pumpAndSettle();
      await capture('estimate');
      await tester.enterText(key('output-rate'), '-1');
      await tester.pumpAndSettle();
      final error = find.text(zh ? '请输入非负单价。' : 'Enter a non-negative price.');
      expect(error, findsOneWidget);
      expect(find.textContaining('0.000255'), findsNothing);
      await tester.ensureVisible(error);
      await tester.pumpAndSettle();
      await capture('invalid-rate');
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String stage) async {
  final evidence = Platform.environment['STARMDS_EVIDENCE'];
  if (evidence == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final image = await boundary.toImage();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$evidence/usage-$stage.png')
          .writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
