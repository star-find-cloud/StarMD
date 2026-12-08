import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/wiki/wiki_bootstrap.dart';
import 'package:starmd/wiki/wiki_evidence.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import 'support/isolated_workspace.dart';
import 'wiki_review_test.dart' show wikiTap, wikiUiStep;
import 'wiki_workspace_test.dart' show wikiTestGit;

class _Model extends ModelHttpTransport {
  final paths = <String>[];
  final inputs = <String>[];
  Future<void> Function(String)? beforeReply;
  String? reply;
  @override
  Future<String> send({
    required ModelConfig model,
    required String key,
    required List<Map<String, String>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
  }) async {
    final input = jsonDecode(messages.last['content']!) as Map;
    final path = input['path'] as String;
    paths.add(path);
    inputs.add(messages.last['content']!);
    await beforeReply?.call(path);
    cancellation.check();
    return reply ??
        jsonEncode([
          {
            'passage': 0,
            'concept': 'Duration',
            'facet': 'Rule',
            'claim': input['passages'][0]['text'],
          },
        ]);
  }
}

Future<ModelRegistry> _configure(Directory private) async {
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
  return registry;
}

void wikiBootstrapUiTest() {
  for (final resume in [false, true]) {
    testWidgets(
      resume
          ? 'restored project resumes after session authorization without opening Wiki'
          : 'build continues after leaving the Wiki page and reopens with evidence',
      (tester) async {
        tester.platformDispatcher.localesTestValue = const [Locale('en')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        if (!tester.testTextInput.isRegistered) {
          tester.testTextInput.register();
          addTearDown(tester.testTextInput.unregister);
        }
        final f = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(f.dispose);
        final private = WorkspaceManager(f.store).managed;
        final model = _Model(), release = Completer<void>();
        model.beforeReply = (_) => release.future;
        await tester.runAsync(() async {
          await f.store.import(
            'rules.md',
            utf8.encode('# Items\n\nThree turns.'),
          );
          final registry = await _configure(private);
          if (resume) {
            final previous = WikiBootstrap(
              WikiWorkspace(f.store, private),
              registry,
              _Model()..reply = 'incomplete',
              (_) => false,
            );
            await registry.authorize(
              registry.value.models.single,
              'fixture',
              remember: false,
            );
            await previous.start(authorized: registry.value.models.single);
            previous.dispose();
          }
          registry.dispose();
        });
        Future<void> tap(String text) => wikiTap(tester, find.text(text));
        await wikiUiStep(
          tester,
          () => tester.pumpWidget(
            StarMdApp(store: f.store, modelTransport: model),
          ),
        );
        await tap('Me');
        await tap('LLM model management');
        await tap('Custom');
        await tap('Authorization');
        await tester.enterText(
          find.byKey(const ValueKey('modelApiKey')),
          'synthetic',
        );
        await tap('Confirm');
        await wikiUiStep(tester, tester.pageBack);
        await tap('Git');
        expect(find.text('Wiki knowledge base'), findsNothing);
        await tap('AI');
        if (!resume) {
          await tap('Wiki knowledge base');
          await tap('Build project Wiki');
          expect(model.paths, isEmpty);
          await wikiTap(
            tester,
            find.textContaining('Wiki fixture · synthetic'),
          );
          expect(
            find.textContaining('Building in the background'),
            findsOneWidget,
          );
          expect(find.text('Cancel background build'), findsOneWidget);
          final rotation = find.byKey(const ValueKey('wikiBuildRotation'));
          double turns() =>
              tester.widget<RotationTransition>(rotation).turns.value;
          final before = turns();
          await tester.pump(const Duration(milliseconds: 200));
          expect(turns(), isNot(before));
          expect(find.text('Build project Wiki'), findsNothing);
          await wikiUiStep(tester, tester.pageBack);
        }
        expect(model.paths, ['rules.md']);
        final ws = WikiWorkspace(f.store, private);
        expect(await tester.runAsync(() => ws.hasSnapshot), false);
        release.complete();
        await tester.runAsync(() async {
          for (var i = 0; i < 100 && !await ws.hasSnapshot; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        });
        await tap('Wiki knowledge base');
        await tap('View build contents');
        for (
          var i = 0;
          i < 12 && find.text('Duration · Rule').evaluate().isEmpty;
          i++
        ) {
          await wikiUiStep(tester, () async {});
        }
        expect(find.text('Duration · Rule'), findsOneWidget);
        expect(find.byKey(const ValueKey('wikiBuildRotation')), findsNothing);
        expect(model.paths, ['rules.md']);
        expect(
          await tester.runAsync(
            () async => (await ws.relations()).single.claim,
          ),
          'Three turns.',
        );
        if (!resume) {
          final original = await tester.runAsync(() => ws.snapshotDigest);
          final blocked = Completer<void>();
          model.beforeReply = (_) => blocked.future;
          await tap('Rebuild Wiki');
          await wikiTap(
            tester,
            find.textContaining('Wiki fixture · synthetic'),
          );
          await tap('Cancel background build');
          blocked.complete();
          await wikiUiStep(tester, () async {});
          expect(find.text('Build stopped'), findsOneWidget);
          expect(await tester.runAsync(() => ws.snapshotDigest), original);
          model.beforeReply = null;
          await tester.runAsync(() async {
            await (await f.store.resolve('rules.md'))
                .writeAsString('Four turns.');
          });
          await tap('Rebuild Wiki');
          await wikiTap(
            tester,
            find.textContaining('Wiki fixture · synthetic'),
          );
          await wikiUiStep(tester, () async {});
          expect(
            await tester.runAsync(
              () async => (await ws.relations()).single.claim,
            ),
            'Four turns.',
          );
          await tap('Delete build');
          await tap('Cancel');
          expect(await tester.runAsync(() => ws.hasSnapshot), true);
          await tap('Delete build');
          await tap('Delete build');
          expect(find.text('Build project Wiki'), findsOneWidget);
          expect(await tester.runAsync(() => ws.hasSnapshot), false);
          expect(
            await tester.runAsync(
              () async => (await f.store.resolve('rules.md')).readAsString(),
            ),
            'Four turns.',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('first Wiki build', () {
    late IsolatedWorkspace f;
    late WikiWorkspace ws;
    late ModelRegistry models;
    late WikiBootstrap job;
    late _Model model;
    WikiBootstrap open() =>
        WikiBootstrap(ws, models, model, (path) => path.endsWith('hidden'));
    setUp(() async {
      f = await IsolatedWorkspace.create();
      ws = WikiWorkspace(f.store, WorkspaceManager(f.store).managed);
      models = await _configure(ws.privateRoot);
      await models.authorize(
        models.value.models.single,
        'synthetic',
        remember: false,
      );
      model = _Model();
      job = open();
      await f.store.import('a.md', [
        239,
        187,
        191,
        ...utf8.encode('# A\r\n\r\nFirst rule.'),
      ]);
      await f.store.import('b.md', utf8.encode('# B\n\nSecond rule.'));
    });
    tearDown(() async {
      job.dispose();
      models.dispose();
      await f.dispose();
    });
    test('limited single passage splits, never publishes partial result and reuses successful half', () async {
      await File('${f.store.root.path}/a.md')
          .writeAsString('a' * 128 + 'b' * 128);
      var attempt = 0;
      model.beforeReply = (_) async {
        attempt++;
        if (attempt == 1 || attempt > 2) {
          throw const AppError(AppErrorCode.modelOutputLimit);
        }
      };
      await job.start(authorized: models.value.models.single);
      expect(job.error, AppErrorCode.modelOutputLimit);
      expect(attempt, lessThanOrEqualTo(31));
      expect(await ws.hasSnapshot, false);
      final firstHalf = model.inputs[1];
      model.beforeReply = null;
      await job.start();
      expect(job.error, isNull);
      expect(await ws.hasSnapshot, true);
      expect(model.inputs.where((input) => input == firstHalf), hasLength(1));
    });
    test(
      'opens silently, resumes only approved files and skips completed Wiki',
      () async {
        await wikiTestGit(f.store.root, ['init', '-b', 'main']);
        await job.start();
        expect(model.paths, isEmpty);
        await Directory('${f.store.root.path}/hidden').create();
        await File('${f.store.root.path}/hidden/secret.md')
            .writeAsString('private');
        model.beforeReply = (path) async {
          if (path == 'b.md') {
            throw const AppError(AppErrorCode.modelTransportUnavailable);
          }
        };
        await job.start(authorized: models.value.models.single);
        expect(job.error, AppErrorCode.modelTransportUnavailable);
        expect(await ws.hasSnapshot, false);
        job.dispose();
        job = open();
        model.beforeReply = null;
        await f.store.import('later.md', utf8.encode('Not authorized'));
        await job.start();
        expect(job.error, isNull);
        expect(job.published, 2);
        expect(model.paths, ['a.md', 'b.md', 'b.md']);
        for (final row in await ws.relations()) {
          final source = await (await f.store.resolve(row.path)).readAsString();
          expect(locateWikiEvidence(row, source).status, WikiLocation.located);
        }
        await job.start(authorized: models.value.models.single);
        expect(model.paths, hasLength(3));
        expect(
          await wikiTestGit(f.store.root, ['diff', '--cached', '--name-only']),
          isEmpty,
        );
      },
    );
    test('source changes prevent publication and retry extracts only the changed input', () async {
      model.beforeReply = (path) async {
        if (path == 'b.md') {
          await (await f.store.resolve('a.md')).writeAsString('New rule.');
        }
      };
      await job.start(authorized: models.value.models.single);
      expect(job.error, AppErrorCode.fileChangedExternally);
      expect(await ws.hasSnapshot, false);
      model.beforeReply = null;
      await job.start();
      expect(job.published, 2);
      expect(model.paths, ['a.md', 'b.md', 'a.md']);
    });
    test(
      'rejects invalid citations and allows withdrawing the saved grant',
      () async {
        model.reply = '[{"passage":99}]';
        await job.start(authorized: models.value.models.single);
        expect(job.error, AppErrorCode.modelResponseInvalid);
        expect(await ws.hasSnapshot, false);
        await job.withdraw();
        await job.start();
        expect(model.paths, ['a.md']);
        expect(job.hasGrant, false);
      },
    );
    test('a concurrent edit survives rebuild and stale deletion', () async {
      await job.start(authorized: models.value.models.single);
      final original = (await ws.snapshotDigest)!;
      model.beforeReply = (_) async {
        model.beforeReply = null;
        await ws.edit(
          null,
          WikiRelation(
            'manual',
            'Concept',
            'a.md',
            wikiParagraphs('First rule.').single.digest,
            'Manual edit',
          ),
        );
      };
      await job.start(
        authorized: models.value.models.single,
        original: original,
      );
      expect(job.error, AppErrorCode.mergeStale);
      await expectLater(
        ws.deleteSnapshot(original),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.mergeStale,
          ),
        ),
      );
      expect((await ws.relations()).map((row) => row.id), contains('manual'));
    });
    test('Wiki created during extraction wins', () async {
      final peer = open();
      model.beforeReply = (path) async {
        model.beforeReply = null;
        await peer.start(authorized: models.value.models.single);
        final source = await (await f.store.resolve(path)).readAsString();
        final paragraph = wikiParagraphs(source).first;
        await ws.edit(
          null,
          WikiRelation(
            'manual',
            'Manual',
            path,
            paragraph.digest,
            'Keep',
            headingPath: paragraph.heading,
          ),
        );
      };
      await job.start(authorized: models.value.models.single);
      expect(job.error, AppErrorCode.mergeStale);
      expect((await ws.relations()).single.id, 'manual');
      expect(peer.error, AppErrorCode.repositoryBusy);
      peer.dispose();
    });
    test(
      'a destination created at the last instant is never overwritten',
      () async {
        final target = File('${f.store.root.path}/$wikiSnapshotPath');
        final git = await ws.bootstrapState();
        final paragraph = wikiParagraphs('First rule.').single;
        final row = WikiRelation(
          'row',
          'Rule',
          'a.md',
          paragraph.digest,
          'First rule.',
        );
        await expectLater(
          ws.publishBootstrap(git, {'row': row}, () async {
            await target.writeAsString('concurrent writer');
          }),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.mergeStale,
            ),
          ),
        );
        expect(await target.readAsString(), 'concurrent writer');
      },
    );
    test(
      'a branch switch stops further calls and preserves the other branch',
      () async {
        await wikiTestGit(f.store.root, ['init', '-b', 'main']);
        await wikiTestGit(f.store.root, ['add', 'a.md', 'b.md']);
        await wikiTestGit(f.store.root, ['commit', '-m', 'docs']);
        model.beforeReply = (_) async {
          await wikiTestGit(f.store.root, ['switch', '-c', 'other']);
        };
        await job.start(authorized: models.value.models.single);
        expect(job.error, AppErrorCode.mergeStale);
        expect(await ws.hasSnapshot, false);
        await job.start();
        expect(job.error, AppErrorCode.mergeStale);
        expect(model.paths, ['a.md']);
      },
    );
    test(
      'cancelling a live request also disables future automatic builds',
      () async {
        model.beforeReply = (_) => job.withdraw();
        await job.start(authorized: models.value.models.single);
        expect(job.error, isNull);
        expect(job.hasGrant, false);
        expect(await ws.hasSnapshot, false);
        await job.start();
        expect(model.paths, ['a.md']);
      },
    );
    test(
      'empty extraction reports zero without publishing an empty Wiki',
      () async {
        model.reply = '[]';
        await job.start(authorized: models.value.models.single);
        expect(job.published, 0);
        expect(await ws.hasSnapshot, false);
        await job.start();
        expect(model.paths, ['a.md', 'b.md']);
      },
    );
  });
  wikiBootstrapUiTest();
}
