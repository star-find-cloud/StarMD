import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

/// Interactive native picker acceptance. A Windows operator cancels the first
/// dialog and selects the synthetic path from picker-target.txt in the second.
/// Never point this test at user files or run it on another platform.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows native directory picker cancel and select', (
    tester,
  ) async {
    expect(Platform.isWindows, isTrue);
    final evidence = Platform.environment['STARMDS_EVIDENCE']!;
    final local = await IsolatedWorkspace.create();
    final external = await IsolatedWorkspace.create();
    addTearDown(local.dispose);
    addTearDown(external.dispose);
    await external.store.import('selected.md', utf8.encode('# Synthetic\r\n'));
    await File(p.join(evidence, 'picker-target.txt'))
        .writeAsString(external.store.root.path);
    await tester.pumpWidget(StarMdApp(store: local.store));
    await tester.pumpAndSettle();
    expect(await pickWorkspaceDirectory(), isNull);
    final selected = await pickWorkspaceDirectory();
    expect(selected, isNotNull);
    expect(p.equals(selected!, external.store.root.path), isTrue);
    final manager = WorkspaceManager(local.store);
    final opened = await manager.openDirectory(selected);
    expect(await opened.list(), ['selected.md']);
    final restored = await WorkspaceManager(local.store).load();
    expect(restored.root.path, opened.root.path);
    expect(await local.store.list(), isEmpty);
    await File(p.join(evidence, 'picker-result.json')).writeAsString(
      jsonEncode({
        'platform': 'windows',
        'mode': 'debug',
        'cancel': true,
        'selectedSyntheticDirectory': true,
        'restore': true,
        'localUnchanged': true,
      }),
    );
    await tester.pumpWidget(const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 5)));
}
