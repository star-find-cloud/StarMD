import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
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
import 'support/widget_chat_history_store.dart';

const _scope = 'Design';
const _archive = '$_scope/Archive';
const _source = '$_scope/notes.md';
const _moved = '$_archive/notes.md';
const _renamed = '$_archive/review.markdown';
const _empty = '$_scope/empty.md';
const _outside = 'private.md';
const _otherFormat = '$_scope/notes.txt';
const _operations = [
  ('Create an empty Markdown file', 'create_file', {'path': _empty}, [_source]),
  (
    'Move notes into Archive',
    'move_file',
    {'path': _source, 'destination': _moved},
    [_empty, _source],
  ),
  (
    'Rename the archived notes',
    'rename_file',
    {'path': _moved, 'new_name': 'review.markdown'},
    [_empty, _moved],
  ),
  ('Delete the review', 'delete_file', {'path': _renamed}, [_empty, _renamed]),
  ('Try deleting again', 'delete_file', {'path': _renamed}, [_empty, _renamed]),
  (
    'Create a note with a draft',
    'create_file',
    {'path': 'Design/draft.md', 'content': '# New draft'},
    [_empty],
  ),
  (
    'Delete the empty file',
    'delete_file',
    {'path': _empty},
    [_empty, 'Design/draft.md'],
  ),
];

