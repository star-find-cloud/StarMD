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

/// Legacy v1 migration input. Baseline bytes are the identity of the disk version.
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
