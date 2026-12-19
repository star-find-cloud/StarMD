import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  final toggle = find.byKey(const ValueKey('auto-save'));
  final banner = find.byKey(const ValueKey('external-banner'));

  testWidgets(
    'auto save is visible and can be turned off at Android phone width',
    (tester) async {
      final app = await _App.create(tester, size: const Size(360, 740));
      await app.launch();
      await app.settings();
      expect(toggle.hitTestable(), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await app.tap(toggle);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await app.close();
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'auto save changes only the worktree, leaving the Git index and HEAD alone',
    (tester) async {
      final app = await _App.create(tester);
      Future<ProcessResult> git(List<String> args) async =>
          (await tester.runAsync(
            () =>
                Process.run('git', args, workingDirectory: app.store.root.path),
          ))!;
      await app.launch();
      await app.open();
      expect((await git(['init', '-q'])).exitCode, 0);
      expect((await git(['add', 'note.md'])).exitCode, 0);
      await app.edit('worktree only');
      await app.until(() => !app.editor.source.session.dirty);
      expect(await app.disk(), 'worktree only');
      expect((await git(['show', ':note.md'])).stdout, 'base');
      expect((await git(['rev-parse', '--verify', 'HEAD'])).exitCode, isNot(0));
      await app.close();
    },
  );

  testWidgets('new users get auto save and the last input resets one second', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await app.launch();
    await app.settings();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await app.documents();
    await app.open();
    await app.edit('one');
    await app.wait(600);
    expect(await app.disk(), 'base');
    expect(await app.copies('editing'), ['one']);
    await app.edit('two');
    await app.wait(600);
    expect(await app.disk(), 'base');
    await app.wait(700);
    expect(app.editor.source.session.dirty, isFalse);
    expect(await app.disk(), 'two');
    await app.exit();
    expect(await app.copies('editing'), isEmpty);
    expect(await app.copies('previous'), ['base']);
    await app.close();
  });

  testWidgets('idle saves stay quiet and an explicit save confirms once', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await app.launch();
    await app.open();
    for (final revision in ['first sentence', 'second sentence']) {
      await app.edit(revision);
      await app.until(
        () =>
            !app.editor.source.session.dirty &&
            find.byKey(const ValueKey('document-saving')).evaluate().isEmpty,
      );
      await tester.pump();
      expect(await app.disk(), revision);
      expect(find.byKey(const ValueKey('document-dirty')), findsNothing);
      expect(find.text('Saved'), findsNothing);
    }
    await app.edit('explicit');
    await app.tap(find.text('Save'));
    await app.until(() => find.text('Saved').evaluate().isNotEmpty);
    expect(find.text('Saved'), findsOneWidget);
    expect(await app.disk(), 'explicit');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Saved'), findsNothing);
    await app.close();
  });

  testWidgets('existing workspace stays manual and Ctrl+S saves immediately', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await tester.runAsync(app.manager.load);
    await app.launch();
    await app.settings();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await app.documents();
    await app.open();
    await app.edit('manual');
    await app.wait(1250);
    expect(await app.disk(), 'base');
    expect(await app.copies('editing'), ['manual']);
    await tester.runAsync(() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
    });
    await app.until(() => !app.editor.source.session.dirty);
    expect(await app.disk(), 'manual');
    await app.until(() => find.text('Saved').evaluate().isNotEmpty);
    expect(find.text('Saved'), findsOneWidget);
    await app.exit();
    expect(await app.copies('editing'), isEmpty);
    expect(await app.copies('previous'), ['base']);
    await app.close();
  });

  testWidgets(
    'off persists and restarting never applies a backup automatically',
    (tester) async {
      final app = await _App.create(tester);
      await app.launch();
      await app.settings();
      await app.tap(toggle);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await app.documents();
      await app.open();
      await app.edit('history');
      await app.wait(1200);
      await app.exit();
      expect(await app.disk(), 'base');
      expect(await app.copies('editing'), ['history']);
      await app.close();

      await app.launch();
      await app.open();
      expect(app.editor.source.text, 'base');
      expect(app.editor.source.session.dirty, isFalse);
      expect(await app.copies('recovery'), ['history']);
      await app.tap(find.byTooltip('Back'));
      await app.settings();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await app.tap(toggle);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await app.documents();
      await app.open();
      expect(app.editor.source.text, 'base');
      await app.wait(1250);
      await app.blur();
      await app.tap(find.byTooltip('Back'));
      await app.exit();
      expect(await app.disk(), 'base');
      expect(await app.copies('recovery'), ['history']);
      await app.close();

      await app.launch();
      await app.open();
      expect(app.editor.source.text, 'base');
      await app.edit('continued');
      await app.until(() => !app.editor.source.session.dirty);
      expect(await app.disk(), 'continued');
      await app.exit();
      expect(await app.copies('recovery'), ['history']);
      expect(await app.copies('previous'), ['base']);
      await app.close();
    },
  );

  testWidgets('blur and normal exit save without waiting for idle', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await app.launch();
    await app.open();
    await app.edit('blurred');
    await app.blur();
    expect(await app.disk(), 'blurred');
    expect(find.text('Saved'), findsNothing);
    await app.edit('exiting');
    await app.exit();
    expect(await app.disk(), 'exiting');
    expect(await app.copies('editing'), isEmpty);
    expect((await app.copies('previous')).last, 'blurred');
    await app.close();
  });

  testWidgets('document and workspace switches flush before the idle timer', (
    tester,
  ) async {
    final app = await _App.create(tester);
    final other = Directory('${app.fixture.container.path}/other');
    await tester.runAsync(() async {
      await other.create();
      await File('${other.path}/elsewhere.md').writeAsString('external');
      await app.manager.openDirectory(other.path, activate: false);
      final settings = PreferencesStore(
        File('${app.manager.managed.path}/preferences.json'),
      );
      await settings.load();
      await settings.save(Preferences(autoSave: true));
    });
    final id = app.manager.entryForRoot(other.path)!.id;
    await app.launch();
    await app.open();
    await app.edit('leaving note');
    await app.tap(find.byTooltip('Back'));
    await app.open('b.md');
    expect(await app.disk(), 'leaving note');
    await app.edit('leaving workspace');
    await app.tap(find.byTooltip('Back'));
    await app.tap(find.byKey(ValueKey('workspace-root:$id')));
    await app.until(() => find.text('elsewhere.md').evaluate().isNotEmpty);
    await app.until(() => find.text('external').evaluate().isNotEmpty);
    expect(await tester.runAsync(app.b.readAsString), 'leaving workspace');
    expect(await app.copies('editing'), isEmpty);
    expect(await app.copies('previous'), unorderedEquals(['base', 'other']));
    await app.close();
  });

  testWidgets('composition never saves preedit even on losing focus', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await app.launch();
    await app.open();
    await tester.runAsync(() async {
      app.editor.input.receive(
        const TextEditingValue(
          text: 'ni',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
    });
    await app.wait(1250);
    expect(app.editor.input.composing, isTrue);
    expect(await app.disk(), 'base');
    await app.blur();
    expect(await app.disk(), 'base');
    await tester.runAsync(() async {
      app.editor.input.receive(
        const TextEditingValue(
          text: '你',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
    });
    await app.until(() => !app.editor.source.session.dirty);
    expect(await app.disk(), '你');
    await app.close();
  });

  testWidgets('a queued auto save never overwrites a newer external version', (
    tester,
  ) async {
    final app = await _App.create(tester);
    await app.launch();
    await app.open();
    late Completer<void> release;
    await tester.runAsync(() async {
      release = Completer<void>();
      unawaited(app.store.queue.run(() => release.future));
    });
    try {
      await app.edit('mine');
      await app.wait(1150);
      expect(await app.disk(), 'base');
      await tester.runAsync(() => app.file.writeAsString('theirs'));
    } finally {
      release.complete();
    }
    await app.until(() => banner.evaluate().isNotEmpty);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Saved'), findsNothing);
    expect(app.editor.source.text, 'mine');
    await app.blur();
    await app.exit();
    expect(await app.disk(), 'theirs');
    expect(await app.copies('editing'), ['mine']);
    expect(await app.copies('previous'), isEmpty);
    await app.close();
  });

  testWidgets('failed auto save keeps its backup and manual retry succeeds', (
    tester,
  ) async {
    final app = await _App.create(tester);
    var failWrites = true;
    var attempts = 0;
    app.store = DocumentStore(
      app.store.root,
      app.store.queue,
      replace: (temporary, target) async {
        attempts++;
        if (failWrites) throw const FileSystemException('injected failure');
        await temporary.rename(target.path);
      },
    );
    await app.launch();
    await app.open();
    await app.edit('preserved');
    await app.until(() => attempts > 0);
    await app.wait(200);
    expect(app.editor.source.session.dirty, isTrue);
    expect(await app.disk(), 'base');
    expect(await app.copies('editing'), ['preserved']);
    expect(find.byKey(const ValueKey('document-dirty')), findsOneWidget);
    expect(find.textContaining('Save failed'), findsOneWidget);
    expect(find.text('Saved'), findsNothing);
    await app.tap(find.text('Retry save'));
    await app.until(() => attempts == 2);
    await app.wait(200);
    expect(await app.disk(), 'base');
    failWrites = false;
    await app.tap(find.text('Retry save'));
    await app.until(() => !app.editor.source.session.dirty);
    expect(await app.disk(), 'preserved');
    await app.exit();
    expect(await app.copies('editing'), isEmpty);
    expect(await app.copies('previous'), ['base']);
    await app.close();
  });

  testWidgets(
    'an edit during replacement survives and saves on the next turn',
    (tester) async {
      final app = await _App.create(tester);
      late Completer<void> release;
      var writes = 0;
      await tester.runAsync(() async {
        release = Completer<void>();
        app.store = DocumentStore(
          app.store.root,
          app.store.queue,
          replace: (temporary, target) async {
            if (++writes == 1) await release.future;
            await temporary.rename(target.path);
          },
        );
      });
      await app.launch();
      await app.open();
      try {
        await app.edit('saving');
        await app.until(() => writes == 1);
        await tester.pump();
        expect(find.byKey(const ValueKey('document-saving')), findsOneWidget);
        await app.edit('next edit');
      } finally {
        release.complete();
      }
      await app.until(() => writes == 2 && !app.editor.source.session.dirty);
      await tester.pump();
      expect(find.byKey(const ValueKey('document-saving')), findsNothing);
      expect(find.byKey(const ValueKey('document-dirty')), findsNothing);
      expect(find.text('Saved'), findsNothing);
      expect(await app.disk(), 'next edit');
      await app.exit();
      expect(await app.copies('editing'), isEmpty);
      expect((await app.copies('previous')).last, 'saving');
      await app.close();
    },
  );
}

class _App {
  _App(this.tester, this.fixture) : store = fixture.store;
  final WidgetTester tester;
  final IsolatedWorkspace fixture;
  DocumentStore store;
  late final manager = WorkspaceManager(store);
  late final file = File('${store.root.path}/note.md');
  late final b = File('${store.root.path}/b.md');

  LiveDocumentController get editor => tester
      .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
      .controller;

  static Future<_App> create(
    WidgetTester tester, {
    Size size = const Size(1100, 950),
  }) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final app = _App(tester, fixture);
    await tester.runAsync(() async {
      await app.file.writeAsString('base');
      await app.b.writeAsString('other');
    });
    return app;
  }

  Future<void> launch() async {
    await tester.runAsync(() => tester.pumpWidget(StarMdApp(store: store)));
    await until(() => find.text('b.md').hitTestable().evaluate().isNotEmpty);
  }

  Future<void> open([String path = 'note.md']) async {
    await tap(find.text(path).hitTestable().last);
    await until(() => find.byType(LiveDocumentEditor).evaluate().isNotEmpty);
    expect(editor.source.session.path, path);
  }

  Future<void> settings() async {
    await tap(find.text('Me'));
    await tap(find.text('Preferences'));
    expect(find.text('Auto save'), findsOneWidget);
  }

  Future<void> documents() async {
    await tap(find.byTooltip('Back'));
    await tap(find.text('MD'));
  }

  Future<void> tap(Finder finder) async {
    await until(() => finder.hitTestable().evaluate().isNotEmpty);
    await tester.runAsync(() => tester.tap(finder));
    await wait(75);
    await until(() => find.byType(LinearProgressIndicator).evaluate().isEmpty);
  }

  Future<void> edit(String value) async {
    await tester.runAsync(() async {
      editor.source.text = value;
    });
    await tester.pump();
    expect(editor.source.session.dirty, isTrue);
  }

  Future<void> blur() async {
    await tester.runAsync(() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    });
    await wait(300);
    await tester.runAsync(() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pump();
  }

  Future<void> exit() async {
    expect(
      await tester.runAsync(tester.binding.handleRequestAppExit),
      AppExitResponse.exit,
    );
  }

  Future<String> disk() async => (await tester.runAsync(file.readAsString))!;
  Future<List<String>> copies(String kind) async {
    final copies = (await tester.runAsync(
      () => privateBackups(manager.managed),
    ))!;
    return [
      for (final copy in copies)
        if (copy.kind == kind) copy.text,
    ];
  }

  Future<void> wait(int milliseconds) async {
    final duration = Duration(milliseconds: milliseconds);
    await tester.runAsync(() => Future<void>.delayed(duration));
    await tester.pump(duration);
    await tester.pump();
  }

  Future<void> until(bool Function() condition) async {
    for (var attempt = 0; attempt < 120; attempt++) {
      await wait(30);
      if (condition()) return;
    }
    fail('Auto save UI did not settle');
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
