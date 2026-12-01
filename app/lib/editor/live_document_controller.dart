import 'package:flark/session.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/code.dart';

import 'source_text_controller.dart';
import 'fence_input_controller.dart';
import '../core/errors/app_error.dart';

/// Owns parser, projection and input for one document. Disk writes still use
/// DocumentSession; the live engine never owns persisted document bytes.
class LiveDocumentController {
  LiveDocumentController._(
    this.source,
    this.lease,
    this.engine,
    FenceDraftParser parser,
  ) : input = FenceInputController(engine, parser) {
    input.addListener(_fromLive);
    source.addListener(_fromSource);
  }
  final SourceTextController source;
  final FlarkBackendLease lease;
  final live.FlarkEditor engine;
  final FenceInputController input;
  bool _updating = false;
  String? _compositionSource;
  static Future<LiveDocumentController> create(
    SourceTextController source,
  ) async {
    final lease = await loadFlarkBackend();
    try {
      final parser = FenceDraftParser(lease.backend);
      return LiveDocumentController._(
        source,
        lease,
        live.FlarkEditor(
          parser,
          text: logicalLines(source.text),
          codeEditing: FlarkCodeMirror(),
          syncLimit: 128 * 1024,
          liveLimits: const live.FlarkLiveLimits(
            lines: 12000,
            blocks: 12000,
            runs: 32768,
          ),
        ),
        parser,
      );
    } catch (_) {
      lease.dispose();
      rethrow;
    }
  }

  void _fromLive() {
    if (_updating) return;
    _updating = true;
    try {
      if (input.composing) {
        _compositionSource ??= source.text;
      }
      final history = engine.history.checkpoint();
      source.retainHistory([
        source.text,
        engine.source,
        ?_compositionSource,
        for (final entry in history.undo) entry.source,
        for (final entry in history.redo) entry.source,
      ]);
      // Publish the completed input transaction, including UTF-16 composing
      // coordinates. Engine notifications can occur mid-composition update.
      source.value = input.value;
      if (!input.composing) _compositionSource = null;
    } finally {
      _updating = false;
    }
  }

  void _fromSource() {
    if (_updating || logicalLines(source.text) == engine.source) return;
    _updating = true;
    try {
      input.resetOpening();
      engine.loadMarkdown(logicalLines(source.text));
    } finally {
      _updating = false;
    }
  }

  void dispose() {
    source.removeListener(_fromSource);
    input.removeListener(_fromLive);
    input.dispose();
    lease.dispose();
  }

  /// Apply reviewed exact raw text as one engine edit, preserving raw separators
  /// and existing undo history. Caller has already validated path/disk identity.
  void applyReviewedText(String nextRaw, {required int expectedRevision}) {
    if (source.session.revision != expectedRevision || input.composing) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final before = source.text;
    final after = logicalLines(nextRaw);
    if (!source.canPreserveRawHistory(nextRaw)) {
      throw const AppError(AppErrorCode.aiProposalInvalid);
    }
    var start = 0;
    while (start < before.length &&
        start < after.length &&
        before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    var suffix = 0;
    while (suffix < before.length - start &&
        suffix < after.length - start &&
        before.codeUnitAt(before.length - suffix - 1) ==
            after.codeUnitAt(after.length - suffix - 1)) {
      suffix++;
    }
    bool insidePair(String text, int offset) =>
        offset > 0 &&
        offset < text.length &&
        text.codeUnitAt(offset - 1) >= 0xd800 &&
        text.codeUnitAt(offset - 1) <= 0xdbff &&
        text.codeUnitAt(offset) >= 0xdc00 &&
        text.codeUnitAt(offset) <= 0xdfff;
    if (insidePair(before, start) || insidePair(after, start)) start--;
    while (suffix > 0 &&
        (insidePair(before, before.length - suffix) ||
            insidePair(after, after.length - suffix))) {
      suffix--;
    }
    if (before == after) throw const AppError(AppErrorCode.aiProposalInvalid);
    final applied = source.withRawText(
      nextRaw,
      () => input.command(
        live.ReplaceRange(
          start,
          before.length - suffix,
          after.substring(start, after.length - suffix),
        ),
        expectedRevision: engine.revision,
      ),
    );
    if (!applied || source.session.text != nextRaw) {
      throw const AppError(AppErrorCode.editorInsertFailed);
    }
  }
}
