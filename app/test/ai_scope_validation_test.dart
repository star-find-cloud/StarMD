import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

/// Counts the path resolutions and directory checks a scope check performs.
class _CountingStore extends DocumentStore {
  _CountingStore(super.root, super.queue);
  int resolves = 0, directories = 0;

  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) {
    resolves++;
    return super.resolve(relative, markdownOnly: markdownOnly);
  }

  @override
  Future<Directory> resolveDirectory(String relative) {
    directories++;
    return super.resolveDirectory(relative);
  }
}

/// readAiGitContext is the only workspace queue user inside one reply.
class _CountingQueue extends WorkspaceQueue {
  int runs = 0;

  @override
  Future<T> run<T>(Future<T> Function() operation) {
    runs++;
    return super.run(operation);
  }
}

class _Transport extends ModelHttpTransport {
  int calls = 0;
  late List<Map<String, Object?>> sent;
  Future<ModelTurn> Function(int call)? next;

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
  }) {
    sent = messages;
    return next?.call(++calls) ?? Future.value(const ModelTurn('done'));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const original = '# 标题\r\nallow token\nsecret outside range\r\n';
  late Directory container;
  late _CountingStore store;
  late _CountingQueue queue;
  late ModelRegistry models;
  late _Transport transport;
  late DocumentStore current;
  late Map<String, LiveDocumentController> controllers;
  late AiRequestService service;

  setUp(() async {
    container = await Directory.systemTemp.createTemp('starmd-scope-');
    final root = await Directory('${container.path}/workspace').create();
    store = _CountingStore(root, queue = _CountingQueue());
    await store.import('a.md', utf8.encode(original));
    await store.import('private.md', utf8.encode('PRIVATE_SENTINEL'));
    models = ModelRegistry(
      PreferencesStore(File('${container.path}/settings.json')),
    );
    await models.load();
    await models.addPreset(ModelProvider.deepseek);
    await models.authorize(models.selected!, 'synthetic-only', remember: false);
    transport = _Transport();
    current = store;
    controllers = {};
    service = AiRequestService(
      models: models,
      currentStore: () => current,
      document: (path) async {
        return controllers[path] ??= await LiveDocumentController.create(
          SourceTextController(await store.open(path)),
        );
      },
      transport: transport,
    );
    // Every reply starts from a repository; setup work stays out of the counts.
    await RepositoryService(store).execute(RepositoryCommand.init);
    queue.runs = 0;
    store
      ..resolves = 0
      ..directories = 0;
  });
  tearDown(() async {
    for (final controller in controllers.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    models.dispose();
    await container.delete(recursive: true);
  });

  ChatRequest folderRequest() => ChatRequest(
    workspace: store.root.absolute.path,
    model: models.selected!,
    prompt: 'synthetic request',
    paths: const ['a.md'],
    folder: '',
    folderPaths: const ['a.md', 'private.md'],
    includeGit: true,
  );
  ModelToolCall call(
    int index,
    String name, [
    Map<String, Object?> args = const {},
  ]) => ModelToolCall('c$index', name, jsonEncode(args));
  ModelTurn read(int index, int offset) => ModelTurn(
    '',
    calls: [
      call(index, 'read_markdown', {'path': 'a.md', 'offset': offset}),
    ],
  );
  Future<ChatReply> send() =>
      service.respond(folderRequest(), ChatCancellation(), (_) {});
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);

  /// Disk work observed at each request, and once more after the answer.
  Future<List<(int, int, int)>> trace(int rounds) async {
    final seen = <(int, int, int)>[];
    transport.next = (n) async {
      seen.add((store.resolves, store.directories, queue.runs));
      return n <= rounds ? read(n, n * 4) : const ModelTurn('done');
    };
    await send();
    seen.add((store.resolves, store.directories, queue.runs));
    return seen;
  }

  test(
    'AG05 Markdown rounds add no disk or Git reads until the answer',
    () async {
      final seen = await trace(3);
      expect(transport.calls, 4);
      // Every request sees the same counters: one capture (resolve, open and
      // its own check), then before the first request the Git read, the full
      // check's folder check and the Git re-read, which resolve once each,
      // and the full check's disk read of the snapshot.
      expect(seen.take(4), everyElement((6, 3, 2)));
      // The answer repeats the folder check, the disk check and the Git read.
      expect(seen.last, (8, 5, 3));
    },
  );

  test(
    'AG05 a disk change during the last round discards the answer',
    () async {
      transport.next = (n) async {
        if (n == 1) return read(1, 0);
        await (await store.resolve('a.md')).writeAsString('external');
        return const ModelTurn('stale answer');
      };
      await expectLater(
        send(),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
    },
  );

  test('AG05 a Git change during the last round discards the answer', () async {
    final git = RepositoryService(store);
    await git.execute(RepositoryCommand.init);
    transport.next = (n) async {
      if (n == 1) return read(1, 0);
      // Only the index changes; the attached bytes stay as captured.
      await git.execute(RepositoryCommand.stage, path: 'a.md');
      return const ModelTurn('stale answer');
    };
    await expectLater(send(), throwsA(failure(AppErrorCode.aiContextChanged)));
  });

  test('AG05 Git tools re-read Git before their batch only', () async {
    transport.next = (n) async {
      // Requests 2 and 3 follow one plain read batch: Git was read before the
      // first request only. Each later request follows one Git batch.
      expect(queue.runs, n <= 2 ? 2 : n, reason: 'before request $n');
      return switch (n) {
        1 => read(1, 0),
        2 => ModelTurn('', calls: [call(2, 'git_status')]),
        3 => ModelTurn('', calls: [call(3, 'git_diff')]),
        // A mixed batch reads Git once for its Git tool.
        4 => ModelTurn(
          '',
          calls: [
            call(4, 'read_markdown', {'path': 'a.md', 'offset': 8}),
            call(4, 'git_stage', {'path': 'a.md'}),
          ],
        ),
        5 => ModelTurn(
          '',
          calls: [
            call(5, 'git_commit', {'message': 'reviewed'}),
          ],
        ),
        _ => const ModelTurn('done'),
      };
    };
    final reply = await send();
    expect(reply.text, 'done');
    expect(reply.gitProposals.map((p) => p.kind), [
      AiGitProposalKind.stage,
      AiGitProposalKind.commit,
    ]);
    expect(transport.calls, 6);
    // Initial read, the full check before the first request, one read for each
    // of the four Git batches and the answer's full check. The plain read
    // batch before request 2 adds none.
    expect(queue.runs, 7);
    // Capture (resolve, open, own check), one resolve per Git read and the disk
    // check of the snapshot before the first request and before the answer.
    expect(store.resolves, 12);
    // One root check per Git read and the folder check before the first
    // request and before the answer. No batch checks the folder.
    expect(store.directories, 9);
  });

  test(
    'AG05 an external Git change blocks every Git tool before it runs',
    () async {
      final git = RepositoryService(store);
      await git.execute(RepositoryCommand.init);
      await git.execute(RepositoryCommand.stage, path: 'a.md');
      await git.execute(
        RepositoryCommand.commit,
        name: 'Synthetic',
        email: 'test@example.invalid',
        message: 'baseline',
      );
      for (final (index, name, args) in [
        (1, 'git_status', <String, Object?>{}),
        (2, 'git_diff', <String, Object?>{'section': 'worktree'}),
        (3, 'git_stage', <String, Object?>{'path': 'a.md'}),
        (4, 'git_commit', <String, Object?>{'message': 'reviewed'}),
      ]) {
        final before = transport.calls;
        transport.next = (n) async {
          if (n == before + 1) return read(1, 0);
          await (await store.resolve('a.md')).writeAsString('external $name');
          return ModelTurn('', calls: [call(index, name, args)]);
        };
        await expectLater(
          send(),
          throwsA(failure(AppErrorCode.aiContextChanged)),
          reason: name,
        );
        // The change is caught before the batch and before any further request.
        expect(transport.calls, before + 2, reason: name);
        await (await store.resolve('a.md')).writeAsString(original);
      }
    },
  );

  test(
    'AG05 revision, workspace and credential changes stop the next request',
    () async {
      // The change happens while the first answer is produced, before any
      // tool has run. No second request may be paid for.
      for (final (change, code) in <(Future<void> Function(), AppErrorCode)>[
        (
          () async => controllers['a.md']!.source.text += 'edited',
          AppErrorCode.aiContextChanged,
        ),
        (
          () async => current = DocumentStore(container, WorkspaceQueue()),
          AppErrorCode.aiContextChanged,
        ),
        (
          () async => await models.authorize(
            models.selected!,
            'other-key',
            remember: false,
          ),
          AppErrorCode.credentialScopeChanged,
        ),
      ]) {
        final before = transport.calls;
        transport.next = (n) async {
          if (n == before + 1) {
            await change();
            return read(1, 0);
          }
          return const ModelTurn('unreachable');
        };
        await expectLater(send(), throwsA(failure(code)));
        expect(transport.calls, before + 1);
        current = store;
      }
    },
  );

  test(
    'AG05 a revision changed between rounds never reaches a proposal',
    () async {
      transport.next = (n) async {
        if (n == 1) return read(1, 0);
        // The user edits while the model queues its change.
        controllers['a.md']!.source.text += 'edited';
        return ModelTurn(
          '',
          calls: [
            call(2, 'propose_markdown_edit', {
              'path': 'a.md',
              'edits': [
                {'old_text': 'token', 'new_text': 'changed'},
              ],
            }),
          ],
        );
      };
      await expectLater(
        send(),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
      // The stale batch is refused before it runs; no third request is paid.
      expect(transport.calls, 2);
      expect(controllers['a.md']!.source.session.text, contains('edited'));
    },
  );

  test(
    'git_diff pages one section and rejects an offset without section',
    () async {
      final git = <String, Object>{
        'index': {
          'diff': 'a' * 6000,
          'paths': ['a.md'],
        },
        'worktree': {
          'diff': 'b' * 6000,
          'paths': ['b.md'],
        },
      };
      final tools = AiTools([], git, ['a.md']);
      Future<Map<String, Object?>> run(Map<String, Object?> args) async =>
          jsonDecode(
            await tools.execute(
              ModelToolCall('call', 'git_diff', jsonEncode(args)),
            ),
          ) as Map<String, Object?>;
      // The model continues from next_offset_utf16 by passing it as offset;
      // a page needs the section that offset belongs to.
      expect((await run({'offset': 1}))['status'], 'invalid_arguments');
      final page = await run({'section': 'index', 'offset': 1});
      expect(page['status'], 'ok');
      expect((page['index'] as Map)['diff'], isNotEmpty);
      expect(page.containsKey('worktree'), isFalse);
    },
  );
}
