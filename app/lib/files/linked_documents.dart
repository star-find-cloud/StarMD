part of 'document_store.dart';

/// Locator for a picked Markdown document or a saved single-document reference.
class LinkedDocument {
  LinkedDocument._(this.name, this.source, this.isContentUri);
  final String name;
  final String source;
  final bool isContentUri;
  bool sameSource(LinkedDocument other) =>
      isContentUri == other.isContentUri &&
      (isContentUri ? source == other.source : p.equals(source, other.source));
  static const keyPrefix = '.starmd-links/';
  String get key => '$keyPrefix${base64Url.encode(utf8.encode(source))}';

  factory LinkedDocument.fromMap(Map<Object?, Object?> data) {
    final name = data['name'];
    final uri = data['uri'];
    final source = uri ?? data['path'];
    if (name is! String ||
        source is! String ||
        name.contains('/') ||
        !DocumentStore.validRelativePath(name, markdownOnly: true)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (uri != null) {
      final parsed = Uri.tryParse(source);
      if (parsed == null || parsed.scheme != 'content' || parsed.host.isEmpty) {
        throw const AppError(AppErrorCode.invalidPath);
      }
    } else if (!p.isAbsolute(source) ||
        p.normalize(source) != source ||
        p.basename(source) != name ||
        p.split(source).any((part) => part.toLowerCase() == '.git')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return LinkedDocument._(name, source, uri != null);
  }

  Map<String, String> toJson() => {
    'name': name,
    if (isContentUri) 'uri': source else 'path': source,
  };

  static Future<LinkedDocument?> pick() async {
    try {
      final result = await filesChannel.invokeMapMethod<String, dynamic>(
        Platform.isAndroid ? 'pickLinkedDocument' : 'pick',
      );
      return result == null ? null : LinkedDocument.fromMap(result);
    } on PlatformException catch (error) {
      throw AppError(switch (error.code) {
        'access' => AppErrorCode.linkAccessLost,
        'invalid' => AppErrorCode.invalidPath,
        _ => AppErrorCode.storageFailed,
      });
    }
  }

  DocumentStore _fileStore(WorkspaceQueue queue) =>
      DocumentStore(Directory(p.dirname(source)), queue);

  Future<T?> _provider<T>(
    String method, [
    Map<String, Object>? arguments,
  ]) async {
    try {
      return await filesChannel.invokeMethod<T>(method, {
        'uri': source,
        ...?arguments,
      });
    } on PlatformException catch (error) {
      throw AppError(switch (error.code) {
        'changed' => AppErrorCode.fileChangedExternally,
        'access' => AppErrorCode.linkAccessLost,
        'readonly' => AppErrorCode.linkReadOnly,
        'limit' => AppErrorCode.linkedDocumentTooLarge,
        _ => AppErrorCode.storageFailed,
      });
    }
  }

  // A probe must distinguish a missing file from an inaccessible provider,
  // revoked permission or offline Windows volume. Do not read document bytes.
  Future<bool> _confirmedMissing() async {
    if (isContentUri) {
      try {
        return await filesChannel.invokeMethod<bool>('linkedDocumentMissing', {
              'uri': source,
            }) ==
            true;
      } on PlatformException {
        return false;
      } on MissingPluginException {
        return false;
      }
    }
    try {
      await File(source).length();
      return false;
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      final missing = Platform.isWindows
          ? code == 2 || code == 3
          : code == 2 || code == 20;
      return missing && await Directory(p.rootPrefix(source)).exists();
    }
  }

  Future<DocumentSession> open(WorkspaceQueue queue) async {
    if (isContentUri) {
      final bytes = await _provider<Uint8List>('readLinkedDocument');
      if (bytes == null) throw const AppError(AppErrorCode.storageFailed);
      return DocumentSession._decode(key, bytes);
    }
    final file = await _fileStore(queue).resolve(name);
    if (!await file.exists()) throw const AppError(AppErrorCode.linkAccessLost);
    if (await file.length() > 16 * 1024 * 1024) {
      throw const AppError(AppErrorCode.linkedDocumentTooLarge);
    }
    return DocumentSession._decode(key, await file.readAsBytes());
  }

  /// Only overwrite the exact [reviewedDisk] version the user confirmed.
  /// [beforeReplace] runs inside [queue] with the verified disk bytes, as
  /// in [DocumentStore.save]. It must not re-enter the queue.
  Future<SaveOutcome> save(
    DocumentSession session,
    WorkspaceQueue queue, {
    DocumentSession? reviewedDisk,
    bool Function()? stillCurrent,
    Future<void> Function(Uint8List bytes)? beforeReplace,
  }) async {
    if (session.path != key) throw const AppError(AppErrorCode.invalidPath);
    if (!isContentUri) {
      return _fileStore(queue)._save(
        session,
        name,
        limitBytes: 16 * 1024 * 1024,
        reviewedDisk: reviewedDisk,
        stillCurrent: stillCurrent,
        beforeReplace: beforeReplace,
      );
    }
    final snapshot = _SaveSnapshot(session, reviewedDisk);
    return queue.run(() async {
      final bytes = snapshot.bytes;
      if (bytes.length > 16 * 1024 * 1024) {
        throw const AppError(AppErrorCode.linkedDocumentTooLarge);
      }
      void checkRequest() {
        if (stillCurrent != null && !stillCurrent()) {
          throw const AppError(AppErrorCode.operationCancelled);
        }
      }

      checkRequest();
      final current = await _provider<Uint8List>('readLinkedDocument');
      final expected = snapshot.verify(session, current);
      if (snapshot.needsWrite(session)) {
        if (beforeReplace != null) {
          checkRequest();
          await beforeReplace(current!);
          snapshot.verify(
            session,
            await _provider<Uint8List>('readLinkedDocument'),
          );
        }
        checkRequest();
        // The provider checks the expected bytes again before writing.
        await _provider<void>('writeLinkedDocument', {
          'baseline': expected,
          'bytes': bytes,
        });
        session._saved(bytes, snapshot.revision, snapshot.text);
      }
      return const SaveOutcome();
    });
  }
}

/// One private list per workspace. Only names and locators are serialized.
class LinkedDocumentIndex {
  LinkedDocumentIndex(this.directory, this.queue);
  final Directory directory;
  final WorkspaceQueue queue;

  LinkedDocument _checked(LinkedDocument document) {
    if (!document.isContentUri &&
        p.isWithin(
          p.join(directory.absolute.path, 'backups'),
          document.source,
        )) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return document;
  }

  File _file(String workspace) =>
      File(p.join(directory.path, 'linked-documents', '$workspace.json'));
  Future<List<LinkedDocument>> list(String workspace) async {
    final file = _file(workspace);
    if (!await file.exists()) return [];
    final data = jsonDecode(await file.readAsString());
    if (data is! Map || data['version'] != 1 || data['documents'] is! List) {
      throw const AppError(AppErrorCode.storageFailed);
    }
    return [
      for (final row in data['documents'])
        _checked(LinkedDocument.fromMap(row as Map<String, dynamic>)),
    ];
  }

  Future<LinkedDocument> remember(String workspace, LinkedDocument document) =>
      _withIndexLock(() async {
        _checked(document);
        final entries = await list(workspace);
        for (final entry in entries) {
          if (entry.sameSource(document)) return entry;
        }
        await _write(workspace, [...entries, document]);
        return document;
      });

  Directory get _folder =>
      Directory(p.join(directory.path, 'linked-documents'));

  Future<void> forget(String workspace, LinkedDocument document) =>
      _withIndexLock(() async {
        final entries = await list(workspace);
        final kept = entries
            .where((entry) => !entry.sameSource(document))
            .toList();
        if (kept.length != entries.length) await _write(workspace, kept);
      });

  Future<T> _withIndexLock<T>(Future<T> Function() action) =>
      queue.run(() async {
        await _folder.create(recursive: true);
        final lock = await File(p.join(_folder.path, '.index.lock'))
            .open(mode: FileMode.append);
        try {
          await lock.lock(FileLock.blockingExclusive);
          return await action();
        } finally {
          await lock.close();
        }
      });

  /// Scan every workspace index at startup, including inactive workspaces.
  Future<void> pruneMissing() async {
    if (!await _folder.exists()) return;
    var failed = false;
    try {
      await for (final file in _folder.list(followLinks: false)) {
        if (file is! File || p.extension(file.path) != '.json') continue;
        final workspace = p.basenameWithoutExtension(file.path);
        try {
          await _withIndexLock(() async {
            final entries = await list(workspace);
            final kept = <LinkedDocument>[];
            for (final entry in entries) {
              if (!await entry._confirmedMissing()) kept.add(entry);
            }
            if (kept.length != entries.length) await _write(workspace, kept);
          });
        } on Exception {
          failed = true;
        } on TypeError {
          failed = true;
        }
      }
    } on FileSystemException {
      failed = true;
    }
    if (failed) throw const AppError(AppErrorCode.storageFailed);
  }

  Future<void> _write(String workspace, List<LinkedDocument> entries) async {
    final file = _file(workspace);
    await file.parent.create(recursive: true);
    final tmp = await file.parent.createTemp('write-');
    final output = File(p.join(tmp.path, 'index'));
    try {
      await output.writeAsString(
        jsonEncode({'version': 1, 'documents': entries}),
        flush: true,
      );
      await output.rename(file.path);
    } finally {
      if (await output.exists()) await output.delete();
      await tmp.delete();
    }
  }
}
