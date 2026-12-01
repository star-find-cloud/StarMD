import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_store.dart';

/// Immutable recovery data. Baseline bytes are the identity of the disk version.
class DocumentDraft {
  DocumentDraft(
    this.root,
    this.path,
    List<int> baseline,
    this.text,
    this.revision,
  ) : baseline = List.unmodifiable(baseline);
  factory DocumentDraft.capture(DocumentStore store, DocumentSession session) =>
      DocumentDraft(
        p.normalize(store.root.absolute.path),
        session.path,
        session.baselineBytes,
        session.text,
        session.revision,
      );
  final String root;
  final String path;
  final List<int> baseline;
  final String text;
  final int revision;
  String get key => jsonEncode([root, path]);
  bool matches(DocumentSession? disk) =>
      disk != null && listEquals(baseline, disk.baselineBytes);
  DocumentSession restore() {
    final bom =
        baseline.length >= 3 &&
        baseline[0] == 239 &&
        baseline[1] == 187 &&
        baseline[2] == 191;
    final session = DocumentSession(
      path,
      utf8.decode(bom ? baseline.sublist(3) : baseline),
      Uint8List.fromList(baseline),
      bom,
    );
    session.edit(text);
    return session;
  }

  Map<String, Object> toJson() => {
    'root': root,
    'path': path,
    'baseline': base64Encode(baseline),
    'text': text,
    'revision': revision,
  };
  factory DocumentDraft.fromJson(Map<String, dynamic> value) {
    final draft = DocumentDraft(
      value['root'] as String,
      value['path'] as String,
      base64Decode(value['baseline'] as String),
      value['text'] as String,
      value['revision'] as int,
    );
    if (!p.isAbsolute(draft.root) || draft.revision < 0) {
      throw const AppError(AppErrorCode.draftIncompatible);
    }
    // Validate the encoded baseline before permitting any rewrite of the file.
    draft.restore().dispose();
    return draft;
  }
}

/// One private journal, outside all worktrees; contains no credentials.
class DraftStore {
  DraftStore(this.file, {this.replace = _replace});
  final File file;
  final Future<void> Function(File, File) replace;
  final _queue = WorkspaceQueue();
  static Future<void> _replace(File temporary, File target) =>
      temporary.rename(target.path);

  Future<List<DocumentDraft>> _read() async {
    try {
      if (!await file.exists()) return [];
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (data['version'] != 1) {
        throw const AppError(AppErrorCode.draftIncompatible);
      }
      final drafts = (data['documents'] as List)
          .map((v) => DocumentDraft.fromJson(v as Map<String, dynamic>))
          .toList();
      if (drafts.map((d) => d.key).toSet().length != drafts.length) {
        throw const AppError(AppErrorCode.draftIncompatible);
      }
      return drafts;
    } on AppError {
      rethrow;
    } on FileSystemException {
      throw const AppError(AppErrorCode.draftStorageFailed);
    } catch (_) {
      throw const AppError(AppErrorCode.draftIncompatible);
    }
  }

  Future<List<DocumentDraft>> list(DocumentStore workspace) => _queue.run(
    () async => (await _read())
        .where((d) => p.equals(d.root, workspace.root.absolute.path))
        .toList(),
  );
  Future<void> put(DocumentDraft draft) => _change(draft, false);
  Future<void> remove(DocumentDraft draft) => _change(draft, true);

  /// Discard only the version that the user actually reviewed.
  Future<void> discard(DocumentDraft draft) =>
      _change(draft, true, exact: true);
  Future<void> _change(
    DocumentDraft draft,
    bool remove, {
    bool exact = false,
  }) => _queue.run(() async {
    if (p.isWithin(draft.root, file.absolute.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final entries = await _read();
    final previous = entries.where((e) => e.key == draft.key).firstOrNull;
    if (remove && previous == null) return;
    if (exact &&
        previous != null &&
        (previous.text != draft.text ||
            !listEquals(previous.baseline, draft.baseline))) {
      return;
    }
    entries.removeWhere((e) => e.key == draft.key);
    if (!remove) entries.add(draft);
    Directory? temporary;
    try {
      await file.parent.create(recursive: true);
      temporary = await file.parent.createTemp('.draft-write-');
      final output = File(p.join(temporary.path, 'journal'));
      await output.writeAsString(
        jsonEncode({
          'version': 1,
          'documents': entries.map((e) => e.toJson()).toList(),
        }),
        flush: true,
      );
      await replace(output, file);
    } on FileSystemException {
      throw const AppError(AppErrorCode.draftStorageFailed);
    } finally {
      if (temporary != null) {
        final output = File(p.join(temporary.path, 'journal'));
        try {
          if (await output.exists()) await output.delete();
          if (await temporary.exists()) await temporary.delete();
        } on FileSystemException {
          /* The valid journal remains authoritative. */
        }
      }
    }
  });
}

/// Coalesces edits while IO is active. Does not write the worktree.
class DraftBackup extends ChangeNotifier {
  DraftBackup(this.store);
  final DraftStore store;
  final _bindings = <DocumentSession, (DocumentStore, VoidCallback)>{};
  final _pending = <String, (DocumentDraft, bool)>{};
  final _failed = <String, AppErrorCode>{};
  Future<void>? _running;
  bool _disposed = false;
  bool get pending => _running != null || _pending.isNotEmpty;
  AppErrorCode? get failure => _failed.values.firstOrNull;
  void bind(DocumentStore workspace, DocumentSession session) {
    void capture() {
      final draft = DocumentDraft.capture(workspace, session);
      _pending[draft.key] = (draft, !session.dirty);
      _start();
    }

    _bindings[session] = (workspace, capture);
    session.addListener(capture);
    if (session.dirty) capture();
  }

  void unbind(DocumentSession session) {
    final binding = _bindings.remove(session);
    if (binding != null) session.removeListener(binding.$2);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _start() {
    if (_running != null) return;
    // Assign the future before notifying; listeners can safely inspect pending.
    _running = Future<void>.microtask(_drain);
    _notify();
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final key = _pending.keys.first;
      final (draft, remove) = _pending.remove(key)!;
      try {
        if (remove) {
          await store.remove(draft);
        } else {
          await store.put(draft);
        }
        _failed.remove(key);
      } catch (e) {
        _failed[key] = e is AppError ? e.code : AppErrorCode.draftStorageFailed;
      }
    }
    _running = null;
    _notify();
  }

  Future<void> flush() async {
    for (final binding in _bindings.values.toList()) {
      binding.$2();
    }
    while (_running != null) {
      await _running;
    }
    if (failure != null) throw AppError(failure!);
  }

  @override
  void dispose() {
    _disposed = true;
    for (final session in _bindings.keys.toList()) {
      unbind(session);
    }
    super.dispose();
  }
}
