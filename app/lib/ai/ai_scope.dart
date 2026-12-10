import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/errors/app_error.dart';
import '../editor/live_document_controller.dart';
import '../files/document_store.dart';

/// Half-open raw UTF-16 selection, tied to the document version at selection.
class AiSelection {
  const AiSelection(this.start, this.end, this.revision, this.sourceText);
  final int start, end, revision;
  final String sourceText;
  bool same(AiSelection? other) =>
      other != null &&
      start == other.start &&
      end == other.end &&
      revision == other.revision &&
      sourceText == other.sourceText;
}

class AiDocumentSnapshot {
  AiDocumentSnapshot._(
    this.controller,
    this.path,
    this.revision,
    this.raw,
    this.start,
    this.end,
    this.dirty,
    List<int> baseline,
  ) : baseline = List.unmodifiable(baseline);
  final LiveDocumentController controller;
  final String path, raw;
  final int revision, start, end;
  final List<int> baseline;
  final bool dirty;
  late final String content = raw.substring(start, end);
  bool get selectedRange => start != 0 || end != raw.length;
  static Future<AiDocumentSnapshot> capture(
    DocumentStore store,
    LiveDocumentController controller,
    AiSelection? selection,
  ) async {
    final session = controller.source.session;
    final raw = session.text, revision = session.revision;
    if (raw.length > 1024 * 1024) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
    if (selection != null &&
        (selection.sourceText != raw ||
            selection.revision != revision ||
            selection.start < 0 ||
            selection.end > raw.length ||
            selection.start >= selection.end)) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final snapshot = AiDocumentSnapshot._(
      controller,
      session.path,
      revision,
      raw,
      selection?.start ?? 0,
      selection?.end ?? raw.length,
      session.dirty,
      session.baselineBytes,
    );
    if (utf8.decode(utf8.encode(snapshot.content)) != snapshot.content) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    await snapshot.validate(store, controller);
    return snapshot;
  }

  Future<void> validate(
    DocumentStore store,
    LiveDocumentController current,
  ) async {
    validateMemory(current);
    try {
      final file = await store.resolve(path);
      if (await file.length() > 4 * 1024 * 1024 ||
          !listEquals(await file.readAsBytes(), baseline)) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    } on AppError {
      rethrow;
    } catch (_) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    validateMemory(current);
  }

  /// Synchronous last check after other documents/Git have finished reading.
  void validateMemory(LiveDocumentController current) {
    if (!identical(controller, current) ||
        current.source.session.path != path ||
        current.source.session.revision != revision ||
        current.source.session.text != raw ||
        current.input.composing) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
  }

  /// Wire projection deliberately excludes full text outside an excerpt.
  Map<String, Object> toContext() => {...contextMetadata(), 'content': content};

  /// Wire metadata used by paged reads without projecting a whole document.
  Map<String, Object> contextMetadata() => {
    'path': path,
    'version': revision,
    'source': dirty ? 'unsaved_draft' : 'saved_file',
    'range_utf16': [start, end],
  };
}

class AiReplacement {
  const AiReplacement(this.start, this.end, this.before, this.after);
  final int start, end;
  final String before, after;
}

/// Local proposal only. Its entire document baseline never goes on the wire.
class AiEditProposal {
  AiEditProposal(this.snapshot, List<AiReplacement> edits)
    : edits = List.unmodifiable(edits);
  final AiDocumentSnapshot snapshot;
  final List<AiReplacement> edits;
  bool applied = false;
  String get result {
    var value = snapshot.raw;
    for (final edit in edits.reversed) {
      value = value.replaceRange(edit.start, edit.end, edit.after);
    }
    return value;
  }

  /// Parse a bounded, versioned proposal format. Unknown/ambiguous/out-of-scope
  /// edits fail together; partial or malformed model output is never applied.
  static List<AiEditProposal> parse(
    String text,
    List<AiDocumentSnapshot> snapshots,
  ) {
    final blocks = RegExp(r'```starmd-edit\s*\r?\n([\s\S]*?)\r?\n```')
        .allMatches(text)
        .toList();
    if (RegExp(r'```starmd-edit').allMatches(text).length != blocks.length) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
    try {
      final items = <Object?>[];
      for (final block in blocks) {
        final body = jsonDecode(block[1]!) as Map;
        if (body['version'] != 1 ||
            body.keys.any((k) => !['version', 'edits'].contains(k))) {
          throw const FormatException();
        }
        items.addAll(body['edits'] as List);
      }
      return validateEdits(items, snapshots);
    } catch (_) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
  }

  /// Validates structured tool arguments against the same rules as reply blocks.
  static List<AiEditProposal> validateEdits(
    List<Object?> items,
    List<AiDocumentSnapshot> snapshots,
  ) {
    final groups = <String, List<AiReplacement>>{};
    try {
      for (final item in items) {
        final data = item as Map;
        if (data.keys.any(
          (k) => !['path', 'old_text', 'new_text'].contains(k),
        )) {
          throw const FormatException();
        }
        final path = data['path'] as String,
            before = data['old_text'] as String,
            after = data['new_text'] as String;
        final snapshot = snapshots.where((s) => s.path == path).single;
        if (before.isEmpty ||
            before == after ||
            after.contains('\u0000') ||
            utf8.decode(utf8.encode(before)) != before ||
            utf8.decode(utf8.encode(after)) != after) {
          throw const FormatException();
        }
        final local = snapshot.content.indexOf(before);
        if (local < 0 || snapshot.content.indexOf(before, local + 1) >= 0) {
          throw const FormatException();
        }
        final start = snapshot.start + local;
        final edits = groups.putIfAbsent(path, () => []);
        if (edits.length >= 8 ||
            edits.any(
              (e) => start < e.end && start + before.length > e.start,
            )) {
          throw const FormatException();
        }
        edits.add(AiReplacement(start, start + before.length, before, after));
      }
      if (groups.length > 8) throw const FormatException();
      return [
        for (final entry in groups.entries)
          AiEditProposal(
            snapshots.singleWhere((s) => s.path == entry.key),
            entry.value..sort((a, b) => a.start.compareTo(b.start)),
          ),
      ];
    } catch (_) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
  }
}
