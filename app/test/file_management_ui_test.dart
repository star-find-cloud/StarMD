import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';

import 'support/legacy_journal.dart';

import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

Future<void> _waitForFileManagementWidget(
  WidgetTester tester,
  Finder finder,
) async {
  for (var attempt = 0; attempt < 60; attempt++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 35)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsWidgets);
}

Future<void> _showTreeRows(WidgetTester tester) async {
  // Keep both group headings and the nested rows below the backup entry
  // visible when comparing their vertical positions on the host.
  if (tester.binding is AutomatedTestWidgetsFlutterBinding) {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }
}

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets(
    'incomplete Git metadata leaves documents and project switching available',
    (tester) async {
      await _showTreeRows(tester);
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final manager = WorkspaceManager(fixture.store);
      final brokenRoot = Directory('${manager.managed.path}/repo-broken');
      await tester.runAsync(() async {
        await Directory('${brokenRoot.path}/.git/objects')
            .create(recursive: true);
        await File('${brokenRoot.path}/notes.md')
            .writeAsString('# Still readable');
        await manager.metadata.writeAsString(
          jsonEncode({
            'version': 2,
            'active': 'repo-broken',
            'repositories': [
              {'id': 'repo-broken', 'label': 'Broken'},
            ],
          }),
        );
        await fixture.store.import('local.md', utf8.encode('# Local'));
        await tester.pumpWidget(StarMdApp(store: fixture.store));
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pumpAndSettle();
      expect(find.text('notes.md'), findsWidgets);
      await _waitForFileManagementWidget(tester, find.text('# Still readable'));
      await tester.tap(find.text('Git'));
      await tester.pumpAndSettle();
      final problem = find.textContaining('Cannot open this Git repository');
      expect(problem, findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Refresh'));
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pumpAndSettle();
      expect(problem, findsOneWidget);
      await tester.tap(find.text('MD'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('workspace-root:local')));
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pumpAndSettle();
      expect(find.text('local.md'), findsWidgets);
      await _waitForFileManagementWidget(tester, find.text('# Local'));
      await tester.tap(find.text('Git'));
      await tester.pumpAndSettle();
      expect(problem, findsNothing);
      expect(
        await tester.runAsync(
          () => File('${brokenRoot.path}/.git/HEAD').exists(),
        ),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'rename an open document, keep its controller, cancel and confirm deletion',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      Future<void> settleIo() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 450)),
        );
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.runAsync(() async {
        await WorkspaceManager(fixture.store).load();
        await fixture.store.import('a.md', utf8.encode('# A\r\n'));
      });
      Future<void> click(Finder finder) async {
        await tester.runAsync(() async {
          await tester.tap(finder);
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.runAsync(() async {
        await tester.pumpWidget(StarMdApp(store: fixture.store));
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await settleIo();
      await click(find.text('AI'));
      await click(find.byTooltip('Attachments and context'));
      await click(find.text('Choose Markdown document'));
      await click(find.text('a.md').last);
      final chat = tester.widget<ChatPage>(find.byType(ChatPage)).session;
      expect(chat.references, ['a.md']);
      await click(find.text('MD'));
      await tester.longPress(find.text('a.md').first);
      await tester.pumpAndSettle();
      expect(
        find.text(
          Platform.isWindows ? 'Open in File Explorer' : 'Open in file manager',
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await click(find.text('a.md').first);
      await settleIo();
      final controller = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller;
      await tester.runAsync(() async {
        controller.source.text = '# Unsaved\n';
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pump();
      await click(find.byKey(const ValueKey('file-menu:a.md')));
      await click(find.text('Delete file'));
      await click(find.text('Cancel'));
      await settleIo();
      expect(controller.source.session.dirty, isTrue);
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/a.md').readAsString(),
        ),
        '# A\r\n',
      );
      await click(find.text('Save'));
      await settleIo();
      await click(find.byKey(const ValueKey('file-menu:a.md')));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Rename'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(find.byType(TextField), 'renamed.md');
      await click(find.text('Confirm'));
      await settleIo();
      expect(controller.source.session.path, 'renamed.md');
      expect(chat.references, ['renamed.md']);
      expect(
        tester
            .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
            .controller,
        same(controller),
      );
      await tester.runAsync(() async {
        controller.source.text = '# Updated\n';
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pump();
      await click(find.text('Save'));
      await settleIo();
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/renamed.md').readAsString(),
        ),
        '# Updated\r\n',
      );
      await click(find.byKey(const ValueKey('file-menu:renamed.md')));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Delete file'));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Cancel'));
      await settleIo();
      expect(await tester.runAsync(fixture.store.list), ['renamed.md']);
      await click(find.byKey(const ValueKey('file-menu:renamed.md')));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Delete file'));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Confirm'));
      await settleIo();
      expect(await tester.runAsync(fixture.store.list), isEmpty);
      expect(chat.references, ['renamed.md']);
      expect(chat.invalidReferences, ['renamed.md']);
      expect(find.byType(LiveDocumentEditor), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  directoryTreeTests();
}

void directoryTreeTests() {
  testWidgets(
    'Git switches between home projects and folders and configures origin inside Init',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final repo = Directory('${fixture.container.path}/existing');
      final linked = Directory('${fixture.container.path}/linked');
      final plain = Directory('${fixture.container.path}/notes');
      final nested = Directory('${linked.path}/docs');
      Future<String> git(String path, List<String> args) async {
        final result = await Process.run('git', [
          '-C',
          path,
          '-c',
          'user.name=Test',
          '-c',
          'user.email=test@example.invalid',
          '-c',
          'commit.gpgSign=false',
          ...args,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        return result.stdout.toString().trim();
      }

      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      Future<void> click(Finder finder) async {
        await tester.runAsync(() async {
          await tester.tap(finder);
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 400));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      late String head;
      final captureKey = GlobalKey();
      await tester.runAsync(() async {
        await repo.create();
        await plain.create();
        await git(repo.path, ['init', '-b', 'main']);
        await File('${repo.path}/note.md').writeAsString('committed');
        await git(repo.path, ['add', 'note.md']);
        await git(repo.path, ['commit', '-m', 'existing history']);
        head = await git(repo.path, ['rev-parse', 'HEAD']);
        await git(repo.path, ['worktree', 'add', '-b', 'review', linked.path]);
        await nested.create();
        final manager = WorkspaceManager(fixture.store);
        for (final dir in [repo, linked, plain, nested]) {
          await manager.openDirectory(dir.path);
        }
        await manager.select('local');
        await File('${repo.path}/note.md').writeAsString('local edit');
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: StarMdApp(store: fixture.store),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await tester.pumpAndSettle();
      await click(find.text('Git'));
      final picker = find.byKey(const ValueKey('git-workspace-picker'));
      Finder option(String name) => find.widgetWithText(ListTile, name);
      void expectInitOnly() {
        expect(find.text('Init'), findsOneWidget);
        for (final label in [
          'Pull',
          'Add',
          'Commit',
          'Push',
          'Merge',
          'History',
          'New branch',
          'Switch branch',
        ]) {
          expect(find.text(label), findsNothing);
        }
        expect(
          find.text('This directory has no Git repository.'),
          findsNothing,
        );
      }

      expectInitOnly();
      await click(find.byTooltip('Git tutorial'));
      expect(
        find.text('Choose a project or initialize a folder'),
        findsOneWidget,
      );
      expect(find.text('Save and stage a change'), findsOneWidget);
      await captureDirectoryEvidence(tester, captureKey, 'git-tutorial');
      await click(find.byTooltip('Back'));
      expectInitOnly();
      await click(picker);
      expect(find.text('Projects'), findsOneWidget);
      expect(find.text('Folders'), findsOneWidget);
      expect(
        tester.widget<ListTile>(option('Local documents')).selected,
        isTrue,
      );
      expect(option('notes'), findsOneWidget);
      await captureDirectoryEvidence(tester, captureKey, 'git-workspace-menu');
      await click(option('existing'));
      expect(find.text('existing / main'), findsOneWidget);
      expect(find.text('Init'), findsNothing);
      await click(find.text('New branch'));
      await tester.enterText(find.byType(TextField), 'discarded');
      await click(find.text('Cancel'));
      await click(find.text('New branch'));
      await tester.enterText(find.byType(TextField), 'feature/notes');
      await click(find.text('Confirm'));
      await _waitForFileManagementWidget(
        tester,
        find.text('existing / feature/notes'),
      );
      expect(find.text('existing / feature/notes'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          await git(repo.path, ['branch', '--show-current']),
          'feature/notes',
        );
        expect(await git(repo.path, ['rev-parse', 'HEAD']), head);
        expect(
          await git(repo.path, ['branch', '--list', 'discarded']),
          isEmpty,
        );
        expect(await File('${repo.path}/note.md').readAsString(), 'local edit');
      });
      await click(find.text('Switch branch'));
      await click(find.byKey(const ValueKey('branch-ref:heads/main')));
      expect(find.text('existing / main'), findsOneWidget);
      await captureDirectoryEvidence(tester, captureKey, 'git-directory');
      await click(find.byTooltip('Git tutorial'));
      await tester.scrollUntilVisible(find.text('Sync with a remote'), 100);
      expect(find.text('Sync with a remote'), findsOneWidget);
      await click(find.byTooltip('Back'));
      expect(find.text('existing / main'), findsOneWidget);
      await click(find.text('Add'));
      expect(find.byKey(const ValueKey('unstaged:note.md')), findsOneWidget);
      await click(find.byTooltip('Back'));
      await click(picker);
      await click(option('docs'));
      expect(find.text('Init'), findsNothing);
      await click(find.text('Open enclosing repository'));
      await click(find.text('Cancel'));
      expect(find.text('Open enclosing repository'), findsOneWidget);
      await click(find.text('Open enclosing repository'));
      await click(find.text('Confirm'));
      expect(find.text('linked / review'), findsOneWidget);
      expect(find.text('Init'), findsNothing);
      await click(picker);
      await click(option('notes'));
      expect(find.text('notes'), findsOneWidget);
      expectInitOnly();
      await captureDirectoryEvidence(
        tester,
        captureKey,
        'git-folder-init-only',
      );
      await click(find.text('Init'));
      await tester.enterText(find.byType(TextField), 'invalid-url');
      await click(find.text('Confirm'));
      expect(find.byType(AlertDialog), findsOneWidget);
      await click(find.text('Cancel'));
      expect(
        await tester.runAsync(() => Directory('${plain.path}/.git').exists()),
        isFalse,
      );
      await click(find.text('Init'));
      const url = 'https://example.invalid/team/notes.git';
      await tester.enterText(find.byType(TextField), url);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await captureDirectoryEvidence(tester, captureKey, 'git-init-origin');
      await click(find.text('Confirm'));
      expect(find.text('notes / main'), findsOneWidget);
      expect(find.text('Init'), findsNothing);
      expect(find.text('Commit'), findsOneWidget);
      await tester.runAsync(() async {
        expect(await git(repo.path, ['rev-parse', 'HEAD']), head);
        expect(await File('${repo.path}/note.md').readAsString(), 'local edit');
        expect(await File('${linked.path}/.git').exists(), isTrue);
        expect(await Directory('${nested.path}/.git').exists(), isFalse);
        expect(await git(plain.path, ['remote', 'get-url', 'origin']), url);
        expect(
          await git(plain.path, ['config', 'branch.main.remote']),
          'origin',
        );
        expect(
          await git(plain.path, ['config', 'branch.main.merge']),
          'refs/heads/main',
        );
        expect(await git(repo.path, ['remote']), isEmpty);
      });
      await click(picker);
      expect(
        tester.getTopLeft(option('notes')).dy,
        lessThan(tester.getTopLeft(find.text('Folders')).dy),
      );
      await click(option('Local documents'));
      expectInitOnly();
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('browsing a mixed Git repository only shows Markdown branches', (
    tester,
  ) async {
    await _showTreeRows(tester);
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final manager = WorkspaceManager(fixture.store);
    final captureKey = GlobalKey();
    const id = 'repo-example';
    final root = '${manager.managed.path}/$id';
    final secondRoot = '${manager.managed.path}/repo-second';
    Future<String> git(List<String> arguments) async {
      final result = await Process.run('git', ['-C', root, ...arguments]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      return result.stdout as String;
    }

    await tester.runAsync(() async {
      await fixture.store.createDirectory('personal');
      await fixture.store.import('personal/note.md', utf8.encode('# Note'));
      await Directory('$root/src/lib').create(recursive: true);
      await manager.metadata.writeAsString(
        jsonEncode({
          'version': 2,
          'active': id,
          'repositories': [
            {'id': id, 'label': 'Example'},
            {'id': 'repo-second', 'label': 'Second'},
          ],
        }),
      );
      await File('$root/src/lib/main.dart').writeAsString('void main() {}');
      await Directory('$root/docs/guide').create(recursive: true);
      await File('$root/docs/guide/README.MD').writeAsString('# Guide');
      await git(['init', '-b', 'main']);
      await git(['add', '.']);
      await git([
        '-c',
        'user.name=Test',
        '-c',
        'user.email=test@example.invalid',
        '-c',
        'commit.gpgSign=false',
        'commit',
        '-m',
        'Fixture',
      ]);
      await git(['branch', 'docs-review']);
      await git(['branch', 'topic/appendix']);
      await git(['clone', root, secondRoot]);
      final projectStore = await manager.load();
      final session = await projectStore.open('docs/guide/README.MD');
      session.edit('# Unsaved draft');
      await DraftStore(File('${manager.managed.path}/document-drafts.json'))
          .put(DocumentDraft.capture(projectStore, session));
      session.dispose();
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: StarMdApp(store: fixture.store),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pumpAndSettle();
    final project = find.byKey(const ValueKey('workspace-root:repo-example'));
    final branchMenu = find.byKey(const ValueKey('document-branch'));
    expect(
      find.descendant(of: branchMenu, matching: find.text('Example / main')),
      findsOneWidget,
    );
    Future<void> choose(Finder item) async {
      await tester.runAsync(() async {
        await tester.tap(item);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await choose(branchMenu);
    expect(find.text('Local branches in Example'), findsOneWidget);
    expect(find.text('Remote branches in Example'), findsOneWidget);
    await choose(find.text('docs-review'));
    // A migrated v1 recovery copy must survive checkout without blocking it.
    expect(
      await tester.runAsync(() => git(['branch', '--show-current'])),
      'docs-review\n',
    );
    expect(
      await tester.runAsync(() => git(['status', '--porcelain'])),
      isEmpty,
    );
    expect(find.byKey(const ValueKey('backup-hub')), findsOneWidget);
    final copies = (await tester.runAsync(
      () => privateBackups(manager.managed),
    ))!;
    expect(copies.single, (
      path: 'docs/guide/README.MD',
      kind: 'recovery',
      text: '# Unsaved draft',
    ));
    expect(
      find.descendant(
        of: branchMenu,
        matching: find.text('Example / docs-review'),
      ),
      findsOneWidget,
    );
    await choose(branchMenu);
    await choose(find.text('Update branch'));
    // A branch with no remote opens the same first-use settings as Git Pull.
    expect(find.text('Remote settings'), findsOneWidget);
    expect(find.text('Save and continue'), findsOneWidget);
    await choose(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => git(['remote'])), isEmpty);
    expect(
      find.descendant(of: project, matching: find.text('Example')),
      findsOneWidget,
    );
    expect(find.text('Projects'), findsOneWidget);
    expect(find.text('Local documents'), findsOneWidget);
    double headingY(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(headingY('Projects'), lessThan(headingY('Local documents')));
    await choose(find.byKey(const ValueKey('document-group-order')));
    expect(headingY('Local documents'), lessThan(headingY('Projects')));
    await choose(find.byKey(const ValueKey('document-group-order')));
    expect(headingY('Projects'), lessThan(headingY('Local documents')));
    await tester.tap(project);
    await tester.pumpAndSettle();
    expect(find.text('docs'), findsNothing);
    await tester.tap(project);
    await tester.pumpAndSettle();
    expect(find.text('src'), findsNothing);
    await tester.tap(find.text('docs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('guide'));
    await tester.pumpAndSettle();
    expect(find.text('README.MD'), findsOneWidget);
    await choose(branchMenu);
    await choose(find.byKey(const ValueKey('branch-project:repo-second')));
    expect(find.text('Remote branches in Second'), findsOneWidget);
    await captureDirectoryEvidence(tester, captureKey, 'branch-picker');
    expect(find.byKey(const ValueKey('branch-ref:heads/main')), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'appendix');
    await tester.pump();
    expect(find.byKey(const ValueKey('branch-ref:heads/main')), findsNothing);
    await choose(
      find.byKey(const ValueKey('branch-ref:remotes/origin/topic/appendix')),
    );
    expect(find.text('Second / topic/appendix'), findsOneWidget);
    await tester.runAsync(() async {
      expect((await git(['branch', '--show-current'])).trim(), 'docs-review');
      expect(
        (await git(['-C', secondRoot, 'rev-parse', '--abbrev-ref', '@{u}']))
            .trim(),
        'origin/topic/appendix',
      );
    });
    final local = find.byKey(const ValueKey('workspace-root:local'));
    final order = find.byKey(const ValueKey('document-group-order'));
    await tester.ensureVisible(order);
    await choose(order);
    await tester.ensureVisible(local);
    await tester.runAsync(() async {
      await tester.tap(local);
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pumpAndSettle();
    expect(find.text('personal'), findsOneWidget);
    expect(local, findsOneWidget);
    await tester.tap(find.text('personal'));
    await tester.pumpAndSettle();
    expect(find.text('note.md'), findsOneWidget);
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(local, findsOneWidget);
    expect(find.text('personal'), findsNothing);
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(find.text('note.md'), findsOneWidget);
    await choose(find.byKey(const ValueKey('document-group-order')));
    expect(local, findsOneWidget);
    expect(project, findsOneWidget);
    expect(find.text('docs'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('note.md'),
      160,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey(('document-list', 'local'))),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('note.md').hitTestable(), findsOneWidget);
    expect(
      await tester.runAsync(() => git(['status', '--porcelain'])),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'browse, create and move documents in the workspace directory tree',
    (tester) async {
      await _showTreeRows(tester);
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      final captureKey = GlobalKey();
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      Future<void> settleIo() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 450)),
        );
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) async {
        await tester.runAsync(() async {
          await tester.tap(finder);
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.runAsync(() async {
        await fixture.store.import('0.md', utf8.encode('# root\r\n'));
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: StarMdApp(store: fixture.store),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 450));
      });
      await settleIo();
      expect(find.byKey(const ValueKey('document-branch')), findsNothing);
      expect(find.text('New folder'), findsNothing);
      await click(find.byTooltip('Import document'));
      await click(find.text('New folder'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(find.byType(TextField), 'Notes');
      await click(find.text('Confirm'));
      await settleIo();
      expect(find.text('Notes'), findsOneWidget);
      await click(find.byTooltip('More'));
      await click(find.text('Hide folders without browsable files'));
      expect(find.text('Notes'), findsNothing);
      await click(find.byTooltip('More'));
      await click(find.text('Show folders without browsable files'));
      expect(find.text('Notes'), findsOneWidget);
      await click(find.byTooltip('Search filenames'));
      await tester.enterText(find.byType(TextField), '0.m');
      await click(find.byTooltip('Confirm search'));
      expect(find.text('Notes'), findsNothing);
      expect(find.text('0.md'), findsOneWidget);
      await click(find.byTooltip('Close search'));
      expect(find.text('Notes'), findsOneWidget);
      await click(find.byTooltip('Import document'));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('New document'));
      await tester.pump(const Duration(milliseconds: 350));
      await click(find.text('Notes').last);
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Notes/',
      );
      await tester.enterText(find.byType(TextField), 'Notes/new');
      await click(find.text('Confirm'));
      await settleIo();
      expect(await tester.runAsync(fixture.store.list), [
        '0.md',
        'Notes/new.md',
      ]);
      expect(find.text('new.md'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Notes')).dy,
        lessThan(tester.getTopLeft(find.text('0.md')).dy),
      );
      expect(find.text('New folder'), findsNothing);
      Future<void> folderMenu(String name, {bool touch = false}) async {
        final item = find.text(name);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        expect(item.hitTestable(), findsOneWidget);
        await tester.runAsync(() async {
          if (touch) {
            final gesture = await tester.startGesture(tester.getCenter(item));
            await Future<void>.delayed(const Duration(milliseconds: 700));
            await gesture.up();
          } else {
            await tester.tap(
              item,
              kind: ui.PointerDeviceKind.mouse,
              buttons: kSecondaryMouseButton,
            );
          }
        });
        await tester.pumpAndSettle();
      }

      await folderMenu('Notes');
      await click(find.text('New folder'));
      await tester.enterText(find.byType(TextField), 'Drafts');
      await click(find.text('Confirm'));
      await settleIo();
      expect(
        (await tester.runAsync(fixture.store.scan))!.emptyDirectories,
        contains('Notes/Drafts/'),
      );
      await folderMenu('Drafts', touch: true);
      await click(find.text('Rename'));
      await tester.enterText(find.byType(TextField), 'Archive');
      await click(find.text('Confirm'));
      await settleIo();
      await folderMenu('Archive', touch: true);
      expect(find.text('New document'), findsOneWidget);
      await click(find.text('New document'));
      await tester.enterText(find.byType(TextField), 'readme.MARKDOWN');
      await click(find.text('Confirm'));
      await settleIo();
      expect(find.text('readme.MARKDOWN'), findsOneWidget);
      await click(find.text('Notes'));
      expect(find.text('Archive'), findsNothing);
      await click(find.byKey(const ValueKey('file-menu:0.md')));
      await click(find.text('Move to folder'));
      await click(find.text('Notes/Archive'));
      await settleIo();
      expect(await tester.runAsync(fixture.store.list), [
        'Notes/Archive/0.md',
        'Notes/Archive/readme.MARKDOWN',
        'Notes/new.md',
      ]);
      expect(
        await tester.runAsync(
          () =>
              File('${fixture.store.root.path}/Notes/Archive/0.md')
                  .readAsString(),
        ),
        '# root\r\n',
      );
      expect(
        find.byKey(const ValueKey('file-menu:Notes/Archive/0.md')),
        findsOneWidget,
      );
      await captureDirectoryEvidence(tester, captureKey, 'directory-tree');
      await click(find.text('Me'));
      await click(find.text('Preferences'));
      await click(find.text('List'));
      await settleIo();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await click(find.text('MD'));
      await settleIo();
      expect(find.text('0.md'), findsOneWidget);
      await click(find.text('Notes'));
      expect(find.text('0.md'), findsNothing);
      await click(find.text('Notes'));
      await click(find.text('0.md'));
      await settleIo();
      expect(
        tester
            .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
            .controller
            .source
            .session
            .path,
        'Notes/Archive/0.md',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

Future<void> captureDirectoryEvidence(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  final evidence = Platform.environment['STARMDS_EVIDENCE'];
  if (evidence == null) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$evidence/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
