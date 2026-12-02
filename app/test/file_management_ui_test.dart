import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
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

      await tester.runAsync(
        () => fixture.store.import('a.md', utf8.encode('# A\r\n')),
      );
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
  );

  testWidgets('create an empty folder then create a document inside it', (
    tester,
  ) async {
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
    await click(find.byTooltip('Import document'));
    await tester.pump(const Duration(milliseconds: 350));
    await click(find.text('New folder'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(TextField), 'Notes');
    await click(find.text('Confirm'));
    await settleIo();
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
    await tester.enterText(find.byType(TextField), 'Notes/new.md');
    await click(find.text('Confirm'));
    await settleIo();
    expect(await tester.runAsync(fixture.store.list), ['Notes/new.md']);
    expect(find.text('new.md'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
