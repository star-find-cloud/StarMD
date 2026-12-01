part of 'merge_repository.dart';

/// Versioned, atomic, worktree-external journal. Unknown data blocks rewrites.
class MergeDraftStore {
  MergeDraftStore(this.file);
  final File file;
  final _queue = WorkspaceQueue();
  Future<List<MergeDocument>> _read() async {
    try {
      if (!await file.exists()) return [];
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          !p.equals(
            await file.parent.resolveSymbolicLinks(),
            file.parent.absolute.path,
          )) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (data['version'] != 1) throw const FormatException();
      final result = (data['documents'] as List)
          .map((v) => MergeDocument.fromJson(v as Map<String, dynamic>))
          .toList();
      final keys = <String>{};
      for (final doc in result) {
        if (!keys.add(_key(doc)) || !p.isAbsolute(doc.snapshot.root)) {
          throw const FormatException();
        }
        _validateSession(doc);
      }
      return result;
    } on AppError {
      rethrow;
    } on FileSystemException {
      throw const AppError(AppErrorCode.mergeDraftStorageFailed);
    } catch (_) {
      throw const AppError(AppErrorCode.mergeDraftIncompatible);
    }
  }

  String _key(MergeDocument d) =>
      jsonEncode([d.snapshot.root, d.snapshot.path]);
  Future<MergeDocument?> read(String root, String path) => _queue.run(
    () async => (await _read())
        .where(
          (d) => p.equals(d.snapshot.root, root) && d.snapshot.path == path,
        )
        .firstOrNull,
  );
  Future<void> put(MergeDocument doc) {
    // Snapshot immediately; later typing cannot mutate a queued backup.
    final captured = MergeDocument.fromJson(doc.toJson());
    return _queue.run(() async {
      final documents = await _read();
      final previous = documents
          .where((d) => _key(d) == _key(captured))
          .firstOrNull;
      if (previous != null &&
          previous.snapshot.fingerprint != captured.snapshot.fingerprint) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      documents.removeWhere((d) => _key(d) == _key(captured));
      documents.add(captured);
      await _write(documents);
    });
  }

  Future<void> discard(String root, String path) => _queue.run(() async {
    final documents = await _read();
    documents.removeWhere(
      (d) => p.equals(d.snapshot.root, root) && d.snapshot.path == path,
    );
    await _write(documents);
  });
  Future<void> clear(String root) => _queue.run(() async {
    final documents = await _read();
    documents.removeWhere((d) => p.equals(d.snapshot.root, root));
    await _write(documents);
  });
  Future<void> _write(List<MergeDocument> documents) async {
    Directory? temp;
    try {
      if (documents.any(
        (d) => p.isWithin(d.snapshot.root, file.absolute.path),
      )) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      await file.parent.create(recursive: true);
      if (!p.equals(
            await file.parent.resolveSymbolicLinks(),
            file.parent.absolute.path,
          ) ||
          await FileSystemEntity.type(file.path, followLinks: false) ==
              FileSystemEntityType.link) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      temp = await file.parent.createTemp('.merge-write-');
      final output = File(p.join(temp.path, 'journal'));
      await output.writeAsString(
        jsonEncode({
          'version': 1,
          'documents': documents.map((d) => d.toJson()).toList(),
        }),
        flush: true,
      );
      await output.rename(file.path);
    } on FileSystemException {
      throw const AppError(AppErrorCode.mergeDraftStorageFailed);
    } finally {
      if (temp != null) {
        final output = File(p.join(temp.path, 'journal'));
        if (await output.exists()) await output.delete();
        await temp.delete();
      }
    }
  }
}
