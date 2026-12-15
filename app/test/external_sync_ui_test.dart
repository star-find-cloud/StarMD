import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  final banner = find.byKey(const ValueKey('external-banner'));
  final indicator = find.byKey(const ValueKey('external-indicator'));
  final synced = find.text('External changes synced');

  group('visible Windows document', () {
    testWidgets(
      'resume checks the source and a rename never follows a namesake',
      (tester) async {
        final flow = await _Visible.open(tester);
        await tester.runAsync(() async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await flow.file.writeAsString('after resume');
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });
        await flow.until(() => flow.text == 'after resume');
        await tester.runAsync(() async {
          await flow.file.rename('${flow.file.parent.path}/renamed.md');
          await File('${flow.file.parent.path}/similar.md')
              .writeAsString('after resume');
        });
        await flow.until(
          () =>
              flow.controller.source.session.path == 'renamed.md' ||
              find.text('Locate file').evaluate().isNotEmpty,
        );
        expect(flow.controller.source.session.path, isNot('similar.md'));
        expect(flow.text, 'after resume');
        expect(await flow.backups(), isEmpty);
        await flow.close();
      },
    );

    testWidgets('Git restore follows the checkout and leaves no local diff', (
      tester,
    ) async {
      final flow = await _Visible.open(tester);
      Future<void> git(List<String> arguments) async {
        final result = await Process.run(
          'git',
          arguments,
          workingDirectory: flow.file.parent.path,
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await tester.runAsync(() async {
        await git(['init', '-q']);
        await flow.file.writeAsString('staged content');
        await git(['add', 'note.md']);
        await flow.file.writeAsString('base');
      });
      await flow.wait(500);
      await tester.runAsync(() => git(['restore', '--worktree', 'note.md']));
      await flow.until(() => flow.text == 'staged content');
      await tester.runAsync(() => git(['diff', '--exit-code']));
      expect(await flow.backups(), isEmpty);
      await flow.close();
    });

    testWidgets('save a copy keeps both conflicting versions', (tester) async {
      final flow = await _Visible.open(tester);
      await tester.runAsync(() async {
        flow.controller.source.text = 'draft';
      });
      await flow.write('disk');
      await flow.until(() => banner.evaluate().isNotEmpty);
      await flow.click('View differences');
      await flow.click('Save a new copy');
      await flow.click('Confirm');
      expect(await tester.runAsync(flow.file.readAsString), 'disk');
      expect(
        await tester.runAsync(
          File('${flow.file.parent.path}/note (1).md').readAsString,
        ),
        'draft',
      );
      expect(flow.text, 'draft');
      expect(indicator, findsOneWidget);
      expect((await flow.backups()).single, (
        path: 'note.md',
        kind: 'editing',
        text: 'draft',
      ));
      await flow.close();
    });

    testWidgets('bursts and temporary truncation or removal do not flash', (
      tester,
    ) async {
      final flow = await _Visible.open(tester);
      final original = flow.controller;
      await flow.write('part');
      await flow.wait(40);
      await flow.write('');
      await flow.wait(320);
      expect(flow.controller, same(original));
      expect(flow.text, 'base');
      await tester.runAsync(flow.file.delete);
      await flow.wait(320);
      expect(banner, findsNothing);
      expect(flow.controller, same(original));
      await flow.write('final 文档');
      await flow.until(() => flow.text == 'final 文档');
      expect(synced, findsOneWidget);
      expect(indicator, findsNothing);
      expect(flow.controller.source.session.dirty, isFalse);
      expect(await flow.backups(), isEmpty);
      await flow.close();
    });

    testWidgets(
      'same content stays quiet and reopening checks hidden changes',
      (tester) async {
        final flow = await _Visible.open(tester);
        final original = flow.controller;
        await flow.write('base');
        await flow.wait(750);
        expect(flow.controller, same(original));
        expect(synced, findsNothing);
        expect(banner, findsNothing);
        await tester.runAsync(() => tester.tap(find.byTooltip('Back')));
        await flow.until(
          () => find.byType(LiveDocumentEditor).evaluate().isEmpty,
        );
        await flow.write('edited while away');
        await flow.showDocument();
        await flow.until(() => flow.text == 'edited while away');
        expect(await flow.backups(), isEmpty);
        await flow.close();
      },
    );

    testWidgets('deletion and unreadable UTF-8 retain content until repaired', (
      tester,
    ) async {
      final flow = await _Visible.open(tester);
      await tester.runAsync(flow.file.delete);
      await flow.until(() => banner.evaluate().isNotEmpty);
      expect(flow.text, 'base');
      expect(indicator, findsOneWidget);
      expect(await tester.runAsync(flow.file.exists), isFalse);
      await flow.write('recreated');
      await flow.until(() => flow.text == 'recreated');
      expect(banner, findsNothing);
      await tester.runAsync(() => flow.file.writeAsBytes([0xff, 0xfe, 0xff]));
      await flow.until(() => banner.evaluate().isNotEmpty);
      expect(flow.text, 'recreated');
      expect(indicator, findsOneWidget);
      await flow.write('repaired');
      await flow.until(() => flow.text == 'repaired');
      expect(banner, findsNothing);
      expect(indicator, findsNothing);
      expect(await flow.backups(), isEmpty);
      await flow.close();
    });

    testWidgets(
      'disk matching unsaved input clears conflict and temporary backup',
      (tester) async {
        final flow = await _Visible.open(tester);
        await tester.runAsync(() async {
          flow.controller.source.text = 'local draft';
        });
        await flow.write('different disk');
        await flow.until(() => banner.evaluate().isNotEmpty);
        expect(flow.text, 'local draft');
        expect(flow.controller.source.session.dirty, isTrue);
        expect((await flow.backups()).single, (
          path: 'note.md',
          kind: 'editing',
          text: 'local draft',
        ));
        await flow.write('local draft');
        await flow.until(() => !flow.controller.source.session.dirty);
        expect(banner, findsNothing);
        expect(indicator, findsNothing);
        expect(flow.text, 'local draft');
        await tester.runAsync(tester.binding.handleRequestAppExit);
        expect(await flow.backups(), isEmpty);
        expect(await tester.runAsync(flow.file.readAsString), 'local draft');
        await flow.close();
      },
    );

    testWidgets(
      'defer keeps conflict, save rechecks before overwriting a newer version',
      (tester) async {
        final flow = await _Visible.open(tester);
        await tester.runAsync(() async {
          flow.controller.source.text = 'local';
        });
        await flow.write('their first edit');
        await flow.until(() => banner.evaluate().isNotEmpty);
        await flow.click('Later');
        expect(banner, findsNothing);
        expect(indicator, findsOneWidget);
        await tester.runAsync(() async {
          flow.controller.source.text = 'local again';
        });
        await flow.click('Save');
        expect(find.text('their first edit'), findsOneWidget);
        await flow.click('Overwrite disk');
        await flow.write('their second edit');
        await flow.click('Confirm');
        await flow.until(
          () => find.text('their second edit').evaluate().isNotEmpty,
        );
        expect(
          await tester.runAsync(flow.file.readAsString),
          'their second edit',
        );
        expect(flow.text, 'local again');
        await flow.click('Overwrite disk');
        await flow.click('Cancel');
        expect(
          await tester.runAsync(flow.file.readAsString),
          'their second edit',
        );
        await flow.click('View differences');
        await flow.click('Overwrite disk');
        await flow.click('Confirm');
        await flow.until(() => !flow.controller.source.session.dirty);
        expect(await tester.runAsync(flow.file.readAsString), 'local again');
        expect(indicator, findsNothing);
        await flow.wait(500);
        expect(synced, findsNothing);
        expect((await flow.backups()).single, (
          path: 'note.md',
          kind: 'previous',
          text: 'their second edit',
        ));
        await flow.close();
      },
    );

    testWidgets(
      'disk choice expires during confirmation and undo resumes following',
      (tester) async {
        final flow = await _Visible.open(tester);
        await tester.runAsync(() async {
          flow.controller.source.text = 'mine';
        });
        await flow.write('disk one');
        await flow.until(() => banner.evaluate().isNotEmpty);
        await flow.click('View differences');
        await flow.click(Strings(false).get('useDisk'));
        await flow.write('disk two');
        await flow.click('Confirm');
        await flow.until(() => find.text('disk two').evaluate().isNotEmpty);
        expect(flow.text, 'mine');
        await flow.click('Cancel');
        await tester.runAsync(() async {
          flow.controller.source.text = 'base';
        });
        await flow.until(() => flow.text == 'disk two');
        expect(indicator, findsNothing);
        expect(flow.controller.source.session.dirty, isFalse);
        expect(await tester.runAsync(flow.file.readAsString), 'disk two');
        await flow.close();
      },
    );

    testWidgets('external update waits for a Chinese composing transaction', (
      tester,
    ) async {
      final flow = await _Visible.open(tester);
      final editor = flow.controller;
      await tester.runAsync(() async {
        editor.input.receive(
          const TextEditingValue(
            text: 'ni',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 0, end: 2),
          ),
        );
      });
      expect(editor.input.composing, isTrue);
      await flow.write('external');
      await flow.wait(800);
      expect(flow.controller, same(editor));
      expect(editor.input.value.composing, const TextRange(start: 0, end: 2));
      expect(flow.text, 'ni');
      expect(banner, findsNothing);
      await tester.runAsync(() async {
        editor.input.receive(
          const TextEditingValue(
            text: '你',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
      });
      await flow.until(() => banner.evaluate().isNotEmpty);
      expect(flow.text, '你');
      expect(await tester.runAsync(flow.file.readAsString), 'external');
      await flow.close();
    });
  }, skip: !Platform.isWindows);
}

class _Visible {
  _Visible(this.tester, this.file, this.managed);
  final WidgetTester tester;
  final File file;
  final Directory managed;

  LiveDocumentController get controller => tester
      .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
      .controller;
  String get text => controller.source.session.text;

  static Future<_Visible> open(WidgetTester tester) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(const Size(1100, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final managed = WorkspaceManager(fixture.store).managed;
    final flow = _Visible(
      tester,
      File('${fixture.store.root.path}/note.md'),
      managed,
    );
    await flow.write('base');
    await tester.runAsync(
      () => tester.pumpWidget(StarMdApp(store: fixture.store)),
    );
    await flow.showDocument();
    return flow;
  }

  Future<void> showDocument() async {
    final note = find.text('note.md').hitTestable();
    await until(() => note.evaluate().isNotEmpty);
    await tester.runAsync(() => tester.tap(note.first));
    await until(() => find.byType(LiveDocumentEditor).evaluate().isNotEmpty);
  }

  Future<void> click(String label) async {
    final item = find.text(label).hitTestable();
    await until(() => item.evaluate().isNotEmpty);
    await tester.runAsync(() => tester.tap(item));
    await wait(100);
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> write(String text) async {
    await tester.runAsync(() => file.writeAsString(text, flush: true));
  }

  Future<List<({String path, String text, String kind})>> backups() async =>
      (await tester.runAsync(() => privateBackups(managed)))!;

  Future<void> wait(int milliseconds) async {
    final duration = Duration(milliseconds: milliseconds);
    await tester.runAsync(() => Future<void>.delayed(duration));
    await tester.pump(duration);
    await tester.pump();
  }

  Future<void> until(bool Function() condition) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      await wait(35);
      if (condition()) return;
    }
    fail('Visible document did not reach the expected state');
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
