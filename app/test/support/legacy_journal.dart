import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';

import 'package:starmd/files/document_drafts.dart';
export 'package:starmd/files/document_drafts.dart';

// Test-only v1 writer for fixtures created by the previous app version.
/// One private journal, outside all worktrees; contains no credentials.
class DraftStore {
  DraftStore(this.file, {this.replace = _replace});
  final File file;
  final Future<void> Function(File, File) replace;
  final _queue = WorkspaceQueue();
  List<DocumentDraft> _entries = const [];

  /// Immutable snapshot of the last successful journal read or replacement.
  /// Owned by the store, independent of the currently selected workspace.
  List<DocumentDraft> get entries => _entries;
  static Future<void> _replace(File temporary, File target) =>
      temporary.rename(target.path);

  Future<List<DocumentDraft>> _read() async {
    try {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        _entries = const [];
        return [];
      }
      if (type != FileSystemEntityType.file) {
        throw const AppError(AppErrorCode.draftStorageFailed);
      }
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
      _entries = List.unmodifiable(drafts);
      return drafts;
    } on AppError {
      rethrow;
    } on FileSystemException {
      throw const AppError(AppErrorCode.draftStorageFailed);
    } catch (_) {
      throw const AppError(AppErrorCode.draftIncompatible);
    }
  }

  /// Refresh the immutable catalog without reading any original document.
  Future<List<DocumentDraft>> listAll() => _queue.run(() async {
    await _read();
    return entries;
  });

  /// Project local drafts into the requesting workspace without migrating
  /// the journal. Legacy links retain their lookup key in their owning root.
  Future<List<DocumentDraft>> list(DocumentStore workspace) => _queue.run(
    () async => (await _read())
        .map((d) => d.inWorkspace(workspace))
        .whereType<DocumentDraft>()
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
    final same =
        previous != null &&
        previous.text == draft.text &&
        listEquals(previous.baseline, draft.baseline);
    // Windows case-only renames keep the canonical key. Persist the new
    // spelling while treating an unchanged backup from another alias as a no-op.
    final renamed =
        previous != null &&
        previous.path != draft.path &&
        p.equals(previous.root, draft.root) &&
        p.equals(previous.path, draft.path);
    if ((exact && !same) || (!remove && same && !renamed)) return;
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
      _entries = List.unmodifiable(entries);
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
  final _failed = <String, (AppErrorCode, DocumentDraft, bool)>{};
  Future<void>? _running;
  String? _activeKey;
  bool _disposed = false;
  bool get pending => _running != null || _pending.isNotEmpty;
  AppErrorCode? get failure => _failed.values.firstOrNull?.$1;

  String? _keyFor(DocumentSession session) {
    final binding = _bindings[session];
    if (binding == null) return null;
    return DocumentDraft.capture(binding.$1, session).key;
  }

  /// True for the active write and queued revisions of this session only.
  bool isPending(DocumentSession session) {
    final key = _keyFor(session);
    return key != null && (key == _activeKey || _pending.containsKey(key));
  }

  /// A retry in progress supersedes the previous failure in the editor UI.
  AppErrorCode? failureFor(DocumentSession session) {
    final key = _keyFor(session);
    if (key == null || key == _activeKey || _pending.containsKey(key)) {
      return null;
    }
    return _failed[key]?.$1;
  }

  /// Pass [alreadyBackedUp] when restoring an existing journal entry. Saving
  /// it immediately must still clear that entry even without further edits.
  void bind(
    DocumentStore workspace,
    DocumentSession session, {
    bool alreadyBackedUp = false,
  }) {
    var hadDraft = alreadyBackedUp;
    int? lastRevision;
    DateTime? lastEdit;
    void capture() {
      if (!session.dirty && !hadDraft) return;
      hadDraft = session.dirty;
      // A completed save may update only the baseline of a later revision.
      // Its original edit time must survive that second notification.
      final draft = DocumentDraft.capture(
        workspace,
        session,
        editedAt: lastRevision == session.revision ? lastEdit : null,
      );
      lastRevision = session.revision;
      lastEdit = draft.editedAt;
      final newlyPending =
          _running != null &&
          _activeKey != draft.key &&
          !_pending.containsKey(draft.key);
      _pending[draft.key] = (draft, !session.dirty);
      _start();
      if (newlyPending) _notify();
    }

    _bindings[session] = (workspace, capture);
    session.addListener(capture);
    if (session.dirty && !alreadyBackedUp) capture();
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
      _activeKey = key;
      final (draft, remove) = _pending.remove(key)!;
      _failed.remove(key);
      try {
        if (remove) {
          await store.remove(draft);
        } else {
          await store.put(draft);
        }
      } catch (e) {
        _failed[key] = (
          e is AppError ? e.code : AppErrorCode.draftStorageFailed,
          draft,
          remove,
        );
      }
      _activeKey = null;
      if (_pending.isNotEmpty && !_pending.containsKey(key)) _notify();
    }
    _running = null;
    _notify();
  }

  Future<void> flush() async {
    // Only retry failed writes. Recapturing every clean session here could
    // erase a pending recovery record when navigating between aliases.
    for (final entry in _failed.entries) {
      _pending.putIfAbsent(entry.key, () => (entry.value.$2, entry.value.$3));
    }
    if (_pending.isNotEmpty) _start();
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
