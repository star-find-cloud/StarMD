import 'package:flark/session.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/code.dart';

import 'source_text_controller.dart';
import 'fence_input_controller.dart';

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
}
