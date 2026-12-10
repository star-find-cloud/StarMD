import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late IsolatedWorkspace fixture;
  late WorkspaceManager workspaces;
  late File file;

  ModelRegistry editor() {
    final registry = ModelRegistry(
      PreferencesStore(file, initializeEditor: true),
    );
    addTearDown(registry.dispose);
    return registry;
  }

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    workspaces = WorkspaceManager(fixture.store);
    file = File(p.join(workspaces.managed.path, 'preferences.json'));
  });

  test('new editor persists enabled before workspace startup even with existing Markdown', () async {
    await fixture.store.import('existing.md', utf8.encode('original'));
    final registry = editor();
    expect(registry.value.autoSave, isFalse);
    await registry.load();
    expect(registry.value.autoSave, isTrue);
    expect(jsonDecode(await file.readAsString())['autoSave'], isTrue);
    await workspaces.load();
    final restart = editor();
    await restart.load();
    expect(restart.value.autoSave, isTrue);
    expect((await fixture.store.list()), ['existing.md']);
    expect(
      await File(p.join(fixture.store.root.path, 'existing.md')).readAsString(),
      'original',
    );
  });

  test(
    'v1 settings without autoSave stay manual and untouched until changed',
    () async {
      await file.parent.create();
      final raw = jsonEncode(
        Preferences(language: 'zh', dark: true).toJson()..remove('autoSave'),
      );
      await file.writeAsString(raw);
      final registry = editor();
      await registry.load();
      expect(registry.value.autoSave, isFalse);
      expect(registry.value.dark, isTrue);
      expect(await file.readAsString(), raw);
      await registry.setDisplay(cards: false);
      expect(jsonDecode(await file.readAsString())['autoSave'], isFalse);
    },
  );

  for (final marker in [
    'workspaces.json',
    'workspaces.json.lock',
    'document-drafts.json',
    'merges.json',
  ]) {
    test(
      'existing $marker keeps manual without preferences or Markdown',
      () async {
        await file.parent.create();
        final history = await File(p.join(file.parent.path, marker))
            .writeAsString('history');
        final registry = editor();
        await registry.load();
        expect(registry.value.autoSave, isFalse);
        expect(await history.readAsString(), 'history');
        expect(await file.exists(), isFalse);
      },
    );
  }

  test(
    'display and model edits retain explicit auto-save across restarts',
    () async {
      final registry = editor();
      await registry.load();
      await Future.wait([
        registry.setDisplay(autoSave: false),
        registry.setDisplay(language: 'zh', dark: true, foldersFirst: true),
      ]);
      await registry.addPreset(ModelProvider.openai);
      final restart = editor();
      await restart.load();
      expect(restart.value.autoSave, isFalse);
      expect(restart.value.language, 'zh');
      expect(restart.value.dark, isTrue);
      expect(restart.value.foldersFirst, isTrue);
      expect(restart.value.models, hasLength(1));
      await restart.setDisplay(autoSave: true);
      await restart.rememberEffort(restart.selected!, 'high');
      await restart.setDisplay(cards: false);
      final again = editor();
      await again.load();
      expect(again.value.autoSave, isTrue);
      expect(again.value.cards, isFalse);
      expect(again.value.efforts.values.single, 'high');
    },
  );

  test(
    'invalid settings disable an earlier opt-in and preserve original bytes',
    () async {
      final registry = editor();
      await registry.load();
      expect(registry.value.autoSave, isTrue);
      for (final invalid in [
        'bad json',
        jsonEncode({...Preferences().toJson(), 'autoSave': 'yes'}),
        jsonEncode({...Preferences().toJson(), 'autoSave': null}),
      ]) {
        await file.writeAsString(invalid);
        await expectLater(
          registry.load(),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.preferencesIncompatible,
            ),
          ),
        );
        expect(registry.value.autoSave, isFalse);
        await expectLater(
          registry.setDisplay(autoSave: true),
          throwsA(isA<AppError>()),
        );
        expect(await file.readAsString(), invalid);
      }
    },
  );

  test('failed preferences access never turns on automatic writes', () async {
    await Directory(file.path).create(recursive: true);
    final registry = editor();
    await expectLater(
      registry.load(),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.preferencesStorageFailed,
        ),
      ),
    );
    expect(registry.value.autoSave, isFalse);
    expect(await Directory(file.path).exists(), isTrue);
  });

  test('model-only callers do not decide editor first launch', () async {
    final other = PreferencesStore(file);
    expect((await other.load()).autoSave, isFalse);
    expect(await file.exists(), isFalse);
    final registry = editor();
    await registry.load();
    expect(registry.value.autoSave, isTrue);
  });
}
