import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/ui/chat_folder_dialog.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';
import 'support/widget_chat_history_store.dart';

typedef _ScriptedStep = List<(String, Map<String, Object?>)> Function(
  int turnIndex,
  int roundInTurn,
  List<Map<String, Object?>> messages,
);

class _MemoryCredentialStore implements SecureCredentialStore {
  final _data = <String, Uint8List>{};
  @override
  Future<Uint8List?> read(String reference) async => _data[reference];
  @override
  Future<void> write(String reference, Uint8List bytes) async {
    _data[reference] = bytes;
  }

  @override
  Future<void> delete(String reference) async {
    _data.remove(reference);
  }
}

class _ScriptedTransport extends ModelHttpTransport {
  _ScriptedTransport(this.script);
  final _ScriptedStep script;
  final recordedMessages = <List<Map<String, Object?>>>[];
  final recordedTools = <Set<String>>[];
  final toolOutputsByTurn = <int, List<Map<String, dynamic>>>{};
  int _turnIndex = -1;
  int _roundInTurn = 0;

  @override
  Future<ModelTurn> sendTurn({
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    ChatGptEvidence? evidence,
    String? effort,
    int? outputTokens,
  }) async {
    final hasToolTail = messages.last['role'] == 'tool';
    if (!hasToolTail) {
      _turnIndex++;
      _roundInTurn = 0;
    } else {
      _roundInTurn++;
      final outputs = <Map<String, dynamic>>[];
      for (var i = messages.length - 1; i >= 0; i--) {
        if (messages[i]['role'] != 'tool') break;
        outputs.insert(
          0,
          jsonDecode(messages[i]['content'] as String) as Map<String, dynamic>,
        );
      }
      (toolOutputsByTurn[_turnIndex] ??= []).addAll(outputs);
    }
    recordedMessages.add(
      messages.map((m) => Map<String, Object?>.of(m)).toList(),
    );
    recordedTools.add(tools.map((t) => t.name).toSet());

    final callsToEmit = script(_turnIndex, _roundInTurn, messages);
    if (callsToEmit.isEmpty) {
      return ModelTurn('Turn $_turnIndex complete.');
    }
    final calls = [
      for (final (i, item) in callsToEmit.indexed)
        ModelToolCall(
          'call_${_turnIndex}_${_roundInTurn}_$i',
          item.$1,
          jsonEncode(item.$2),
        ),
    ];
    return ModelTurn(
      '',
      calls: calls,
      continuation: [
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [for (final c in calls) c.chatItem],
        },
      ],
    );
  }
}

