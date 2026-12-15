import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';

/// Owns both the working tree and its sibling metadata for a single test.
/// Production platform roots are never created, selected or removed here.
class IsolatedWorkspace {
  IsolatedWorkspace._(this.container, this.store);

  final Directory container;
  final DocumentStore store;

  static Future<IsolatedWorkspace> create() async {
    final container = await Directory.systemTemp.createTemp('starmd-test-');
    final root = await Directory(p.join(container.path, 'workspace')).create();
    return IsolatedWorkspace._(
      container,
      DocumentStore(root, WorkspaceQueue()),
    );
  }

  Future<void> dispose() async {
    final parent = p.normalize(Directory.systemTemp.absolute.path);
    final target = p.normalize(container.absolute.path);
    if (!p.isWithin(parent, target) ||
        !p.basename(target).startsWith('starmd-test-')) {
      throw StateError('Refusing to remove a non-test workspace');
    }
    // Windows watcher shutdown can leave a locked file (32) or the
    // temporary test directory briefly nonempty (145).
    for (var attempt = 0; await container.exists(); attempt++) {
      try {
        await container.delete(recursive: true);
        return;
      } on FileSystemException catch (error) {
        if (!Platform.isWindows ||
            !const {32, 145}.contains(error.osError?.errorCode) ||
            attempt >= 10) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  /// Attach only to the temporary fixture left by a separate acceptance process.
  static Future<IsolatedWorkspace> resume(String path) async {
    final root = Directory(p.normalize(path));
    final parent = root.parent;
    if (!p.isAbsolute(path) ||
        p.basename(root.path) != 'workspace' ||
        !p.basename(parent.path).startsWith('starmd-test-') ||
        !p.isWithin(Directory.systemTemp.absolute.path, parent.path) ||
        !p.equals(await root.resolveSymbolicLinks(), root.path)) {
      throw StateError('Refusing to resume a non-test workspace');
    }
    return IsolatedWorkspace._(parent, DocumentStore(root, WorkspaceQueue()));
  }
}
