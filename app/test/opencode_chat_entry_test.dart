import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

// The cloud test sandbox presents an empty .git mount in /tmp.
// Exercise the real session and file journal against an isolated directory
// without altering production backup-directory validation.
class _FixtureBackups extends DocumentBackups {
  _FixtureBackups(this.private) : super(private);
  final Directory private;
  @override
  Future<Directory> turnRecoveryDirectory(String workspaceRoot) =>
      private.create(recursive: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('production responder writes through native tools and recalls across reopen', () async {
    final prior = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    addTearDown(() => HttpOverrides.global = prior);
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final server = await ModelServer.create();
    addTearDown(server.close);
    final vault = CredentialVault(MemoryCredentialStore());
    final models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/preferences.json')),
      vault: vault,
    );
    addTearDown(models.dispose);
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.deepseek,
      name: 'Synthetic model',
      model: 'fixture',
      endpoint: server.endpoint,
      protocol: ModelProtocol.chatCompletions,
    );
    await models.load();
    await models.put(model);
    await models.authorize(model, 'synthetic-credential', remember: true);
    final f = File('${fixture.store.root.path}/a.md');
    await f.writeAsString('Before\n');
    final applied = <String>[];
    final errors = <Object>[];
    final backups = _FixtureBackups(
      Directory('${fixture.container.path}/private'),
    );
    AiRequestService service() => AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (_) async =>
          throw StateError('An ordinary turn needs no editor'),
      backups: backups,
      editorFor: (_) => null,
      canAccess: (_) => true,
      hasUnsavedDocuments: () => false,
      checkout: (run) => run(),
      onChanges: (paths) async => applied.addAll(paths),
      reportFailure: (error, _) => errors.add(error),
      transport: ModelHttpTransport(clientFactory: server.client),
    );
    var responder = service();
    final chat =
        ChatSession(
            fixture.store.root.absolute.path,
            restoreTurn: (chat, turn) async =>
                (await responder.recall(chat, turn)).complete,
          )
          ..chooseFolder('')
          ..updateIndex(['a.md']);
    final newFile = File('${fixture.store.root.path}/fresh.md');
    server.handler = (request) async {
      final response = request.response;
      startModelSse(response);
      if (server.bodies.length == 1) {
        writeChatTool(response, 0, 'write', {
          'path': 'a.md',
          'content': 'After\n',
        });
        writeChatTool(response, 1, 'write', {
          'path': 'fresh.md',
          'content': 'New\n',
        });
        finishChatSse(response, tools: true);
      } else {
        writeChatDelta(response, 'Two files saved.');
        finishChatSse(response);
      }
    };
    chat.draft.text = 'Update a.md and create fresh.md';
    await chat.send(model, responder);
    final turn = chat.turns.single;
    expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
    expect(await f.readAsString(), 'After\n');
    expect(await newFile.readAsString(), 'New\n');
    expect(turn.filesChanged, isTrue);
    expect(applied, containsAll(['a.md', 'fresh.md']));
    expect(errors, isEmpty);
    expect(server.bodies.length, 2);
    expect(server.bodies.first['tools'].toString(), contains('write'));
    expect(
      server.bodies.first['tools'].toString(),
      isNot(contains('propose_markdown_edit')),
    );
    await responder.close();
    final persisted = chat.toHistoryJson();
    chat.dispose();

    responder = service();
    addTearDown(responder.close);
    final restored = ChatSession.fromHistoryJson(
      persisted,
      create: (root) => ChatSession(
        root,
        restoreTurn: (chat, turn) async =>
            (await responder.recall(chat, turn)).complete,
      ),
    )..updateIndex(['a.md']);
    addTearDown(restored.dispose);
    expect(await restored.recallTurn(restored.turns.single), isTrue);
    expect(await f.readAsString(), 'Before\n');
    expect(await newFile.exists(), isFalse);
    expect(restored.turns, isEmpty);
    expect(restored.draft.text, 'Update a.md and create fresh.md');

