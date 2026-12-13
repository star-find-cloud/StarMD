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
const _source = '$_scope/Draft';
const _renamed = '$_scope/Review';
const _destination = '$_scope/Archive/Review';
const _empty = '$_scope/Empty';
const _operations = [
  ('Create an empty directory', 'create_directory', {'path': _empty}),
  (
    'Rename Draft to Review',
    'rename_directory',
    {'path': _source, 'new_name': 'Review'},
  ),
  (
    'Move Review into Archive',
    'move_directory',
    {'path': _renamed, 'destination': _destination},
  ),
  ('Delete Review', 'delete_directory', {'path': _destination}),
  ('Delete Review again', 'delete_directory', {'path': _destination}),
];

class _DirectoryTransport extends ModelHttpTransport {
  final statuses = <String>[];
  final inputs = <String>[];
  final offered = <Set<String>>[];
  final resultIds = <Object?>[];
  var requests = 0;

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
      resultIds.add(last['tool_call_id']);
      statuses.add(jsonDecode(last['content'] as String)['status'] as String);
      return const ModelTurn('Directory operation finished.');
    }
    final (_, name, arguments) = _operations[requests++];
    offered.add(tools.map((tool) => tool.name).toSet());
    inputs.add(last['content'] as String);
    final call = ModelToolCall(
      'directory-$requests',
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

void aiDirectoryTests() {
  for (final dark in [false, true]) {
    testWidgets(
      'AI directory operations in the ${dark ? 'dark' : 'light'} theme',
      (tester) async {
        const strings = Strings(false);
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        final history = await WidgetChatHistoryStore.forFixture(
          tester,
          fixture,
        );
        final transport = _DirectoryTransport();
        const original = '# Design notes\nKeep these bytes.\n';
        await tester.runAsync(() async {
          for (final path in [_scope, _source, '$_scope/Archive']) {
            await fixture.store.createDirectory(path);
          }
          await fixture.store.import(
            '$_source/notes.md',
            utf8.encode(original),
          );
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

        final chatPage = find.byType(ChatPage);
        final send = find.byKey(const ValueKey('chatSend'));
        final dialog = find.byType(AlertDialog);
        ChatPage page() => tester.widget<ChatPage>(chatPage);

        Future<void> frame() async {
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 35));
            await tester.pump(const Duration(milliseconds: 300));
          });
        }

        Future<void> until(bool Function() ready, String label) async {
          for (var i = 0; i < 120; i++) {
            await frame();
            if (ready()) return;
          }
          fail('Timed out waiting for $label.');
        }

        Future<void> tap(Finder finder) async {
          await until(
            () => finder.hitTestable().evaluate().isNotEmpty,
            '$finder',
          );
          await tester.runAsync(() => tester.tap(finder.hitTestable().first));
          await frame();
        }

        Directory directory(String relative) => Directory(
          p.joinAll([fixture.store.root.path, ...relative.split('/')]),
        );
        File notes(String relative) =>
            File(p.join(directory(relative).path, 'notes.md'));

        await tester.runAsync(
          () => tester.pumpWidget(
            StarMdApp(
              store: fixture.store,
              chatHistoryStore: history,
              modelTransport: transport,
            ),
          ),
        );
        await tap(find.text('AI'));
        await until(
          () =>
              chatPage.evaluate().isNotEmpty &&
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
        await until(
          () => page().session.folder == _scope,
          'selected directory',
        );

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

        Future<void> completed(int index, String status) async {
          await until(() {
            expect(dialog, findsNothing);
            return page().session.turns.length == index + 1 &&
                !page().session.sending;
          }, 'completed ${_operations[index].$2}');
          final turn = page().session.turns.last;
          expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
          expect(
            transport.offered[index],
            containsAll(_operations.map((operation) => operation.$2).toSet()),
          );
          final content = transport.inputs[index];
          expect(content, startsWith(_operations[index].$1));
          final context = jsonDecode(
            content.split('Authorized context (JSON data):\n').last,
          );
          expect(context['workspace_folder']['path'], _scope);
          expect(transport.resultIds[index], 'directory-${index + 1}');
          expect(transport.statuses[index], status);
        }

        await request(0);
        await completed(0, 'ok');
        expect(directory(_empty).existsSync(), isTrue);
        expect(directory(_empty).listSync(), isEmpty);

        page().session.attach('$_source/notes.md');
        await request(1);
        await completed(1, 'ok');
        expect(page().session.references, ['$_renamed/notes.md']);
        expect(directory(_source).existsSync(), isFalse);
        expect(notes(_renamed).readAsStringSync(), original);

        await request(2);
        await completed(2, 'ok');
        expect(page().session.references, ['$_destination/notes.md']);
        expect(directory(_renamed).existsSync(), isFalse);
        expect(notes(_destination).readAsStringSync(), original);

        for (final confirm in [false, true]) {
          final index = confirm ? 4 : 3;
          await request(index);
          await until(
            () => dialog.evaluate().length == 1,
            'delete confirmation',
          );
          expect(page().session.sending, isTrue);
          expect(transport.statuses, hasLength(index));
          expect(notes(_destination).readAsStringSync(), original);
          expect(
            find.descendant(
              of: dialog,
              matching: find.textContaining('recycle bin'),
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
          await completed(index, confirm ? 'ok' : 'cancelled');
          expect(
            page().session.references,
            confirm ? isEmpty : ['$_destination/notes.md'],
          );
          expect(directory(_destination).existsSync(), !confirm);
        }

        await tap(find.text(strings.get('me')));
        await tap(find.text(strings.get('trash')));
        await tap(
          find.byKey(ValueKey('trash-actions:${directory(_destination).path}')),
        );
        await tap(find.text(strings.get('restoreDirectory')));
        await until(() => notes(_destination).existsSync(), 'restored notes');
        expect(notes(_destination).readAsStringSync(), original);
        expect(transport.requests, _operations.length);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await history.settleWrites(tester);
      },
    );
  }
}

void main() => aiDirectoryTests();
