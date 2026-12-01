import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../git/remote_access.dart';
import '../git/remote_repository_service.dart';
import 'document_store.dart';

class WorkspaceEntry {
  const WorkspaceEntry(this.id, this.label);
  final String id;
  final String label;
}

/// App-private metadata is outside every worktree. Existing local files remain
/// at their original path when selecting a separately cloned repository.
class WorkspaceManager {
  WorkspaceManager(this.local);
  final DocumentStore local;
  Directory get managed => Directory(
    p.join(local.root.parent.path, '.${p.basename(local.root.path)}-managed'),
  );
  File get metadata => File(p.join(managed.path, 'workspaces.json'));
  final _entries = <WorkspaceEntry>[];
  String activeId = 'local';
  List<WorkspaceEntry> get entries =>
      List.unmodifiable([const WorkspaceEntry('local', ''), ..._entries]);
  Future<DocumentStore> load() async {
    if (await metadata.exists()) {
      try {
        final data =
            jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
        if (data['version'] != 1) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        for (final row in data['repositories'] as List) {
          final id = row['id'] as String;
          if (!RegExp(r'^repo-[a-zA-Z0-9_-]+$').hasMatch(id)) {
            throw const AppError(AppErrorCode.invalidPath);
          }
          _entries.add(WorkspaceEntry(id, row['label'] as String));
        }
        activeId = data['active'] as String;
        if (!entries.any((e) => e.id == activeId)) {
          throw const AppError(AppErrorCode.invalidPath);
        }
      } on AppError {
        rethrow;
      } catch (_) {
        throw const AppError(AppErrorCode.storageFailed);
      }
    }
    return store(activeId);
  }

  DocumentStore store(String id) {
    if (!entries.any((e) => e.id == id)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return id == 'local'
        ? local
        : DocumentStore(Directory(p.join(managed.path, id)), local.queue);
  }

  Future<void> _write(String selected, List<WorkspaceEntry> entries) async {
    await managed.create(recursive: true);
    final temporary = File('${metadata.path}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({
          'version': 1,
          'active': selected,
          'repositories': [
            for (final e in entries) {'id': e.id, 'label': e.label},
          ],
        }),
        flush: true,
      );
      await temporary.rename(metadata.path);
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<DocumentStore> select(String id) => local.queue.run(() async {
    final selected = store(id);
    if (await FileSystemEntity.type(selected.root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    await _write(id, _entries);
    activeId = id;
    return selected;
  });
  Future<DocumentStore> importRepository(
    String url,
    RemoteAccess access,
  ) async {
    RemoteAddress.parse(url);
    await managed.create(recursive: true);
    final target = await managed.createTemp('repo-');
    final imported = DocumentStore(target, local.queue);
    // A failed/partial clone stays private and is never selected or listed as ready.
    await RemoteRepositoryService(imported).clone(url, access);
    final id = p.basename(target.path);
    final parsed = url.replaceAll(RegExp(r'[/]+$'), '');
    final label = parsed
        .split(RegExp(r'[/ :]'))
        .last
        .replaceFirst(RegExp(r'\.git$'), '');
    final entry = WorkspaceEntry(id, label);
    await local.queue.run(() async {
      await _write(id, [..._entries, entry]);
      _entries.add(entry);
      activeId = id;
    });
    return imported;
  }
}
