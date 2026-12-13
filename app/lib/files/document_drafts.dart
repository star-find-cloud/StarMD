import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_store.dart';

/// On-demand status for a visible recovery entry. Never persisted.
enum DraftAccess {
  /// The disk still matches the baseline captured before editing.
  unchanged,
  changed,

  /// The disk already contains the draft's text, even if the BOM differs.
  identical,
  missing,
  unavailable,
}

/// Immutable recovery data. Baseline bytes are the identity of the disk version.
class DocumentDraft {
  DocumentDraft(
    this.root,
    this.path,
    List<int> baseline,
    this.text,
    this.revision, {
    DateTime? editedAt,
  }) : editedAt = editedAt?.toUtc(),
       baseline = List.unmodifiable(baseline);
  factory DocumentDraft.capture(
    DocumentStore store,
    DocumentSession session, {
    DateTime? editedAt,
  }) => DocumentDraft(
    p.normalize(store.root.absolute.path),
    session.path,
    session.baselineBytes,
    session.text,
    session.revision,
    editedAt: editedAt ?? DateTime.now().toUtc(),
  );
  DocumentDraft._mapped(this.root, this.path, DocumentDraft original)
    : baseline = original.baseline,
      text = original.text,
      revision = original.revision,
      editedAt = original.editedAt;
  final String root;
  final String path;
  final List<int> baseline;
  final String text;
  final int revision;

  /// UTC edit time, unknown for records written before this field existed.
  final DateTime? editedAt;
  // Local paths are already symlink-checked by DocumentStore. Identity must
  // also work when the file (or one of its parents) has since disappeared.
  static String? _localPath(String root, String path) {
    if (!path.startsWith(LinkedDocument.keyPrefix)) {
      if (!DocumentStore.validRelativePath(
        path,
        markdownOnly: true,
        legacyDraft: true,
      )) {
        throw const AppError(AppErrorCode.draftIncompatible);
      }
      return p.normalize(p.join(root, path));
    }
    final source = utf8.decode(
      base64Url.decode(path.substring(LinkedDocument.keyPrefix.length)),
    );
    if (source.startsWith('content://')) {
      final uri = Uri.parse(source);
      if (uri.host.isEmpty) {
        throw const AppError(AppErrorCode.draftIncompatible);
      }
      return null;
    }
    try {
      return LinkedDocument.fromMap({
        'path': source,
        'name': p.basename(source),
      }).source;
    } on AppError {
      throw const AppError(AppErrorCode.draftIncompatible);
    }
  }

  static String _identity(String root, String path) {
    final file = _localPath(root, path);
    return file == null
        ? jsonEncode([p.canonicalize(root), path])
        : p.canonicalize(file);
  }

  /// Workspace-independent for local files, workspace-scoped for provider URIs.
  late final String key = _identity(root, path);

  /// Absolute path of a local document, or null for a provider URI.
  String? get localPath => _localPath(root, path);

  bool identifies(DocumentStore workspace, String path) =>
      key == _identity(workspace.root.absolute.path, path);

  /// Rebase a local document into a containing workspace without moving it.
  DocumentDraft? inWorkspace(DocumentStore workspace) {
    final target = p.normalize(workspace.root.absolute.path);
    if (p.equals(root, target)) {
      return path.startsWith(LinkedDocument.keyPrefix) ||
              DocumentStore.validRelativePath(path, markdownOnly: true)
          ? this
          : null;
    }
    final file = _localPath(root, path);
    if (file == null || !p.isWithin(target, file)) return null;
    final relative = p.relative(file, from: target).replaceAll('\\', '/');
    if (!DocumentStore.validRelativePath(relative, markdownOnly: true)) {
      return null;
    }
    return DocumentDraft._mapped(target, relative, this);
  }

  /// Read only this draft's original document. Never follow a symlink or use
  /// a provider URI without the corresponding workspace permission.
  Future<DraftAccess> inspect() async {
    try {
      final source = localPath;
      if (source == null) return DraftAccess.unavailable;
      final linked = path.startsWith(LinkedDocument.keyPrefix);
      final directory = Directory(linked ? p.dirname(source) : root);
      final relative = linked ? p.basename(source) : path;
      final workspace = DocumentStore(directory, WorkspaceQueue());
      await workspace.validateRepositoryPath(relative);
      final bytes = await File(source).readAsBytes();
      if (utf8.decode(bytes) == text) return DraftAccess.identical;
      return listEquals(bytes, baseline)
          ? DraftAccess.unchanged
          : DraftAccess.changed;
    } on PathNotFoundException {
      return DraftAccess.missing;
    } on Exception {
      return DraftAccess.unavailable;
    }
  }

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
    // Undo can return to the old baseline before an external change or
    // deletion. Choosing this version still leaves an unsaved document.
    if (!session.dirty) session.revision++;
    return session;
  }

  Map<String, Object> toJson() => {
    'root': root,
    'path': path,
    'baseline': base64Encode(baseline),
    'text': text,
    'revision': revision,
    if (editedAt != null) 'editedAt': editedAt!.toIso8601String(),
  };
  factory DocumentDraft.fromJson(Map<String, dynamic> value) {
    final draft = DocumentDraft(
      value['root'] as String,
      value['path'] as String,
      base64Decode(value['baseline'] as String),
      value['text'] as String,
      value['revision'] as int,
      editedAt: value.containsKey('editedAt')
          ? DateTime.parse(value['editedAt'] as String)
          : null,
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
    return DocumentDraft._identity(binding.$1.root.absolute.path, session.path);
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
