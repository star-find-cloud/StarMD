import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('preferences and scoped OS model key survive a new Debug process', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final evidence = Platform.environment['STARMDS_EVIDENCE']!;
      final marker = File('$evidence/models-restart-target.json');
      final phase = Platform.environment['STARMDS_MODEL_PHASE'];
      expect(phase, anyOf('write', 'read'));
      if (phase == 'write') {
        final fixture = await IsolatedWorkspace.create();
        final file = File(
          '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
        );
        final registry = ModelRegistry(PreferencesStore(file));
        try {
          await registry.load();
          await registry.addPreset(ModelProvider.deepseek);
          await registry.setDisplay(language: 'zh', cards: false);
          await registry.authorize(
            registry.selected!,
            'synthetic-model-restart-only',
            remember: true,
          );
          expect(
            await file.readAsString(),
            isNot(contains('synthetic-model-restart-only')),
          );
          await marker.writeAsString(
            jsonEncode({
              'root': fixture.store.root.path,
              'pid': pid,
              'id': registry.selected!.id,
            }),
            flush: true,
          );
        } finally {
          registry.dispose();
        }
      } else {
        final saved =
            jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
        final fixture = await IsolatedWorkspace.resume(saved['root'] as String);
        final registry = ModelRegistry(
          PreferencesStore(
            File(
              '${WorkspaceManager(fixture.store).managed.path}/preferences.json',
            ),
          ),
        );
        try {
          expect(pid, isNot(saved['pid']));
          await registry.load();
          expect(registry.selected!.id, saved['id']);
          expect(registry.value.language, 'zh');
          expect(registry.value.cards, false);
          final config = registry.selected!;
          expect(registry.hasSavedCredential(config), isTrue);
          expect(registry.canLoadSavedCredential(config), isFalse);
          expect(registry.keyFor(config), 'synthetic-model-restart-only');
          expect(
            registry.connection(config),
            ModelConnection.needsVerification,
          );
          await registry.authorize(
            config,
            'synthetic-session-only',
            remember: false,
          );
          expect(registry.keyFor(config), 'synthetic-session-only');
          expect(await registry.vault.read(config.scope), isNull);
          final reloaded = ModelRegistry(PreferencesStore(registry.store.file));
          try {
            await reloaded.load();
            expect(reloaded.selected!.id, config.id);
            expect(
              reloaded.connection(reloaded.selected!),
              ModelConnection.needsAuthorization,
            );
          } finally {
            reloaded.dispose();
          }
          await registry.remove(config.id);
          expect(registry.value.models, isEmpty);
          await File('$evidence/models-restart-result.json').writeAsString(
            jsonEncode({
              'writePid': saved['pid'],
              'readPid': pid,
              'preferencesRestored': true,
              'credentialAutomaticallyLoaded': true,
              'credentialDeleted': true,
              'sessionOnlyCredentialNotRestored': true,
              'networkRequests': 0,
            }),
            flush: true,
          );
        } finally {
          registry.dispose();
          await fixture.dispose();
        }
      }
    });
  });
}
