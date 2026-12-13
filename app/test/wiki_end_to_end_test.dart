import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import 'support/isolated_workspace.dart';
import 'wiki_review_test.dart' show wikiTap, wikiUiStep;
import 'wiki_workspace_test.dart' show wikiTestGit;

class _WikiModel extends ModelHttpTransport {
  var rounds = 0;
  String session = '';
  bool privateContentSent = false;
  List<String> firstTools = [];
  @override
  Future<ModelTurn> sendTurn({
    String? effort,
    ChatGptEvidence? evidence,
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    int? outputTokens,
  }) async {
    privateContentSent |= jsonEncode(messages).contains('PRIVATE RULE TEXT');
    ModelTurn call(String name, Map args) => ModelTurn(
      '',
      calls: [ModelToolCall('w$rounds', name, jsonEncode(args))],
    );
    switch (++rounds) {
      case 1:
        firstTools = tools.map((t) => t.name).toList();
        return call('wiki_merge_prepare', {});
      case 2:
        session = jsonDecode(messages.last['content'] as String)['session'];
        return call('wiki_merge_conflicts', {'session': session});
      case 3:
        final row = jsonDecode(messages.last['content'] as String);
        return call('wiki_merge_propose', {
          'session': session,
          'record': row['record'],
          'choice': 'theirs',
          'reason': 'Use incoming duration',
        });
      default:
        return const ModelTurn('Ready for review.');
    }
  }
}

void wikiEndToEnd() {
  testWidgets(
    'register a paragraph, merge two clones through chat review, then synchronize again',
    (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(1100, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final f = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(f.dispose);
      final repo = f.store.root, private = WorkspaceManager(f.store).managed;
      final ours = WikiWorkspace(f.store, private);
      final clone = Directory('${f.container.path}/peer');
      late WikiWorkspace peer;
      final model = _WikiModel();
      await tester.runAsync(() async {
        await wikiTestGit(repo, ['init', '-b', 'main']);
        await File('${repo.path}/rules.md')
            .writeAsString('# Rules\n\nThree turns.\n\nPRIVATE RULE TEXT');
        await wikiTestGit(repo, ['add', 'rules.md']);
        await wikiTestGit(repo, ['commit', '-m', 'rules']);
        final registry = ModelRegistry(
          PreferencesStore(File('${private.path}/preferences.json')),
        );
        await registry.load();
        await registry.put(
          ModelConfig(
            id: ModelConfig.newId(),
            provider: ModelProvider.custom,
            name: 'Wiki fixture',
            model: 'synthetic',
            endpoint: 'https://example.invalid/v1',
            protocol: ModelProtocol.chatCompletions,
          ),
        );
        registry.dispose();
      });
      Future<void> tap(String label) => wikiTap(tester, find.text(label));
      Future<void> back() => wikiUiStep(tester, tester.pageBack);
      await wikiUiStep(
        tester,
        () =>
            tester.pumpWidget(StarMdApp(store: f.store, modelTransport: model)),
      );
      await tap('AI');
      await tap('Wiki knowledge base');
      await tap('Register relation');
      await tap('rules.md');
      await tap('Three turns.');
      for (final (i, text) in ['Potion', 'Duration', 'base'].indexed) {
        await tester.enterText(find.byType(TextField).at(i), text);
      }
      await tap('Confirm');
      await back();
      late WikiRelation original;
      WikiRelation change(String id, String claim) => WikiRelation(
        id,
        original.concept,
        original.path,
        original.digest,
        claim,
        facet: original.facet,
        headingPath: original.headingPath,
      );
      await tester.runAsync(() async {
        original = (await ours.relations()).single;
        await wikiTestGit(repo, ['add', wikiSnapshotPath]);
        await wikiTestGit(repo, ['commit', '-m', 'registered']);
        await wikiTestGit(f.container, ['clone', repo.path, clone.path]);
        peer = WikiWorkspace(DocumentStore(clone, WorkspaceQueue()), private);
        await ours.edit(original, change(original.id, '20'));
        await peer.edit(original, change(original.id, '30'));
        await wikiTestGit(repo, ['commit', '-am', 'ours']);
        await wikiTestGit(clone, ['commit', '-am', 'peer']);
        await wikiTestGit(repo, ['fetch', clone.path, 'main']);
        await wikiTestGit(repo, ['merge', 'FETCH_HEAD'], conflict: true);
      });
      await tap('Me');
      await tap('LLM model management');
      await tap('Custom');
      await tap('Authorization');
      await tester.enterText(
        find.byKey(const ValueKey('modelApiKey')),
        'synthetic',
      );
      await tap('Confirm');
      await back();
      await tap('AI');
      await wikiTap(tester, find.byKey(const ValueKey('chatContext')));
      await tap('Share the current Wiki merge with the model');
      await tester.enterText(
        find.byKey(const ValueKey('chatInput')),
        'Review the Wiki merge',
      );
      await wikiTap(tester, find.byKey(const ValueKey('chatSend')));
      await tap('Review Wiki merge');
      await wikiTap(tester, find.textContaining('Use suggestion'));
      await tap('Apply and stage the result');
      expect(model.rounds, 4);
      expect(model.privateContentSent, isFalse);
      expect(
        model.firstTools,
        containsAll([
          'wiki_merge_prepare',
          'wiki_merge_conflicts',
          'wiki_merge_propose',
        ]),
      );
      for (
        var i = 0;
        i < 20 && find.text('Merge applied and staged').evaluate().isEmpty;
        i++
      ) {
        await wikiUiStep(tester, () async {});
      }
      expect(
        find.text('Merge applied and staged'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      await back();
      await tester.runAsync(() async {
        expect((await ours.relations()).single.claim, '30');
        expect(await wikiTestGit(repo, ['ls-files', '-u']), isEmpty);
        await wikiTestGit(repo, ['commit', '-m', 'first merge']);
        expect(
          (await wikiTestGit(repo, [
            'rev-list',
            '--parents',
            '-1',
            'HEAD',
          ])).split(' ').length,
          3,
        );
        await wikiTestGit(clone, ['pull', '--ff-only', repo.path, 'main']);
        await ours.edit(null, change('more', 'local addition'));
        await peer.edit(null, change('later', 'late addition'));
        await wikiTestGit(repo, ['commit', '-am', 'second local']);
        await wikiTestGit(clone, ['commit', '-am', 'second peer']);
        await wikiTestGit(repo, ['fetch', clone.path, 'main']);
        await wikiTestGit(repo, ['merge', 'FETCH_HEAD'], conflict: true);
      });
      await tap('AI');
      await tap('Wiki knowledge base');
      await tap('Review Wiki merge');
      await tap('Apply and stage the result');
      await tester.runAsync(() async {
        await wikiTestGit(repo, ['commit', '-m', 'second merge']);
        await wikiTestGit(clone, ['pull', '--ff-only', repo.path, 'main']);
        expect(
          (await peer.relations()).map((r) => r.claim),
          unorderedEquals(['30', 'local addition', 'late addition']),
        );
        final db = await WikiStore.open(
          File('${clone.path}/$wikiSnapshotPath'),
        );
        try {
          final h = WikiHistory(db);
          expect(h.revision(h.head).second, isNotNull);
        } finally {
          db.close();
        }
        expect(await wikiTestGit(clone, ['status', '--porcelain']), isEmpty);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

void main() {
  wikiEndToEnd();
}