void independentAiDirectoryUiTests() {
  Future<void> pumpFrame(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 35));
      await tester.pump(const Duration(milliseconds: 250));
    });
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() predicate,
    String description,
  ) async {
    for (var i = 0; i < 140; i++) {
      await pumpFrame(tester);
      if (predicate()) return;
    }
    fail('Timed out waiting for $description');
  }

  Future<void> tapHit(WidgetTester tester, Finder finder) async {
    await waitUntil(
      tester,
      () => finder.hitTestable().evaluate().isNotEmpty,
      '$finder',
    );
    await tester.runAsync(() => tester.tap(finder.hitTestable().first));
    await pumpFrame(tester);
  }

  Future<void> configureWorkspaceModel(
    IsolatedWorkspace fixture, {
    String language = 'zh',
    bool autoSave = false,
    bool dark = false,
  }) async {
    final manager = WorkspaceManager(fixture.store);
    final registry = ModelRegistry(
      PreferencesStore(File(p.join(manager.managed.path, 'preferences.json'))),
    );
    await registry.load();
    await registry.addPreset(ModelProvider.deepseek);
    await registry.setDisplay(
      language: language,
      autoSave: autoSave,
      dark: dark,
    );
    registry.dispose();
  }

  testWidgets(
    '3.1 Original user scenario: empty doc/设计文档 creates two sibling folders in one request and reveals empty folders in MD tree',
    (tester) async {
      const strings = Strings(true);
      tester.view.physicalSize = const Size(
        390,
        844,
      ); // Also covers narrow layout + zh i18n
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('doc');
        await fixture.store.createDirectory('doc/设计文档');
        await configureWorkspaceModel(fixture, language: 'zh', dark: false);
      });

      final transport = _ScriptedTransport((turn, round, _) {
        if (turn == 0 && round == 0) {
          return const [
            ('create_directory', {'path': 'doc/设计文档/地图子类设计'}),
            ('create_directory', {'path': 'doc/设计文档/敌怪子类设计'}),
          ];
        }
        return const [];
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );

      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);

      await tapHit(tester, find.text('AI'));
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI tab ready',
      );
      await tester.runAsync(
        () => chatWidget().models.authorize(
          chatWidget().models.selected!,
          'synthetic-key',
          remember: false,
        ),
      );

      // Select doc/设计文档 (which has zero Markdown files) via ChatFolderDialog
      await tapHit(tester, find.byKey(const ValueKey('chatContext')));
      await tapHit(tester, find.text(strings.get('chatFolder')));
      expect(find.text(strings.get('chatFolderNote')), findsOneWidget);
      await tapHit(
        tester,
        find.byTooltip(
          strings.get('chatExpandFolder').replaceAll('{folder}', 'doc'),
        ),
      );
      await tapHit(
        tester,
        find.descendant(
          of: find.byType(ChatFolderDialog),
          matching: find.text('设计文档'),
        ),
      );
      await waitUntil(
        tester,
        () => chatWidget().session.folder == 'doc/设计文档',
        'doc/设计文档 selected',
      );

      chatWidget().session.draft.text = '新增地图子类设计和敌怪子类设计两个同级目录';
      await waitUntil(
        tester,
        () =>
            tester
                .widget<IconButton>(find.byKey(const ValueKey('chatSend')))
                .onPressed !=
            null,
        'send enabled',
      );
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));

      await waitUntil(tester, () {
        expect(find.byType(AlertDialog), findsNothing);
        return chatWidget().session.turns.length == 1 &&
            !chatWidget().session.sending;
      }, 'turn finished without confirmation dialog');

      expect(chatWidget().session.turns.single.state, ChatTurnState.complete);
      for (final sub in ['地图子类设计', '敌怪子类设计']) {
        expect(
          Directory(p.join(fixture.store.root.path, 'doc', '设计文档', sub))
              .existsSync(),
          isTrue,
        );
      }

      // Switch to MD tab and verify empty directories are immediately auto-revealed in file tree
      await tapHit(tester, find.text('MD'));
      await waitUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('directory:doc/设计文档/地图子类设计'))
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(const ValueKey('directory:doc/设计文档/敌怪子类设计'))
                .evaluate()
                .isNotEmpty,
        'created empty sibling folders visible in MD tree',
      );

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '3.2 & 3.3 Rename and move multi-level directory preserve dirty editor buffer, undo history, binary files, draft backup, attachments, and next-turn access',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      const savedDiskText = '# Saved Heading\nOriginal body.\n';
      const pngBytes = [137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4];

      await tester.runAsync(() async {
        await fixture.store.createDirectory('doc');
        await fixture.store.createDirectory('doc/alpha');
        await fixture.store.createDirectory('doc/alpha/sub');
        await fixture.store.import(
          'doc/alpha/sub/note.md',
          utf8.encode(savedDiskText),
        );
        await File(
          p.join(fixture.store.root.path, 'doc', 'alpha', 'sub', 'map.png'),
        ).writeAsBytes(pngBytes);
        await configureWorkspaceModel(fixture, language: 'en', autoSave: false);
      });

      final transport = _ScriptedTransport((turn, round, _) {
        if (turn == 0 && round == 0) {
          return const [
            ('create_directory', {'path': 'archive'}),
            ('rename_directory', {'path': 'doc/alpha', 'new_name': 'beta'}),
            ('move_directory', {'path': 'doc/beta', 'destination': 'beta'}),
            ('move_directory', {'path': 'beta', 'destination': 'archive/beta'}),
          ];
        }
        if (turn == 1 && round == 0) {
          return const [
            ('read_markdown', {'path': 'archive/beta/sub/note.md'}),
            ('read_markdown', {'path': 'doc/alpha/sub/note.md'}),
          ];
        }
        return const [];
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );

      // Open doc/alpha/sub/note.md in editor and create unsaved edit + undo history
      await waitUntil(
        tester,
        () => find.byKey(const ValueKey('directory:doc')).evaluate().isNotEmpty,
        'MD tree loaded',
      );
      await tapHit(tester, find.byKey(const ValueKey('directory:doc')));
      await tapHit(tester, find.byKey(const ValueKey('directory:doc/alpha')));
      await tapHit(
        tester,
        find.byKey(const ValueKey('directory:doc/alpha/sub')),
      );
      await tapHit(
        tester,
        find.byKey(const ValueKey('document:doc/alpha/sub/note.md')),
      );
      await waitUntil(
        tester,
        () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
        'editor opened',
      );

      final editorWidget = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      final liveCtrl = editorWidget.controller;
      await tester.runAsync(() async {
        liveCtrl.source.selection = TextSelection.collapsed(
          offset: liveCtrl.source.text.length,
        );
        expect(
          liveCtrl.input.command(
            const live.InsertText('Unsaved draft line.\n'),
          ),
          isTrue,
        );
      });
      await pumpFrame(tester);
      final session = liveCtrl.source.session;
      expect(session.dirty, isTrue);
      final dirtyText = session.text;

      // Return to AI tab, authorize workspace root, attach dirty document
      await tapHit(tester, find.byIcon(Icons.arrow_back));
      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI tab ready',
      );
      await tester.runAsync(
        () => chatWidget().models.authorize(
          chatWidget().models.selected!,
          'synthetic-key',
          remember: false,
        ),
      );
      chatWidget().session.chooseFolder('');
      chatWidget().session.attach('doc/alpha/sub/note.md');
      await pumpFrame(tester);

      // Turn 1: rename -> move to root -> move to archive/beta
      chatWidget().session.draft.text = 'Rename and move alpha to archive/beta';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(tester, () {
        expect(find.byType(AlertDialog), findsNothing);
        return chatWidget().session.turns.length == 1 &&
            !chatWidget().session.sending;
      }, 'Turn 1 completed without dialog');
      expect(chatWidget().session.turns.first.state, ChatTurnState.complete);

      // Check disk: not auto-saved, non-md bytes intact, old paths removed
      final movedMd = File(
        p.join(fixture.store.root.path, 'archive', 'beta', 'sub', 'note.md'),
      );
      final movedPng = File(
        p.join(fixture.store.root.path, 'archive', 'beta', 'sub', 'map.png'),
      );
      expect(movedMd.readAsStringSync(), savedDiskText);
      expect(movedPng.readAsBytesSync(), pngBytes);
      expect(
        Directory(p.join(fixture.store.root.path, 'doc', 'alpha')).existsSync(),
        isFalse,
      );
      expect(
        Directory(p.join(fixture.store.root.path, 'beta')).existsSync(),
        isFalse,
      );

      // Check session, attachment, editing backup, and undo history
      expect(session.path, 'archive/beta/sub/note.md');
      expect(session.dirty, isTrue);
      expect(session.text, dirtyText);
      expect(chatWidget().session.references, ['archive/beta/sub/note.md']);

      final manager = WorkspaceManager(fixture.store);
      final copies = (await tester.runAsync(
        () => privateBackups(manager.managed),
      ))!;
      expect(copies.single, (
        path: 'archive/beta/sub/note.md',
        kind: 'editing',
        text: dirtyText,
      ));

      // Turn 2: verify new path is readable and old path is rejected
      await waitUntil(
        tester,
        () => chatWidget().session.index.contains('archive/beta/sub/note.md'),
        'workspace index updated to new path',
      );
      chatWidget().session.draft.text = 'Read new and old paths';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () =>
            chatWidget().session.turns.length == 2 &&
            !chatWidget().session.sending,
        'Turn 2 completed',
      );
      expect(chatWidget().session.turns.last.state, ChatTurnState.complete);
      final turn2Outputs = transport.toolOutputsByTurn[1]!;
      expect(turn2Outputs[0]['status'], 'ok');
      expect(turn2Outputs[0]['source'], 'unsaved_draft');
      expect(turn2Outputs[0]['content'], dirtyText);
      expect(turn2Outputs[1], {'status': 'path_not_authorized'});

      // Verify Undo history still restores original baseline after 3 moves
      await tester.runAsync(() async {
        expect(liveCtrl.input.command(const live.Undo()), isTrue);
      });
      expect(session.text, savedDiskText);
      expect(session.dirty, isFalse);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '3.4 Delete directory enforces confirmation for empty folders, protects dirty drafts, and blocks write when authorization is revoked during confirmation',
    (tester) async {
      const strings = Strings(false);
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('empty_box');
        await fixture.store.createDirectory('dirty_box');
        await fixture.store.import(
          'dirty_box/draft.md',
          utf8.encode('# Saved\n'),
        );
        await configureWorkspaceModel(fixture, language: 'en', autoSave: false);
      });

      final transport = _ScriptedTransport((turn, round, _) {
        if (round > 0) return const [];
        return switch (turn) {
          0 => const [
            ('delete_directory', {'path': 'dirty_box'}),
          ],
          1 => const [
            ('delete_directory', {'path': 'empty_box'}),
          ],
          2 => const [
            ('delete_directory', {'path': 'empty_box'}),
          ],
          _ => const [],
        };
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
            credentialVault: CredentialVault(_MemoryCredentialStore()),
          ),
        ),
      );

      // Make dirty_box/draft.md dirty in editor
      await waitUntil(
        tester,
        () => find
            .byKey(const ValueKey('directory:dirty_box'))
            .evaluate()
            .isNotEmpty,
        'dirty_box loaded',
      );
      await tapHit(tester, find.byKey(const ValueKey('directory:dirty_box')));
      await tapHit(
        tester,
        find.byKey(const ValueKey('document:dirty_box/draft.md')),
      );
      await waitUntil(
        tester,
        () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
        'editor ready',
      );
      final liveCtrl = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller;
      await tester.runAsync(() async {
        liveCtrl.source.selection = const TextSelection.collapsed(offset: 0);
        liveCtrl.input.command(const live.InsertText('Unsaved '));
      });
      await tapHit(tester, find.byIcon(Icons.arrow_back));

      // Go to AI tab
      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI ready',
      );
      final model = chatWidget().models.selected!;
      await tester.runAsync(
        () => chatWidget().models.authorize(
          model,
          'synthetic-key',
          remember: false,
        ),
      );
      chatWidget().session.chooseFolder('');
      await pumpFrame(tester);

      // Turn 0: Delete dirty_box -> confirm -> must be blocked by unsaved_documents
      chatWidget().session.draft.text = 'Delete dirty_box';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'delete confirmation for dirty_box',
      );
      expect(find.textContaining('dirty_box'), findsWidgets);
      await tapHit(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(strings.get('confirm')),
        ),
      );
      await waitUntil(
        tester,
        () => !chatWidget().session.sending,
        'Turn 0 done',
      );
      expect(transport.toolOutputsByTurn[0]!.single, {
        'status': 'unsaved_documents',
      });
      expect(
        Directory(p.join(fixture.store.root.path, 'dirty_box')).existsSync(),
        isTrue,
      );

      // Turn 1: cancelling removes the prompt and must not delete the directory.
      chatWidget().session.draft.text = 'Delete empty_box then cancel';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'delete confirmation for empty_box (cancel case)',
      );
      chatWidget().session.cancel();
      await waitUntil(
        tester,
        () =>
            !chatWidget().session.sending &&
            find.byType(AlertDialog).evaluate().isEmpty,
        'Turn 1 cancelled and delete prompt dismissed',
      );
      expect(chatWidget().session.turns.last.state, ChatTurnState.cancelled);
      expect(
        Directory(p.join(fixture.store.root.path, 'empty_box')).existsSync(),
        isTrue,
      );

      // Turn 2: revoking authorization must also dismiss the prompt.
      chatWidget().session.draft.text = 'Delete empty_box then revoke';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'delete confirmation for empty_box (revoke case)',
      );
      expect(find.textContaining('empty_box'), findsWidgets);

      // Revoke model authorization while waiting for user confirmation!
      await tester.runAsync(() => chatWidget().models.forgetCredential(model));
      await waitUntil(
        tester,
        () =>
            !chatWidget().session.sending &&
            find.byType(AlertDialog).evaluate().isEmpty,
        'Turn 2 aborted and delete prompt dismissed',
      );
      expect(chatWidget().session.turns.last.state, ChatTurnState.failed);
      expect(
        Directory(p.join(fixture.store.root.path, 'empty_box')).existsSync(),
        isTrue,
      );

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '3.2 Windows case-mismatch tool path argument updates open session, references, and completes turn cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('Design');
        await fixture.store.createDirectory('Design/Draft');
        await fixture.store.import(
          'Design/Draft/notes.md',
          utf8.encode('# Notes\n'),
        );
        await configureWorkspaceModel(fixture, language: 'en');
      });

      // Model passes wrong casing on folder prefix, source, destination parent,
      // and chains move -> immediate wrong-case rename in the same batch!
      await tester.runAsync(
        () => fixture.store.createDirectory('Design/Archive'),
      );
      final transport = _ScriptedTransport((turn, round, _) {
        if (turn == 0 && round == 0) {
          return const [
            ('create_directory', {'path': 'design/NewChild'}),
            (
              'move_directory',
              {
                'path': 'design/draft',
                'destination': 'design/archive/MovedDraft',
              },
            ),
            (
              'rename_directory',
              {'path': 'design/archive/moveddraft', 'new_name': 'Review'},
            ),
          ];
        }
        return const [];
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );

      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI ready',
      );
      await tester.runAsync(
        () => chatWidget().models.authorize(
          chatWidget().models.selected!,
          'synthetic-key',
          remember: false,
        ),
      );
      chatWidget().session.chooseFolder('Design');
      chatWidget().session.attach('Design/Draft/notes.md');
      await pumpFrame(tester);

      chatWidget().session.draft.text = 'Rename Draft to Review';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () =>
            chatWidget().session.turns.length == 1 &&
            !chatWidget().session.sending,
        'Turn finished',
      );

      expect(
        chatWidget().session.turns.single.state,
        ChatTurnState.complete,
        reason:
            'Turn failed with ${chatWidget().session.turns.single.error} after disk rename',
      );
      expect(chatWidget().session.references, [
        'Design/Archive/Review/notes.md',
      ]);
      expect(chatWidget().session.invalidReferences, isEmpty);
      expect(
        Directory(p.join(fixture.store.root.path, 'Design', 'NewChild'))
            .existsSync(),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '3.2 Windows case-only directory rename updates the editing backup path for dirty open documents',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('Design');
        await fixture.store.createDirectory('Design/draft');
        await fixture.store.import(
          'Design/draft/notes.md',
          utf8.encode('# Case baseline\n'),
        );
        await configureWorkspaceModel(fixture, language: 'en', autoSave: false);
      });

      final transport = _ScriptedTransport((turn, round, _) {
        if (turn == 0 && round == 0) {
          return const [
            ('rename_directory', {'path': 'Design/draft', 'new_name': 'Draft'}),
          ];
        }
        return const [];
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find
            .byKey(const ValueKey('directory:Design'))
            .evaluate()
            .isNotEmpty,
        'Design visible',
      );
      await tapHit(tester, find.byKey(const ValueKey('directory:Design')));
      await tapHit(
        tester,
        find.byKey(const ValueKey('directory:Design/draft')),
      );
      await tapHit(
        tester,
        find.byKey(const ValueKey('document:Design/draft/notes.md')),
      );
      await waitUntil(
        tester,
        () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
        'Editor opened',
      );
      final liveCtrl = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller;
      await tester.runAsync(() async {
        liveCtrl.source.selection = const TextSelection.collapsed(offset: 0);
        liveCtrl.input.command(const live.InsertText('Dirty '));
      });
      await tapHit(tester, find.byIcon(Icons.arrow_back));

      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI ready',
      );
      await tester.runAsync(
        () => chatWidget().models.authorize(
          chatWidget().models.selected!,
          'synthetic-key',
          remember: false,
        ),
      );
      chatWidget().session.chooseFolder('Design');
      await pumpFrame(tester);

      chatWidget().session.draft.text = 'Capitalize draft to Draft';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () =>
            chatWidget().session.turns.length == 1 &&
            !chatWidget().session.sending,
        'Case-only rename completed',
      );

      expect(chatWidget().session.turns.single.state, ChatTurnState.complete);
      expect(liveCtrl.source.session.path, 'Design/Draft/notes.md');

      final manager = WorkspaceManager(fixture.store);
      final copies = (await tester.runAsync(
        () => privateBackups(manager.managed),
      ))!;
      expect(copies.single, (
        path: 'Design/Draft/notes.md',
        kind: 'editing',
        text: liveCtrl.source.session.text,
      ));

      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Section 四 & 六: Renaming a non-empty subfolder inside authorized scope keeps unaffected file proposal reviewable and preserves conversation history for next turn',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('Design');
        await fixture.store.createDirectory('Design/old_sub');
        await fixture.store.import(
          'Design/index.md',
          utf8.encode('# Index\nFolder: old_sub\n'),
        );
        await fixture.store.import(
          'Design/old_sub/item.md',
          utf8.encode('# Item\n'),
        );
        await configureWorkspaceModel(fixture, language: 'en');
      });

      final transport = _ScriptedTransport((turn, round, _) {
        if (turn == 0 && round == 0) {
          return const [
            ('read_markdown', {'path': 'Design/index.md'}),
            (
              'propose_markdown_edit',
              {
                'path': 'Design/index.md',
                'edits': [
                  {
                    'old_text': 'Folder: old_sub',
                    'new_text': 'Folder: new_sub',
                  },
                ],
              },
            ),
            (
              'rename_directory',
              {'path': 'Design/old_sub', 'new_name': 'new_sub'},
            ),
          ];
        }
        return const [];
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );

      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () =>
            chatFinder.evaluate().isNotEmpty &&
            chatWidget().enabled &&
            chatWidget().models.selected != null,
        'AI ready',
      );
      await tester.runAsync(
        () => chatWidget().models.authorize(
          chatWidget().models.selected!,
          'synthetic-key',
          remember: false,
        ),
      );
      chatWidget().session.chooseFolder('Design');
      await pumpFrame(tester);

      chatWidget().session.draft.text =
          'Rename old_sub to new_sub and update index.md';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () =>
            chatWidget().session.turns.length == 1 &&
            !chatWidget().session.sending,
        'Turn 1 done',
      );

      final turn1 = chatWidget().session.turns.single;
      expect(turn1.state, ChatTurnState.complete);
      expect(turn1.reviewableProposals, hasLength(1));

      // Proposal on unaffected Design/index.md must remain reviewable, and
      // Turn 2 must receive Turn 1 in conversation history.
      expect(
        chatWidget().session.allowsReview(turn1, chatWidget().responder),
        isTrue,
        reason: 'Proposal on untouched Design/index.md became unreviewable after renaming sibling folder Design/old_sub',
      );

      // Actually click and apply the unaffected proposal in the UI to prove end-to-end usability!
      await tapHit(
        tester,
        find.byKey(const ValueKey('review-markdown-Design/index.md')),
      );
      await tapHit(tester, find.text('Apply to draft'));
      await waitUntil(
        tester,
        () => turn1.reviewableProposals.single.applied,
        'Design/index.md proposal applied to draft',
      );

      // Applying a proposal leaves the conversation open for the follow-up.
      expect(chatFinder, findsOneWidget);
      await waitUntil(
        tester,
        () => chatWidget().session.index.contains('Design/new_sub/item.md'),
        'index refreshed',
      );
      chatWidget().session.draft.text =
          'Create child inside that renamed folder';
      await tapHit(tester, find.byKey(const ValueKey('chatSend')));
      await waitUntil(
        tester,
        () =>
            chatWidget().session.turns.length == 2 &&
            !chatWidget().session.sending,
        'Turn 2 done',
      );

      final turn2Messages = transport.recordedMessages.last;
      expect(
        turn2Messages.any(
          (m) =>
              m['role'] == 'user' &&
              (m['content'] as String).contains('Rename old_sub to new_sub'),
        ),
        isTrue,
        reason: 'Turn 1 history was silently wiped after renaming non-empty directory Design/old_sub',
      );

      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '一.5 Manual UI directory deletion has consistent attachment cleanup semantics with AI delete_directory',
    (tester) async {
      const strings = Strings(false);
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      await tester.runAsync(() async {
        await fixture.store.createDirectory('Design');
        await fixture.store.createDirectory('Design/sub');
        await fixture.store.import('Design/sub/doc.md', utf8.encode('# Sub\n'));
        await configureWorkspaceModel(fixture, language: 'en');
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: _ScriptedTransport((_, _, _) => const []),
          ),
        ),
      );

      await tapHit(tester, find.text('AI'));
      final chatFinder = find.byType(ChatPage);
      ChatPage chatWidget() => tester.widget<ChatPage>(chatFinder);
      await waitUntil(
        tester,
        () => chatFinder.evaluate().isNotEmpty && chatWidget().enabled,
        'AI ready',
      );
      final session = chatWidget().session;
      // Attach in workspace-root chat first (will become inactiveChat when switching folder),
      // then also attach in Design-scoped activeChat to verify multi-session detach!
      session.chooseFolder('');
      session.attach('Design/sub/doc.md');
      final rootSession = session;
      chatWidget().switchFolder('Design');
      await pumpFrame(tester);
      final designSession = chatWidget().session;
      if (!designSession.references.contains('Design/sub/doc.md')) {
        designSession.attach('Design/sub/doc.md');
      }
      expect(rootSession.references, ['Design/sub/doc.md']);
      expect(designSession.references, ['Design/sub/doc.md']);

      // Manually delete Design/sub in MD file tree via long-press context menu
      await tapHit(tester, find.text('MD'));
      await waitUntil(
        tester,
        () => find
            .byKey(const ValueKey('directory:Design'))
            .evaluate()
            .isNotEmpty,
        'Design visible',
      );
      await tapHit(tester, find.byKey(const ValueKey('directory:Design')));
      final subFinder = find.byKey(const ValueKey('directory:Design/sub'));
      await waitUntil(
        tester,
        () => subFinder.hitTestable().evaluate().isNotEmpty,
        'Design/sub visible',
      );
      await tester.runAsync(
        () => tester.tap(subFinder.first, buttons: kSecondaryMouseButton),
      );
      await pumpFrame(tester);
      await tapHit(tester, find.text(strings.get('delete')));
      await waitUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'recycle prompt',
      );
      await tapHit(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(strings.get('confirm')),
        ),
      );
      await waitUntil(
        tester,
        () =>
            !Directory(p.join(fixture.store.root.path, 'Design', 'sub'))
                .existsSync() &&
            designSession.index.isEmpty,
        'Design/sub recycled and index refreshed',
      );

      // Requirement 一.5: Manual UI deletion and LLM delete_directory should
      // have consistent business semantics across both active and inactive chats.
      expect(
        designSession.invalidReferences,
        isEmpty,
        reason: 'Manual directory deletion left Design/sub/doc.md stranded in activeChat',
      );
      expect(
        rootSession.invalidReferences,
        isEmpty,
        reason: 'Manual directory deletion left Design/sub/doc.md stranded in inactiveChat',
      );

      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

void main() => independentAiDirectoryUiTests();
