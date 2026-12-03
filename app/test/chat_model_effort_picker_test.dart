import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/ui/chat_model_picker.dart';

void main() {
  const strings = Strings(false);
  final first = ModelConfig(
    id: ModelConfig.newId(),
    provider: ModelProvider.openai,
    name: 'First model',
    model: 'first',
    endpoint: 'https://api.openai.com/v1',
    protocol: ModelProtocol.responses,
    chatGptSubscription: true,
    registration: const ChatGptRegistration(
      issuer: 'https://auth.openai.com',
      subject: 'fixture',
      clientId: 'fixture-client',
      hostId: 'fixture-host',
    ),
  );
  final second = first.withModel('second', 'Second model');
  final apiKeyModel = modelPreset(ModelProvider.openai);
  final anchor = find.byKey(const ValueKey('chatModel'));

  Future<void> openModels(WidgetTester tester) async {
    await tester.tap(anchor);
    await tester.pumpAndSettle();
  }

  Future<List<MenuItemButton>> openEfforts(WidgetTester tester) async {
    await tester.tap(find.text(strings.get('effortTitle')));
    await tester.pumpAndSettle();
    return tester
        .widget<SubmenuButton>(find.byType(SubmenuButton))
        .menuChildren
        .cast<MenuItemButton>();
  }

  List<String?> labels(List<MenuItemButton> entries) =>
      entries.map((entry) => (entry.child as Text).data).toList();

  test('DeepSeek picker labels distinguish preset and catalog models', () {
    final flash = modelPreset(ModelProvider.deepseek);
    expect(flash.selectionName, 'DeepSeek Flash');
    final pro = flash.withModel('deepseek-v4-pro', 'DeepSeek-V4-Pro');
    expect(pro.selectionName, 'DeepSeek Pro');
    expect(pro.withModel(pro.model, 'My model').selectionName, 'My model');
  });

  testWidgets(
    'switching subscription models uses the new model catalog order and selection',
    (tester) async {
      var selected = first;
      final efforts = {first.model: 'deprecated', second.model: 'medium'};
      final catalogs = {
        first.model: CatalogModel(
          first.model,
          first.name,
          levels: const ['high', 'low'],
          defaultLevel: 'low',
        ),
        second.model: CatalogModel(
          second.model,
          second.name,
          levels: const ['medium', 'minimal'],
          defaultLevel: 'minimal',
        ),
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => ChatModelPicker(
                  models: [first, second],
                  selected: selected,
                  effort: efforts[selected.model],
                  metadata: catalogs[selected.model],
                  onSelect: (m) => setState(() => selected = m),
                  onEffort: (level) => setState(() {
                    if (level == null) {
                      efforts.remove(selected.model);
                    } else {
                      efforts[selected.model] = level;
                    }
                  }),
                  onCustom: () => fail('Unexpected custom effort'),
                  configure: () {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('deprecated'), findsNothing);
      await openModels(tester);
      for (final model in [first, second]) {
        final row = find.byKey(ValueKey('chatModel:${model.fingerprint}'));
        final label = tester.widget<Text>(
          find.descendant(of: row, matching: find.byType(Text)),
        );
        expect(label.data, model.name);
        expect(label.maxLines, 1);
      }
      final firstEntries = await openEfforts(tester);
      expect(labels(firstEntries), [
        '${strings.get('effortDefault')} · low',
        'high',
        'low',
      ]);
      expect(firstEntries.map((entry) => entry.trailingIcon != null), [
        true,
        false,
        false,
      ]);
      await tester.tap(find.text('high'));
      await tester.pumpAndSettle();
      expect(efforts[first.model], 'high');
      await openModels(tester);
      await tester.tap(find.byKey(ValueKey('chatModel:${second.fingerprint}')));
      await tester.pumpAndSettle();
      expect(selected.model, second.model);
      await openModels(tester);
      final secondEntries = await openEfforts(tester);
      expect(labels(secondEntries), [
        '${strings.get('effortDefault')} · minimal',
        'medium',
        'minimal',
      ]);
      expect(secondEntries.map((entry) => entry.trailingIcon != null), [
        false,
        true,
        false,
      ]);
    },
  );

  for (final model in [first, apiKeyModel]) {
    testWidgets(
      '${model.chatGptSubscription ? 'Unknown subscription' : 'API key'} retains custom effort',
      (tester) async {
        var customRequests = 0;
        final levels = model.chatGptSubscription ? <String>[] : ['low'];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: ChatModelPicker(
                  models: [model],
                  selected: model,
                  effort: 'local-value',
                  metadata: CatalogModel(
                    model.model,
                    model.name,
                    levels: levels,
                  ),
                  onSelect: (_) {},
                  onEffort: (_) {},
                  onCustom: () => customRequests++,
                  configure: () {},
                ),
              ),
            ),
          ),
        );
        await openModels(tester);
        final entries = await openEfforts(tester);
        expect(labels(entries), [
          strings.get('effortDefault'),
          ...levels,
          'local-value',
          strings.get('effortCustom'),
        ]);
        expect(entries[entries.length - 2].trailingIcon, isNotNull);
        await tester.tap(find.text(strings.get('effortCustom')));
        await tester.pumpAndSettle();
        expect(customRequests, 1);
      },
    );
  }

  testWidgets(
    'disabled subscription reasoning hides the submenu and obsolete effort label',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ChatModelPicker(
                models: [first],
                selected: first,
                effort: 'obsolete',
                metadata: CatalogModel(
                  first.model,
                  first.name,
                  thinking: false,
                ),
                onSelect: (_) {},
                onEffort: (_) {},
                onCustom: () {},
                configure: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('obsolete'), findsNothing);
      await openModels(tester);
      expect(find.byType(SubmenuButton), findsNothing);
      expect(find.text(strings.get('effortCustom')), findsNothing);
    },
  );
}