class _FileTransport extends ModelHttpTransport {
  final offered = <Set<String>>[];
  final prompts = <String>[];
  final continuations = <List<Map<String, Object?>>>[];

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
    final last = messages.last;
    if (last['role'] == 'tool') {
      continuations.add(messages.sublist(messages.length - 2));
      return const ModelTurn('File operation finished.');
    }
    final (_, name, arguments, _) = _operations[prompts.length];
    offered.add(tools.map((tool) => tool.name).toSet());
    prompts.add(last['content'] as String);
    final call = ModelToolCall(
      'file-${prompts.length}',
      name,
      jsonEncode(arguments),
    );
    return ModelTurn(
      '',
      calls: [call],
      continuation: [
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [call.chatItem],
        },
      ],
    );
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('AI file operations in the ${dark ? 'dark' : 'light'} theme', (
      tester,
    ) async {
      const strings = Strings(false);
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final history = await WidgetChatHistoryStore.forFixture(tester, fixture);
      final transport = _FileTransport();
      final original = utf8.encode(
        '\uFEFF# Design notes\r\nKeep these bytes.  ',
      );
      File file(String path) =>
          File(p.joinAll([fixture.store.root.path, ...path.split('/')]));
      await tester.runAsync(() async {
        await fixture.store.createDirectory(_scope);
        await fixture.store.createDirectory(_archive);
        await fixture.store.import(_source, original);
        await fixture.store.import(_outside, utf8.encode('# Private'));
        await file(_otherFormat).writeAsString('plain text');
        final manager = WorkspaceManager(fixture.store);
        final registry = ModelRegistry(
          PreferencesStore(
            File(p.join(manager.managed.path, 'preferences.json')),
          ),
        );
        await registry.load();
        await registry.addPreset(ModelProvider.deepseek);
        await registry.setDisplay(language: 'en', autoSave: true, dark: dark);
        registry.dispose();
      });

      final aiTab = find.text('AI');
      final mdTab = find.text('MD');
      final chat = find.byType(ChatPage);
      final send = find.byKey(const ValueKey('chatSend'));
      final dialog = find.byType(AlertDialog);
      ChatPage page() => tester.widget<ChatPage>(chat);

      Future<void> until(bool Function() ready, String label) async {
        for (var attempt = 0; attempt < 120; attempt++) {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 35));
            await tester.pump(const Duration(milliseconds: 300));
          });
          if (ready()) return;
        }
        fail('Timed out waiting for $label.');
      }

      Future<void> tap(Finder finder) async {
        final target = finder.hitTestable();
        await until(() => target.evaluate().isNotEmpty, '$finder');
        await tester.runAsync(() => tester.tap(target.first));
      }

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(
            store: fixture.store,
            chatHistoryStore: history,
            modelTransport: transport,
          ),
        ),
      );
      await tap(aiTab);
      await until(
        () =>
            chat.evaluate().isNotEmpty &&
            page().enabled &&
            page().models.selected != null,
        'AI workspace',
      );
      await tester.runAsync(
        () => page().models.authorize(
          page().models.selected!,
          'synthetic-offline',
          remember: false,
        ),
      );
      await tap(find.byKey(const ValueKey('chatContext')));
      await tap(find.text(strings.get('chatFolder')));
      await tap(
        find.descendant(
          of: find.byType(ChatFolderDialog),
          matching: find.text(_scope),
        ),
      );
      await until(() => page().session.folder == _scope, 'authorized folder');

      Future<void> request(int index) async {
        page().session.draft.text = _operations[index].$1;
        await until(
          () =>
              send.evaluate().isNotEmpty &&
              tester.widget<IconButton>(send).onPressed != null,
          'enabled send button',
        );
        await tap(send);
      }

      Future<void> completed(int index, {String status = 'ok'}) async {
        final (prompt, name, arguments, paths) = _operations[index];
        await until(
          () =>
              page().session.turns.length == index + 1 &&
              !page().session.sending,
          'completed $name',
        );
        expect(dialog, findsNothing);
        expect(page().session.turns.last.state, ChatTurnState.complete);
        expect(
          transport.offered[index],
          containsAll(_operations.map((operation) => operation.$2).toSet()),
        );
        final content = transport.prompts[index];
        expect(content, startsWith(prompt));
        final context = jsonDecode(
          content.split('Authorized context (JSON data):\n').last,
        );
        expect(context['workspace_folder']['path'], _scope);
        expect(context['workspace_folder']['files'], unorderedEquals(paths));
        final [assistant, result] = transport.continuations[index];
        final call = ModelToolCall(
          'file-${index + 1}',
          name,
          jsonEncode(arguments),
        );
        expect(assistant['tool_calls'], [call.chatItem]);
        expect(result['tool_call_id'], call.id);
        expect(jsonDecode(result['content'] as String)['status'], status);
      }

      Finder row(String path) => find.byKey(ValueKey('file-menu:$path'));
      Future<void> expectTree({required String present, String? absent}) async {
        await tap(mdTab);
        await until(
          () => find.text(_scope).hitTestable().evaluate().isNotEmpty,
          'workspace tree',
        );
        if (row(_empty).evaluate().isEmpty) await tap(find.text(_scope));
        await until(
          () => row(_empty).evaluate().isNotEmpty,
          'created file row',
        );
        if (present.startsWith('$_archive/') &&
            row(present).evaluate().isEmpty) {
          await tap(find.text('Archive'));
        }
        await until(() => row(present).evaluate().isNotEmpty, '$present row');
        if (absent != null) expect(row(absent), findsNothing);
        await tap(aiTab);
        await until(
          () => chat.evaluate().isNotEmpty && page().enabled,
          'AI workspace',
        );
      }

      await request(0);
      await completed(0);
      expect(file(_empty).readAsBytesSync(), isEmpty);
      await expectTree(present: _empty);

      page().session.attach(_source);
      await request(1);
      await completed(1);
      expect(page().session.references, [_moved]);
      expect(file(_source).existsSync(), isFalse);
      expect(file(_moved).readAsBytesSync(), original);
      await expectTree(present: _moved, absent: _source);

      await request(2);
      await completed(2);
      expect(page().session.references, [_renamed]);
      expect(file(_moved).existsSync(), isFalse);
      expect(file(_renamed).readAsBytesSync(), original);
      await expectTree(present: _renamed, absent: _moved);

      for (final confirm in [false, true]) {
        final index = confirm ? 4 : 3;
        await request(index);
        await until(
          () => dialog.evaluate().length == 1,
          'file delete confirmation',
        );
        expect(page().session.sending, isTrue);
        expect(transport.continuations, hasLength(index));
        expect(file(_renamed).readAsBytesSync(), original);
        expect(
          find.descendant(
            of: dialog,
            matching: find.text(strings.fileDeletePrompt(_renamed)),
          ),
          findsOneWidget,
        );
        expect(
          Theme.of(tester.element(dialog)).colorScheme.surface,
          Colors.white,
        );
        await tap(
          find.descendant(
            of: dialog,
            matching: find.text(strings.get(confirm ? 'confirm' : 'cancel')),
          ),
        );
        await completed(index, status: confirm ? 'ok' : 'cancelled');
        if (confirm) {
          expect(page().session.references, isEmpty);
          expect(file(_renamed).existsSync(), isFalse);
          await expectTree(present: _empty, absent: _renamed);
        } else {
          expect(file(_renamed).readAsBytesSync(), original);
          await expectTree(present: _renamed);
        }
      }

      await request(5);
      await completed(5);
      final created = page().session.turns.last.reviewableProposals.single;
      expect(created.pending, isTrue);
      expect(created.result, '# New draft');
      expect(file('Design/draft.md').readAsBytesSync(), isEmpty);

      await request(6);
      await until(() => dialog.evaluate().isNotEmpty, 'pending delete');
      page().session.cancel();
      await until(
        () => dialog.evaluate().isEmpty && !page().session.sending,
        'cancelled delete',
      );
      expect(page().session.turns.last.state, ChatTurnState.cancelled);
      expect(file(_empty).existsSync(), isTrue);
      expect(file(_outside).readAsStringSync(), '# Private');
      expect(file(_otherFormat).readAsStringSync(), 'plain text');
      expect(transport.prompts, hasLength(_operations.length));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await history.settleWrites(tester);
    });
  }
}
