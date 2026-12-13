import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/directory_tools.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_types.dart';

import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

/// Routes ChatGPT subscription requests to the local TLS fixture while
/// verifying the exact production OpenAI endpoint.
class _SubscriptionLoopbackClient extends Fake implements HttpClient {
  _SubscriptionLoopbackClient(this.server) : client = server.client();
  final ModelServer server;
  final HttpClient client;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    expect(url.toString(), 'https://api.openai.com/v1/responses');
    return client.postUrl(Uri.parse('${server.endpoint}/responses'));
  }

  @override
  void close({bool force = false}) => client.close(force: force);
}

class _SubscriptionRegistry extends Fake
    with ChangeNotifier
    implements ModelRegistry {
  @override
  String? historyIdentityFor(ModelConfig config) => 'sub-account-1';
  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
  int epoch = 1;
  @override
  ModelConfig? resolve(ModelConfig expected) => expected;
  @override
  String? keyFor(ModelConfig config) => null;
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => epoch;
  @override
  bool supportsEffort(ModelConfig config, String? effort) => true;
  @override
  Future<String> requestKey(ModelConfig config) async => 'sub-bearer-token';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expectedTools = {
    'create_directory',
    'move_directory',
    'rename_directory',
    'delete_directory',
  };

  Future<(ModelRegistry, ModelConfig)> createRegistryModel(
    IsolatedWorkspace fixture,
    ModelServer server,
    ModelProtocol protocol,
  ) async {
    final models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/prefs.json')),
    );
    await models.load();
    final model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.custom,
      name: 'AcceptanceLocal',
      model: 'acceptance-model',
      endpoint: server.endpoint,
      protocol: protocol,
    );
    await models.put(model);
    await models.authorize(model, 'acceptance-secret', remember: false);
    return (models, model);
  }

  DirectoryAction diskDirectoryAction(
    DocumentStore store, {
    bool Function(DirectoryCommand)? confirmDelete,
  }) => (_, command, check) async {
    check();
    switch (command.operation) {
      case DirectoryOperation.create:
        await store.createDirectory(command.path, beforeWrite: check);
        return true;
      case DirectoryOperation.move:
      case DirectoryOperation.rename:
        await store.moveDirectory(
          command.path,
          command.destination!,
          const [],
          beforeWrite: check,
        );
        return true;
      case DirectoryOperation.delete:
        final target = await store.resolveDirectory(command.path);
        if (!await target.exists()) {
          throw const AppError(AppErrorCode.invalidPath);
        }
        if (!(confirmDelete?.call(command) ?? false)) return false;
        check();
        await WorkspaceManager(store).hideDirectory(
          'local',
          command.path,
          recycle: true,
          label: p.posix.basename(command.path),
          beforeWrite: check,
        );
        return true;
    }
  };

  group('Section 二: Protocol & Tool Exposure Acceptance', () {
    late HttpOverrides? priorHttp;
    late ModelServer server;

    setUp(() async {
      priorHttp = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      server = await ModelServer.create();
    });

    tearDown(() async {
      await server.close();
      HttpOverrides.global = priorHttp;
    });

    test('Chat Completions exposes 4 directory tools in completely empty root/subfolder and creates Chinese/special-char directories', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('doc');
      await store.createDirectory('doc/设计文档');
      final (models, model) = await createRegistryModel(
        fixture,
        server,
        ModelProtocol.chatCompletions,
      );
      addTearDown(models.dispose);

      const targetPaths = [
        'doc/设计文档/地图子类设计',
        'doc/设计文档/敌怪子类设计',
        'doc/设计文档/第 1 章_v2.0-(草案)+[A]',
      ];
      server.handler = (request) async {
        startModelSse(request.response);
        final messages = server.bodies.last['messages'] as List;
        if ((messages.last as Map)['role'] == 'tool') {
          writeChatDelta(request.response, '已在空目录下直接创建三个子目录。');
          finishChatSse(request.response);
        } else {
          for (final (i, path) in targetPaths.indexed) {
            writeChatTool(request.response, i, 'create_directory', {
              'path': path,
            });
          }
          finishChatSse(request.response, tools: true);
        }
      };

      final service = AiRequestService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('No markdown documents exist'),
        transport: ModelHttpTransport(clientFactory: server.client),
        directoryAction: diskDirectoryAction(store),
      );

      final reply = await service.respond(
        ChatRequest(
          workspace: store.root.absolute.path,
          model: model,
          prompt: '新增地图子类设计和敌怪子类设计两个同级目录，以及带空格符号目录',
          paths: const [],
          folder: 'doc/设计文档',
        ),
        ChatCancellation(),
        (_) {},
      );

      expect(reply.text, '已在空目录下直接创建三个子目录。');
      expect(server.bodies, hasLength(2));

      // Verify exact Chat Completions wire schema and system prompt.
      final firstBody = server.bodies.first;
      final wireTools = (firstBody['tools'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        wireTools.map((t) => (t['function'] as Map)['name']).toSet(),
        expectedTools,
      );
      final systemPrompt =
          ((firstBody['messages'] as List).first as Map)['content'] as String;
      expect(
        systemPrompt,
        contains('Markdown edits/Git writes require review.'),
      );
      expect(
        systemPrompt,
        isNot(contains('\nEdits/Git writes require review.')),
      );
      expect(
        systemPrompt,
        contains('Create, rename and move take effect immediately.'),
      );

      // Verify tool outputs returned to model and real directories on disk.
      final secondMessages = (server.bodies.last['messages'] as List)
          .where((m) => (m as Map)['role'] == 'tool')
          .cast<Map<String, dynamic>>()
          .toList();
      expect(secondMessages, hasLength(3));
      for (final (i, path) in targetPaths.indexed) {
        expect(jsonDecode(secondMessages[i]['content'] as String), {
          'status': 'ok',
          'path': path,
        });
        expect(await (await store.resolveDirectory(path)).exists(), isTrue);
      }
    });

    test('ChatGPT Subscription wraps all 4 directory tools in starmd namespace and executes on disk', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final registry = _SubscriptionRegistry();
      final subscriptionModel = ModelConfig(
        id: ModelConfig.newId(),
        name: 'ChatGPT Plus',
        model: 'gpt-5-codex',
        endpoint: 'https://api.openai.com/v1',
        provider: ModelProvider.openai,
        protocol: ModelProtocol.responses,
        chatGptSubscription: true,
        registration: const ChatGptRegistration(
          issuer: 'https://auth.openai.com',
          subject: 'sub-user',
          clientId: 'client-1',
          hostId: 'urn:uuid:00000000-0000-4000-8000-000000000099',
        ),
      );

      server.handler = (request) async {
        startModelSse(request.response);
        final event = {
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [
              if (server.bodies.length == 1)
                {
                  'type': 'function_call',
                  'namespace': 'starmd',
                  'call_id': 'sub_call_1',
                  'name': 'create_directory',
                  'arguments': jsonEncode({'path': 'sub_created'}),
                }
              else
                {
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': 'Subscription created.'},
                  ],
                },
            ],
          },
        };
        request.response.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      };

      final service = AiRequestService(
        models: registry,
        currentStore: () => store,
        document: (_) => throw StateError('Unused'),
        transport: ModelHttpTransport(
          clientFactory: () => _SubscriptionLoopbackClient(server),
        ),
        directoryAction: diskDirectoryAction(store),
      );

      final reply = await service.respond(
        ChatRequest(
          workspace: store.root.absolute.path,
          model: subscriptionModel,
          prompt: '在工作区根目录创建 sub_created',
          paths: const [],
          folder: '',
          authorizationEpoch: registry.epoch,
        ),
        ChatCancellation(),
        (_) {},
      );

      expect(reply.text, 'Subscription created.');
      final rootTools = server.bodies.first['tools'] as List;
      expect(rootTools, hasLength(1));
      final ns = rootTools.single as Map<String, dynamic>;
      expect(ns['type'], 'namespace');
      expect(ns['name'], 'starmd');
      expect(
        (ns['tools'] as List).map((t) => (t as Map)['name']).toSet(),
        expectedTools,
      );
      final outputs = (server.bodies.last['input'] as List)
          .where((item) => (item as Map)['type'] == 'function_call_output')
          .cast<Map<String, dynamic>>()
          .toList();
      expect(outputs.single['namespace'], 'starmd');
      expect(outputs.single['name'], 'create_directory');
      expect(jsonDecode(outputs.single['output'] as String), {
        'status': 'ok',
        'path': 'sub_created',
      });
      expect(
        await (await store.resolveDirectory('sub_created')).exists(),
        isTrue,
      );
    });

    test('No hidden intent/keyword gate blocks prompts starting with todo/待办 directory names', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('todo');
      final (models, model) = await createRegistryModel(
        fixture,
        server,
        ModelProtocol.chatCompletions,
      );
      addTearDown(models.dispose);

      final service = AiRequestService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('Unused'),
        transport: ModelHttpTransport(clientFactory: server.client),
        directoryAction: diskDirectoryAction(store),
      );

      await service.respond(
        ChatRequest(
          workspace: store.root.absolute.path,
          model: model,
          prompt: 'todo 目录重命名为 archive',
          paths: const [],
          folder: '',
        ),
        ChatCancellation(),
        (_) {},
      );

      // Product requirement 一.2 & 二: No keyword/intent recognition may hide
      // directory tools when a folder is authorized.
      expect(
        server.bodies.first.containsKey('tools'),
        isTrue,
        reason: 'Directory prompt starting with "todo" was intercepted by ConversationNote and stripped of all tools',
      );
    });
  });

  group('Section 四: Continuous 5-Step Operations & Failure Feedback', () {
    late HttpOverrides? priorHttp;
    late ModelServer server;

    setUp(() async {
      priorHttp = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      server = await ModelServer.create();
    });

    tearDown(() async {
      await server.close();
      HttpOverrides.global = priorHttp;
    });

    for (final singleBatch in [true, false]) {
      test(
        '5-step A/B -> rename A to C -> move C to B/C -> create B/C/D succeeds in ${singleBatch ? "one batch" : "five sequential rounds"}',
        () async {
          final fixture = await IsolatedWorkspace.create();
          addTearDown(fixture.dispose);
          final store = fixture.store;
          final (models, model) = await createRegistryModel(
            fixture,
            server,
            ModelProtocol.chatCompletions,
          );
          addTearDown(models.dispose);

          const steps = [
            ('create_directory', {'path': 'A'}),
            ('create_directory', {'path': 'B'}),
            ('rename_directory', {'path': 'A', 'new_name': 'C'}),
            ('move_directory', {'path': 'C', 'destination': 'B/C'}),
            ('create_directory', {'path': 'B/C/D'}),
          ];
          var round = 0;
          server.handler = (request) async {
            startModelSse(request.response);
            if (singleBatch) {
              if (round == 0) {
                for (final (i, step) in steps.indexed) {
                  writeChatTool(request.response, i, step.$1, step.$2);
                }
                finishChatSse(request.response, tools: true);
              } else {
                writeChatDelta(request.response, '五步目录操作已完成。');
                finishChatSse(request.response);
              }
            } else {
              if (round < steps.length) {
                final step = steps[round];
                writeChatTool(request.response, 0, step.$1, step.$2);
                finishChatSse(request.response, tools: true);
              } else {
                writeChatDelta(request.response, '五轮连续目录操作已完成。');
                finishChatSse(request.response);
              }
            }
            round++;
          };

          final service = AiRequestService(
            models: models,
            currentStore: () => store,
            document: (_) => throw StateError('Unused'),
            transport: ModelHttpTransport(clientFactory: server.client),
            directoryAction: diskDirectoryAction(store),
          );

          final reply = await service.respond(
            ChatRequest(
              workspace: store.root.absolute.path,
              model: model,
              prompt: '创建A和B，把A改名C，移到B下，再在B/C下创建D',
              paths: const [],
              folder: '',
            ),
            ChatCancellation(),
            (_) {},
          );

          expect(reply.text, contains('已完成'));
          final scan = await store.scan();
          expect(scan.directories, ['B', 'B/C', 'B/C/D']);
          expect(Directory(p.join(store.root.path, 'A')).existsSync(), isFalse);
          expect(Directory(p.join(store.root.path, 'C')).existsSync(), isFalse);
          expect(
            Directory(p.join(store.root.path, 'B', 'C', 'D')).existsSync(),
            isTrue,
          );
        },
      );
    }

    test('partial batch success followed by error reports exact per-call status and lets model self-correct', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final (models, model) = await createRegistryModel(
        fixture,
        server,
        ModelProtocol.chatCompletions,
      );
      addTearDown(models.dispose);

      var round = 0;
      server.handler = (request) async {
        startModelSse(request.response);
        if (round == 0) {
          writeChatTool(request.response, 0, 'create_directory', {
            'path': 'stage1',
          });
          // Fails because parent 'missing_box' does not exist yet.
          writeChatTool(request.response, 1, 'move_directory', {
            'path': 'stage1',
            'destination': 'missing_box/stage1',
          });
          finishChatSse(request.response, tools: true);
        } else if (round == 1) {
          writeChatTool(request.response, 0, 'create_directory', {
            'path': 'missing_box',
          });
          writeChatTool(request.response, 1, 'move_directory', {
            'path': 'stage1',
            'destination': 'missing_box/stage1',
          });
          finishChatSse(request.response, tools: true);
        } else {
          writeChatDelta(request.response, '已根据错误反馈补建父目录并完成移动。');
          finishChatSse(request.response);
        }
        round++;
      };

      final service = AiRequestService(
        models: models,
        currentStore: () => store,
        document: (_) => throw StateError('Unused'),
        transport: ModelHttpTransport(clientFactory: server.client),
        directoryAction: diskDirectoryAction(store),
      );

      await service.respond(
        ChatRequest(
          workspace: store.root.absolute.path,
          model: model,
          prompt: '创建 stage1 并移动到 missing_box/stage1',
          paths: const [],
          folder: '',
        ),
        ChatCancellation(),
        (_) {},
      );

      final round1Tools = (server.bodies[1]['messages'] as List)
          .where((m) => (m as Map)['role'] == 'tool')
          .map((m) => jsonDecode((m as Map)['content'] as String))
          .toList();
      expect(round1Tools, [
        {'status': 'ok', 'path': 'stage1'},
        {'status': 'invalid_path'},
      ]);
      expect((await store.scan()).directories, [
        'missing_box',
        'missing_box/stage1',
      ]);
    });
  });

  group('Section 五: Path & Data Security Boundaries', () {
    test('blocks traversal, drive letters, reserved names, symlinks/NTFS junctions, out-of-scope, and delete bypass parameters', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final outside = await Directory.systemTemp.createTemp(
        'starmd-outside-target-',
      );
      addTearDown(() async {
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      await File(p.join(outside.path, 'secret.md')).writeAsString('secret');
      await store.createDirectory('scoped');
      await store.createDirectory('scoped/real');
      await store.createDirectory('other');

      // Create a real Windows NTFS directory junction (requires no admin rights).
      final junctionPath = p.join(store.root.path, 'scoped', 'junction');
      final mklink = await Process.run('cmd', [
        '/c',
        'mklink',
        '/J',
        junctionPath,
        outside.path,
      ]);
      expect(mklink.exitCode, 0, reason: '${mklink.stderr}');

      final manager = WorkspaceManager(store);
      final tools = AiTools(
        [],
        null,
        [],
        directories: DirectoryTools(
          'scoped',
          (cmd) => diskDirectoryAction(store, confirmDelete: (_) => true)(
            ChatRequest(
              workspace: store.root.absolute.path,
              model: null,
              prompt: 'x',
              paths: const [],
              folder: 'scoped',
            ),
            cmd,
            () {},
          ),
        ),
      );

      Future<Map<String, dynamic>> invoke(
        String name,
        Map<String, Object?> args,
      ) async => jsonDecode(
        await tools.execute(ModelToolCall('c', name, jsonEncode(args))),
      ) as Map<String, dynamic>;

      for (final (tool, args, expectedStatus) in [
        ('create_directory', {'path': '../escape'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/../other/x'}, 'invalid_path'),
        ('create_directory', {'path': r'scoped\win'}, 'invalid_path'),
        ('create_directory', {'path': 'C:/Windows/Temp/x'}, 'invalid_path'),
        ('create_directory', {'path': '/etc/x'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/CON'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/nul.md'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/com1'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/trailing '}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/trailing.'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/bad:name'}, 'invalid_path'),
        ('create_directory', {'path': 'scoped/.git'}, 'invalid_path'),
        (
          'create_directory',
          {'path': 'scoped/.starmd-trash-123'},
          'invalid_path',
        ),
        // Scope boundaries: sibling folder, authorized folder itself, root
        ('create_directory', {'path': 'other/new'}, 'path_not_authorized'),
        ('delete_directory', {'path': 'scoped'}, 'path_not_authorized'),
        (
          'rename_directory',
          {'path': 'scoped', 'new_name': 'renamed_scope'},
          'path_not_authorized',
        ),
        (
          'move_directory',
          {'path': 'scoped', 'destination': 'other/scoped'},
          'path_not_authorized',
        ),
        ('delete_directory', {'path': ''}, 'invalid_path'),
        // Bypass parameters on delete_directory
        (
          'delete_directory',
          {'path': 'scoped/real', 'confirmed': true},
          'invalid_arguments',
        ),
        (
          'delete_directory',
          {'path': 'scoped/real', 'force': true},
          'invalid_arguments',
        ),
        // Unexposed purge tools
        ('purge_directory', {'path': 'scoped/real'}, 'tool_not_authorized'),
        ('empty_trash', <String, Object?>{}, 'tool_not_authorized'),
        // NTFS junction boundary: must reject create/rename/move/delete
        (
          'create_directory',
          {'path': 'scoped/junction/inside_outside'},
          'invalid_path',
        ),
        (
          'rename_directory',
          {'path': 'scoped/junction', 'new_name': 'hijacked'},
          'invalid_path',
        ),
        (
          'move_directory',
          {'path': 'scoped/junction', 'destination': 'scoped/real/j'},
          'invalid_path',
        ),
        ('delete_directory', {'path': 'scoped/junction'}, 'invalid_path'),
      ]) {
        expect(await invoke(tool, args), {
          'status': expectedStatus,
        }, reason: '$tool $args');
      }

      // External target behind NTFS junction must remain completely untouched.
      expect(
        await File(p.join(outside.path, 'secret.md')).readAsString(),
        'secret',
      );
      expect(
        await Directory(p.join(outside.path, 'inside_outside')).exists(),
        isFalse,
      );
      expect(manager.trash, isEmpty);
    });

    test('blocks LLM directory mutations on internal .starmd application metadata directory', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      // Simulate StarMD's internal Wiki SQLite snapshot directory (.starmd/wiki.sqlite).
      final internalDir = Directory(p.join(store.root.path, '.starmd'));
      await internalDir.create();
      final wikiDb = File(p.join(internalDir.path, 'wiki.sqlite'));
      await wikiDb.writeAsString('sqlite-internal-header');

      final tools = AiTools(
        [],
        null,
        [],
        directories: DirectoryTools(
          '',
          (cmd) => diskDirectoryAction(store)(
            ChatRequest(
              workspace: store.root.absolute.path,
              model: null,
              prompt: 'x',
              paths: const [],
              folder: '',
            ),
            cmd,
            () {},
          ),
        ),
      );

      final res = jsonDecode(
        await tools.execute(
          ModelToolCall(
            'c1',
            'rename_directory',
            jsonEncode({'path': '.starmd', 'new_name': 'exposed_starmd'}),
          ),
        ),
      ) as Map<String, dynamic>;

      // Section 五: .git 和应用内部管理目录必须拒绝目录工具篡改（含大写、嵌套、重命名目标及删除）
      expect(res['status'], 'invalid_path');
      for (final (tool, badArgs) in [
        ('create_directory', {'path': '.STARMD'}),
        ('create_directory', {'path': 'docs/.starmd'}),
        ('create_directory', {'path': '.starmd/sub'}),
        ('rename_directory', {'path': 'docs', 'new_name': '.STARMD'}),
        ('move_directory', {'path': 'docs', 'destination': '.starmd'}),
        ('delete_directory', {'path': '.starmd'}),
      ]) {
        await store.createDirectory('docs').catchError((_) {});
        final checkRes = jsonDecode(
          await tools.execute(ModelToolCall('c2', tool, jsonEncode(badArgs))),
        ) as Map<String, dynamic>;
        expect(checkRes['status'], 'invalid_path', reason: '$tool $badArgs');
      }
      // Internal Wiki snapshot validation path must still work without regression.
      await store.validateRepositoryPath(DocumentStore.wikiSnapshotPath);
      expect(await wikiDb.exists(), isTrue);
      expect(
        await Directory(p.join(store.root.path, 'exposed_starmd')).exists(),
        isFalse,
      );
    });

    test('revoked historical context does not become active again after directory operations', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('docs');
      await store.import('docs/secret.md', utf8.encode('# Secret\n'));
      await store.import('docs/public.md', utf8.encode('# Public\n'));

      final session = ChatSession(store.root.absolute.path);
      addTearDown(session.dispose);
      session.updateIndex(['docs/public.md', 'docs/secret.md']);
      session.chooseFolder('docs');
      session.attach('docs/secret.md');

      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.custom,
        name: 'Local',
        model: 'm',
        endpoint: 'https://127.0.0.1:9999/v1',
        protocol: ModelProtocol.chatCompletions,
      );
      session.draft.text = 'Read secret';
      await session.send(model, _StaticResponder('Secret answer'));
      expect(session.turns.single.state, ChatTurnState.complete);

      // User revokes secret.md attachment, then performs directory mutations
      // and even re-attaches secret.md later: the revoked turn must NEVER
      // re-enter history.
      session.detach('docs/secret.md');
      session.renameDirectory('docs/sub_a', 'docs/sub_b');
      session.attach('docs/secret.md');
      session.draft.text = 'Follow-up after directory op';
      final nextReq = session.prepareRequest(model);
      expect(nextReq.history, isEmpty);
    });
  });

  group('Section 六: WikiSourceTools & Document Session Regression', () {
    test('AiTools.retireDirectory retires snapshots, unread ranges, and git proposals on moved directory', () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('dirA');
      await store.import('dirA/a.md', utf8.encode('# A\ncontent'));
      await store.import('keep.md', utf8.encode('# Keep\ncontent'));

      final sessionA = await store.open('dirA/a.md');
      final sourceA = SourceTextController(sessionA);
      final liveA = await LiveDocumentController.create(sourceA);
      final sessionK = await store.open('keep.md');
      final sourceK = SourceTextController(sessionK);
      final liveK = await LiveDocumentController.create(sourceK);
      addTearDown(() {
        liveA.dispose();
        sourceA.dispose();
        sessionA.dispose();
        liveK.dispose();
        sourceK.dispose();
        sessionK.dispose();
      });

      final snapA = await AiDocumentSnapshot.capture(store, liveA, null);
      final snapK = await AiDocumentSnapshot.capture(store, liveK, null);
      final tools = AiTools(
        [snapA, snapK],
        {
          'index': {'paths': <String>[], 'diff': ''},
          'worktree': {
            'paths': ['dirA/a.md'],
            'diff': 'diff',
          },
        },
        ['dirA/a.md', 'keep.md'],
        folderPaths: {'dirA/a.md', 'keep.md'},
      );

      await tools.execute(
        ModelToolCall(
          'e1',
          'propose_markdown_edit',
          jsonEncode({
            'path': 'dirA/a.md',
            'edits': [
              {'old_text': 'content', 'new_text': 'updated'},
            ],
          }),
        ),
      );
      await tools.execute(
        ModelToolCall(
          'e2',
          'propose_markdown_edit',
          jsonEncode({
            'path': 'keep.md',
            'edits': [
              {'old_text': 'content', 'new_text': 'kept updated'},
            ],
          }),
        ),
      );
      expect(tools.edits, hasLength(2));

      tools.retireDirectory('dirA');
      expect(tools.folderPaths, {'keep.md'});
      expect(tools.documents.map((d) => d.path), ['keep.md']);
      expect(tools.edits.map((e) => e.snapshot.path), ['keep.md']);
      expect(tools.gitRetired, isTrue);
    });
  });
}

class _StaticResponder implements ChatResponder {
  const _StaticResponder(this.text);
  final String text;
  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async => ChatReply(text);
}
