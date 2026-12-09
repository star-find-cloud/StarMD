import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));

  test(
    'Android private directory alias supports preset save and reload',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final temp = await Directory.systemTemp.createTemp('starmd-model-alias-');
      addTearDown(() => temp.delete(recursive: true));
      final privateDir = await Directory(p.join(temp.path, 'private')).create();
      await Directory(p.join(privateDir.path, 'workspace')).create();
      final alias = Link(p.join(temp.path, 'alias'));
      if (Platform.isWindows) {
        final result = await Process.run(
          'pwsh',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'New-Item -ItemType Junction -Path $env:STARMDS_LINK -Target $env:STARMDS_TARGET',
          ],
          environment: {
            'STARMDS_LINK': alias.path,
            'STARMDS_TARGET': privateDir.path,
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
      } else {
        await alias.create(privateDir.path);
      }
      addTearDown(alias.delete);
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'root');
        return p.join(alias.path, 'workspace');
      });

      Future<ModelRegistry> openRegistry() async {
        final root = await platformWorkspaceRoot();
        final workspaces = WorkspaceManager(
          DocumentStore(root, WorkspaceQueue()),
        );
        final registry = ModelRegistry(
          PreferencesStore(
            File(p.join(workspaces.managed.path, 'preferences.json')),
          ),
        );
        addTearDown(registry.dispose);
        await registry.load();
        return registry;
      }

      final registry = await openRegistry();
      final id = await registry.addPreset(ModelProvider.deepseek);
      final restored = await openRegistry();
      expect(restored.value.models.single.id, id);
      expect(restored.selected!.provider, ModelProvider.deepseek);
    },
  );

  test(
    'Windows picker imports exact bytes and only returns the file name',
    () async {
      final directory = await Directory.systemTemp.createTemp('starmd-pick-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/草稿.md');
      const bytes = [239, 187, 191, 65, 13, 10, 66, 13, 67, 10];
      await file.writeAsBytes(bytes);
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'pick');
        return {'path': file.path, 'name': '草稿.md'};
      });
      expect(await pickDocument(), {'name': '草稿.md', 'bytes': bytes});
    },
  );

  test('canceling the file picker returns no document', () async {
    messenger.setMockMethodCallHandler(filesChannel, (_) async => null);
    expect(await pickDocument(), isNull);
  });

  test(
    'directory picker returns selected path and preserves cancellation',
    () async {
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'pickDirectory');
        return r'E:\chosen-workspace';
      });
      expect(await pickWorkspaceDirectory(), r'E:\chosen-workspace');
      messenger.setMockMethodCallHandler(filesChannel, (_) async => null);
      expect(await pickWorkspaceDirectory(), isNull);
    },
  );
}