    final sourceDir = Directory('${fixture.store.root.path}/old');
    await Directory('${sourceDir.path}/nested').create(recursive: true);
    await File('${sourceDir.path}/nested/data.txt')
        .writeAsString('Other format');
    final targetDir = Directory('${fixture.store.root.path}/new');
    final previousCalls = server.bodies.length;
    server.handler = (request) async {
      startModelSse(request.response);
      if (server.bodies.length == previousCalls + 1) {
        writeChatTool(request.response, 0, 'move_directory', {
          'path': 'old',
          'destination': 'new',
        });
        finishChatSse(request.response, tools: true);
      } else {
        writeChatDelta(request.response, 'Directory moved.');
        finishChatSse(request.response);
      }
    };
    restored.draft.text = 'Move old to new';
    await restored.send(model, responder);
    expect(await sourceDir.exists(), isFalse);
    expect(
      await File('${targetDir.path}/nested/data.txt').readAsString(),
      'Other format',
    );
    expect(await restored.recallTurn(restored.turns.single), isTrue);
    expect(await targetDir.exists(), isFalse);
    expect(
      await File('${sourceDir.path}/nested/data.txt').readAsString(),
      'Other format',
    );

    // Persist the UI while the model is still running, as after a host exit.
    // The native claim must remain resumable without a second user admission.
    final arrived = Completer<void>();
    final release = Completer<void>();
    server.handler = (request) async {
      startModelSse(request.response);
      writeChatDelta(request.response, 'Before shutdown');
      await request.response.flush();
      arrived.complete();
      await release.future;
    };
    restored.attach('a.md');
    restored.draft.text = 'Continue this after app reopen';
    final interrupted = restored.send(model, responder);
    await arrived.future.timeout(const Duration(seconds: 5));
    final savedPending = restored.toHistoryJson();
    final countBeforeReopen = server.bodies.length;
    await responder.close();
    release.complete();
    await interrupted;
    responder = service();
    addTearDown(responder.close);
    final reopened = ChatSession.fromHistoryJson(
      savedPending,
      create: ChatSession.new,
    )..updateIndex(['a.md']);
    addTearDown(reopened.dispose);
    expect(reopened.turns.single.state, ChatTurnState.interrupted);
    final revoked = ChatSession.fromHistoryJson(savedPending)
      ..updateIndex(['a.md'])
      ..detach('a.md')
      ..attach('a.md');
    // Store and reload the narrower grant after it has been re-attached.
    final reopenedRevoked = ChatSession.fromHistoryJson(revoked.toHistoryJson())
      ..updateIndex(['a.md']);
    addTearDown(revoked.dispose);
    addTearDown(reopenedRevoked.dispose);
    expect(reopenedRevoked.turns.single.request.accessRevoked, isTrue);
    expect(
      reopenedRevoked.recoveryRequest(
        reopenedRevoked.turns.single,
        model,
        models.historyIdentityFor(model),
        models.authorizationEpoch(model.id),
      ),
      isNull,
    );
    server.handler = (request) async {
      startModelSse(request.response);
      writeChatDelta(request.response, 'Recovered by the same turn.');
      finishChatSse(request.response);
    };
    expect(
      reopened.recoveryRequest(
        reopened.turns.single,
        model,
        models.historyIdentityFor(model),
        models.authorizationEpoch(model.id),
      ),
      isNotNull,
      reason: 'cold UI restored the original authority',
    );
    await responder.recover([reopened]);
    expect(server.bodies.length, countBeforeReopen + 1);
    expect(reopened.turns.single.state, ChatTurnState.complete);
    expect(
      reopened.turns.single.response,
      contains('Recovered by the same turn.'),
    );

