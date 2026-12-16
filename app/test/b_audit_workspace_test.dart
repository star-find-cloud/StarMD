import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/document_audit.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets('B4-05 returning to the root expires progress before a click', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(const Size(1100, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final other = Directory('${fixture.container.path}/other');
    final manager = WorkspaceManager(fixture.store);
    await tester.runAsync(() async {
      await File('${fixture.store.root.path}/note.md')
          .writeAsString('line\n' * 15000);
      await other.create();
      await File('${other.path}/elsewhere.md').writeAsString('other');
      await manager.openDirectory(other.path, activate: false);
      await tester.pumpWidget(StarMdApp(store: fixture.store));
    });
    Future<void> visible(Finder finder) async {
      for (var i = 0; i < 160; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        if (finder.hitTestable().evaluate().isNotEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
      }
      fail('Not visible: $finder');
    }

    Future<void> tap(Finder finder) async {
      await visible(finder);
      await tester.runAsync(() => tester.tap(finder.hitTestable().first));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }

    await visible(find.text('note.md'));
    await tap(find.text('AI'));
    final page = tester.widget<ChatPage>(find.byType(ChatPage));
    final chat = page.session..attach('note.md');
    final task = DocumentAudit(local: true);
    await tester.runAsync(() => chat.send(null, page.responder, audit: task));
    await tester.pumpAndSettle();
    expect(
      task.canContinue,
      isTrue,
      reason: chat.turns.single.error.toString(),
    );
    final offset = task.references!.coveredUnits;
    expect(offset, 65536);
    await tap(find.text('MD'));
    expect(task.invalid, isFalse);
    final id = manager.entryForRoot(other.path)!.id;
    await tap(find.byKey(ValueKey('workspace-root:$id')));
    await visible(find.text('elsewhere.md'));
    await tap(find.byKey(const ValueKey('workspace-root:local')));
    await visible(find.text('note.md'));
    await tap(find.text('AI'));
    expect(tester.widget<ChatPage>(find.byType(ChatPage)).session, same(chat));
    expect(task.invalid, isTrue);
    expect(task.canContinue, isFalse);
    expect(task.references!.coveredUnits, offset);
    expect(find.textContaining('Progress is no longer valid'), findsOneWidget);
    expect(find.textContaining('Continue to the next section'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
