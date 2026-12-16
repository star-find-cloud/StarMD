import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final conflict in ['unsaved editor', 'external disk edit']) {
    test(
      'recall restores unaffected files without erasing a newer ${conflict}',
      () async {
        final prior = HttpOverrides.current;
        HttpOverrides.global = _LocalHttp();
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        final store = fixture.store;
        final server = await ModelServer.create();
        addTearDown(server.close);
        final models = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/settings.json')),
        );
        addTearDown(models.dispose);
        await models.load();
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Content consistency',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'synthetic', remember: false);
        await store.createDirectory('设计');
        const first = '设计/地图.md';
        const second = '设计/路线.md';
        const original = '# 地图\n入口在北岸。\n';
        const applied = '# 地图\n入口在南岸。\n';
        const userEdit = '# 地图\n入口在东岸。\n';
        await store.import(first, utf8.encode(original));
        await store.import(second, utf8.encode('Old route\n'));
        final disk = await store.resolve(first);
        final other = await store.resolve(second);
        final before = await disk.readAsBytes();
        LiveDocumentController? editor;
        final service = fixtureChatService(
          models: models,
          currentStore: () => store,
          document: (_) async => editor!,
          editorFor: (path) => path == first ? editor : null,
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        OpencodeTurnFileReport? report;
        final chat = ChatSession(
          store.root.absolute.path,
          restoreTurn: (owner, turn) async {
            report = await service.recall(owner, turn);
            return report!.complete;
          },
        )..chooseFolder('设计');
        addTearDown(chat.dispose);
        server.handler = (request) async {
          startModelSse(request.response);
          if (server.bodies.length == 1) {
            writeChatTool(request.response, 0, 'edit', {
              'path': first,
              'oldString': '北岸',
              'newString': '南岸',
            });
            writeChatTool(request.response, 1, 'edit', {
              'path': second,
              'oldString': 'Old route',
              'newString': 'New route',
            });
            finishChatSse(request.response, tools: true);
          } else {
            writeChatDelta(request.response, 'Both updated.');
            finishChatSse(request.response);
          }
        };
        chat.draft.text = 'Edit both documents';
        await chat.send(model, service);
        final turn = chat.turns.single;
        expect(turn.response, 'Both updated.');
        expect(await disk.readAsString(), applied);
        expect(await other.readAsString(), 'New route\n');

        if (conflict == 'unsaved editor') {
          final source = SourceTextController(await store.open(first));
          editor = await LiveDocumentController.create(source);
          addTearDown(() {
            editor?.dispose();
            source.dispose();
            source.session.dispose();
          });
          source.session.edit(userEdit);
        } else {
          await disk.writeAsString(userEdit, flush: true);
        }
        expect(await chat.recallTurn(turn), isFalse);
        expect(chat.turns.single, same(turn));
        expect(report!.restored, [second]);
        expect(report!.failures.keys, [first]);
        expect(
          report!.failures[first],
          conflict == 'unsaved editor'
              ? AppErrorCode.unsavedDocuments
              : AppErrorCode.fileChangedExternally,
        );
        expect(await other.readAsString(), 'Old route\n');
        if (editor case final controller?) {
          expect(controller.source.session.text, userEdit);
          expect(await disk.readAsString(), applied);
          controller.source.session.edit(applied);
          expect(await chat.recallTurn(turn), isTrue);
          expect(await disk.readAsBytes(), before);
          expect(chat.turns, isEmpty);
        } else {
          expect(await disk.readAsString(), userEdit);
        }
      },
    );
  }
}