    // A background child uses the same runtime and the parent owns its edit.
    final baseline = await f.readAsString();
    var delegated = false, childWrote = false;
    final receivedChild = Completer<void>();
    server.handler = (request) async {
      final response = request.response;
      final body = server.bodies.last.toString();
      startModelSse(response);
      if (body.contains('You are a subagent spawned') && !childWrote) {
        childWrote = true;
        writeChatTool(response, 0, 'write', {
          'path': 'a.md',
          'content': 'Child edit',
        });
        finishChatSse(response, tools: true);
      } else if (body.contains('You are a subagent spawned')) {
        writeChatDelta(response, 'Child done.');
        finishChatSse(response);
        if (!receivedChild.isCompleted) receivedChild.complete();
      } else if (!delegated) {
        delegated = true;
        writeChatTool(response, 0, 'subagent', {
          'agent': 'general',
          'description': 'Edit a.md',
          'prompt': 'Set a.md to Child edit',
        });
        finishChatSse(response, tools: true);
      } else {
        writeChatDelta(response, 'Delegated.');
        finishChatSse(response);
      }
    };
    reopened.draft.text = 'Delegate the file edit';
    final delegatedTurn = reopened.send(model, responder);
    await receivedChild.future.timeout(const Duration(seconds: 5));
    await delegatedTurn;
    expect(await f.readAsString(), 'Child edit');
    // A restored chat normally receives the application's restore callback.
    // Here the test calls the same responder hook directly.
    expect(
      (await responder.recall(reopened, reopened.turns.last)).complete,
      isTrue,
    );
    expect(await f.readAsString(), baseline);

    // The visible parent may finish while a child is waiting for its reply.
    // Revoking the owner's attachment must also revoke that child's access.
    final childStarted = Completer<void>();
    final releaseChild = Completer<void>();
    addTearDown(() {
      if (!releaseChild.isCompleted) releaseChild.complete();
    });
    var delegatedLate = false;
    server.handler = (request) async {
      final response = request.response;
      final body = server.bodies.last.toString();
      startModelSse(response);
      if (body.contains('You are a subagent spawned')) {
        if (!childStarted.isCompleted) {
          childStarted.complete();
          await releaseChild.future;
          writeChatTool(response, 0, 'write', {
            'path': 'a.md',
            'content': 'Late synthetic edit',
          });
          finishChatSse(response, tools: true);
        } else {
          writeChatDelta(response, 'Synthetic child finished.');
          finishChatSse(response);
        }
      } else if (!delegatedLate) {
        delegatedLate = true;
        writeChatTool(response, 0, 'subagent', {
          'agent': 'general',
          'description': 'Edit attachment after a delay',
          'prompt': 'Edit a.md once.',
        });
        finishChatSse(response, tools: true);
      } else {
        writeChatDelta(response, 'Delegated while authorized.');
        finishChatSse(response);
      }
    };
    reopened
      ..chooseFolder(null)
      ..attach('a.md')
      ..draft.text = 'Delegate an edit of the attachment';
    await reopened.send(model, responder).timeout(const Duration(seconds: 5));
    await childStarted.future.timeout(const Duration(seconds: 5));
    final lateParent = reopened.turns.last;
    expect(lateParent.state, ChatTurnState.complete);
    reopened.detach('a.md');
    releaseChild.complete();

    final db = sqlite3.open(
      '${backups.private.path}/chat.sqlite3',
      mode: OpenMode.readOnly,
    );
    addTearDown(db.close);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    String? childState;
    while (DateTime.now().isBefore(deadline)) {
      final rows = db.select(
        'SELECT state FROM session_subagent_job WHERE root_turn_id = ?',
        [lateParent.messageId!.split(':').last],
      );
      childState = rows.firstOrNull?['state'] as String?;
      if (childState != null && !{'queued', 'running'}.contains(childState))
        break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(childState, isNotNull);
    expect(childState, isNot(anyOf('queued', 'running')));
    expect(await f.readAsString(), baseline);
    expect(lateParent.filesChanged, isFalse);
  });
}
