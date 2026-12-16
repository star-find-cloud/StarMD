import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/chat_page.dart';

import 'support/isolated_workspace.dart';
import 'support/widget_chat_history_store.dart';

void main() {
  testWidgets(
    'StarMdApp tracks a selected passage and revokes access when it changes',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const mapPath = 'map.md';
      const mapOriginal = '# Map\nSECRET_MAP_BODY\nOLD_FIRST_RULE\nFooter\n';

      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() async {
        await fixture.store.import(mapPath, utf8.encode(mapOriginal));
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
        );
        await registry.load();
        await registry.setDisplay(language: 'zh', autoSave: true, dark: false);
        registry.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 55));
          await tester.pump(const Duration(milliseconds: 220));
        });
      }

      Future<void> until(bool Function() ok, String label) async {
        for (var i = 0; i < 90; i++) {
          await settle();
          if (ok()) return;
        }
        fail(label);
      }

      Future<void> tap(Finder finder) async {
        await until(
          () => finder.evaluate().isNotEmpty,
          'Missing target widget',
        );
        await tester.ensureVisible(finder.first);
        await settle();
        await tester.runAsync(
          () => tester.tapAt(tester.getCenter(finder.first)),
        );
        await settle();
      }

      Future<void> inChat() async {
        if (find.byType(ChatPage).evaluate().isNotEmpty) return;
        if (find.text('AI').evaluate().isEmpty) {
          await tap(find.widgetWithIcon(IconButton, Icons.arrow_back));
        }
        await tap(find.text('AI'));
      }

      final historyStore = await WidgetChatHistoryStore.forFixture(
        tester,
        fixture,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          StarMdApp(store: fixture.store, chatHistoryStore: historyStore),
        );
      });
      await tap(find.text('MD'));
      await tap(find.text(mapPath));
      await until(
        () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
        'editor ready',
      );
      final mapSession = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source
          .session;
      final back = find.widgetWithIcon(IconButton, Icons.arrow_back);
      if (back.evaluate().isNotEmpty) await tap(back);
      await settle();
      await inChat();
      await until(
        () => find.byType(ChatPage).evaluate().isNotEmpty,
        'chat ready',
      );
      ChatPage page() => tester.widget<ChatPage>(find.byType(ChatPage));
      final targetStart = mapSession.text.indexOf('OLD_FIRST_RULE');
      final targetEnd = targetStart + 'OLD_FIRST_RULE'.length;
      page().session.attachSelection(
        mapPath,
        AiSelection(
          targetStart,
          targetEnd,
          mapSession.revision,
          mapSession.text,
        ),
      );
      await settle();

      // Disjoint edit before selection shifts offsets accurately.
      final shifted = mapSession.text.replaceFirst('# Map', '# Updated Map');
      await tester.runAsync(() async => mapSession.edit(shifted));
      await settle();
      final tracked = page().session.selectionFor(mapPath);
      expect(tracked, isNotNull);
      expect(
        mapSession.text.substring(tracked!.start, tracked.end),
        'OLD_FIRST_RULE',
      );

      // Deleting the selected rule immediately expires authorization,
      // and pasting the exact text back NEVER restores it.
      final deleted = mapSession.text.replaceFirst('OLD_FIRST_RULE', '');
      await tester.runAsync(() async => mapSession.edit(deleted));
      await settle();
      expect(page().session.selectionFor(mapPath), isNull);
      expect(page().session.invalidReferences, contains(mapPath));

      await tester.runAsync(() async => mapSession.edit(shifted));
      await settle();
      expect(page().session.selectionFor(mapPath), isNull);
      expect(page().session.invalidReferences, contains(mapPath));

      await tester.runAsync(() => tester.binding.handleRequestAppExit());
      await tester.pumpWidget(const SizedBox.shrink());
      await historyStore.settleWrites(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
  );
}
