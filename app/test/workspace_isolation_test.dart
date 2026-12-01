import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/workspace_manager.dart';

import 'support/isolated_workspace.dart';

void main() {
  test(
    'workspace metadata and documents stay inside each isolated test',
    () async {
      final first = await IsolatedWorkspace.create();
      final second = await IsolatedWorkspace.create();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.store.import('a.md', [65]);
      await second.store.import('b.md', [66]);
      final manager = WorkspaceManager(first.store);
      await manager.select('local');
      expect(p.isWithin(first.container.path, manager.metadata.path), isTrue);
      expect(await manager.metadata.exists(), isTrue);
      final restored = await WorkspaceManager(first.store).load();
      expect(await restored.list(), ['a.md']);
      await first.dispose();
      expect(await manager.metadata.exists(), isFalse);
      expect(await File(p.join(second.store.root.path, 'b.md')).readAsBytes(), [
        66,
      ]);
    },
  );
}
