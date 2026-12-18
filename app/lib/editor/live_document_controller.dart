import 'package:flark/session.dart';
import 'package:flark/flark.dart' show HistoryEntry;
import 'package:flutter/foundation.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/code.dart';

import 'document_find.dart';
import 'document_source_changes.dart';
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
  ) : input = FenceInputController(engine, parser),
      sourceChanges = DocumentSourceChanges(engine) {
    input.onBoundaryHistoryStarted = sourceChanges.beginBoundaryHistory;
    input.onBoundaryHistoryFinished = sourceChanges.finishBoundaryHistory;
    input.addListener(_fromLive);
    source.addListener(_fromSource);
  }
  final SourceTextController source;
  final FlarkBackendLease lease;
  final live.FlarkEditor engine;
  final FenceInputController input;
  final DocumentSourceChanges sourceChanges;
  DocumentFindController? _find;
  DocumentFindController get find => _find ??= DocumentFindController(
    source,
    input,
    lease.backend,
    sourceChanges: sourceChanges,
  );
  final readingPosition = live.FlarkReadingPosition();
  final _readingHeading = ValueNotifier<int?>(null);

  /// Source line of the heading at the reading viewport, not the caret.
  ValueListenable<int?> get readingHeading => _readingHeading;

  // The mounted editor owns geometry and focus. A replacement controller
  // consumes this one-shot anchor after the new projection has been laid out.
  ({int offset, double y, bool focused})? Function()? readViewport;
  ({int offset, double y, bool focused})? pendingViewport;
  VoidCallback? returnEditorFocus;
  // Home intercepts route pops while a document is open.
  bool Function()? dismissExpandedHtml;
  bool _editingFenceLanguage = false;
  void Function()? inputStateChanged;
  bool get editingFenceLanguage => _editingFenceLanguage;
  set editingFenceLanguage(bool value) {
    if (_editingFenceLanguage == value) return;
    _editingFenceLanguage = value;
    inputStateChanged?.call();
  }

  final _outlines = Expando<List<live.ProjectedRow>>();

  /// Document-wide navigation in logical source coordinates. A selection
  /// change can reuse the immutable projection without rescanning its rows.
  List<live.ProjectedRow> get outlineRows {
    if (engine.sourceMode) return const [];
    final rows = engine.document.projection.rows;
    final cached = _outlines[rows];
    if (cached != null) return cached;
    Iterable<live.ProjectedRow> entries(live.RowKind kind) =>
        rows.where((row) => row.kind == kind && row.text.trim().isNotEmpty);
    final headings = entries(live.RowKind.heading).toList();
    return _outlines[rows] = List.unmodifiable(
      headings.isEmpty ? entries(live.RowKind.paragraph) : headings,
    );
  }

  void updateReadingHeading(double Function(int) sourceY, bool atEnd) {
    final entries = outlineRows;
    if (entries.isEmpty || entries.first.kind != live.RowKind.heading) {
      _readingHeading.value = null;
      return;
    }
    if (atEnd) {
      _readingHeading.value = entries.last.firstLine;
      return;
    }
    // Match the desktop prototype. Search ordered headings without scanning
    // the outline on every scroll frame.
    var low = 0;
    var high = entries.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (sourceY(entries[mid].sourceForDisplay(0)) < 48) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    _readingHeading.value = entries[low > 0 ? low - 1 : 0].firstLine;
  }

  bool _updating = false;
  ({String source, String raw})? _compositionBaseline;
  // Two history entries can have the same LF projection and different raw
  // delimiters. Tie the disk-preserving text to the kernel entry, not its text.
  final _rawHistory = Expando<String>();
  HistoryEntry? _previousUndo, _previousRedo;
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
          // The surface lays out a bounded source-line window. Keep the
          // kernel's writable UTF-8 ceiling and independent parse limits.
          syncLimit: live.FlarkEditor.defaultSourceLimit,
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
        _compositionBaseline ??= (
          source: source.text,
          raw: source.session.text,
        );
      }
      final history = engine.history.checkpoint();
      final undo = engine.history.undoTarget;
      final redo = engine.history.redoTarget;
      final before = source.text;
      final raw = source.session.text;
      final composition = _compositionBaseline;
      // A single input batch can commit the composition and then apply Return
      // as a separate undo step. Find the preedit baseline among new groups.
      if (composition != null && !input.composing) {
        final previousGroup = _previousUndo?.group;
        for (final entry in history.undo.reversed) {
          if (previousGroup != null && entry.group <= previousGroup) break;
          if (entry.source != composition.source) continue;
          _rawHistory[entry] ??= composition.raw;
          break;
        }
      }
      for (final entry in history.undo.followedBy(history.redo)) {
        if (_rawHistory[entry] == null && entry.source == before) {
          _rawHistory[entry] = raw;
        }
      }
      // Undo and redo consume an entry and create its counterpart on the
      // other stack. Ordinary edits instead clear redo and open a new group.
      HistoryEntry? restoring(
        HistoryEntry? target,
        HistoryEntry? sameSide,
        HistoryEntry? newOpposite,
        HistoryEntry? oldOpposite,
      ) =>
          target != null &&
              !identical(target, sameSide) &&
              newOpposite?.group == target.group &&
              !identical(newOpposite, oldOpposite) &&
              target.source == engine.source
          ? target
          : null;
      final restoredEntry =
          restoring(_previousUndo, undo, redo, _previousRedo) ??
          restoring(_previousRedo, redo, undo, _previousUndo);
      _previousUndo = undo;
      _previousRedo = redo;
      source.retainHistory([
        source.text,
        engine.source,
        ?_compositionBaseline?.source,
        for (final entry in history.undo) entry.source,
        for (final entry in history.redo) entry.source,
      ]);
      // Publish the completed input transaction, including UTF-16 composing
      // coordinates. Engine notifications can occur mid-composition update.
      final restored =
          (restoredEntry == null ? null : _rawHistory[restoredEntry]) ??
          (composition != null &&
                  !input.composing &&
                  engine.source == composition.source
              ? composition.raw
              : null);
      void publish() => source.applyLiveValue(
        input.value,
        historyMove: restoredEntry != null,
      );
      if (restored == null) {
        publish();
      } else {
        source.withRawText(restored, publish);
      }
      if (!input.composing) _compositionBaseline = null;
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
    _find?.dispose();
    input.onBoundaryHistoryStarted = null;
    input.onBoundaryHistoryFinished = null;
    sourceChanges.dispose();
    inputStateChanged = null;
    source.removeListener(_fromSource);
    input.removeListener(_fromLive);
    input.dispose();
    _readingHeading.dispose();
    lease.dispose();
  }

  /// Copies the selected Markdown directly from the session, including its
  /// original line endings. Projection coordinates only locate hidden syntax.
  String copySelectionText() {
    final selection = engine.selection;
    if (selection.isCollapsed) return '';
    var start = selection.start, end = selection.end;
    final raw = source.session.text;
    if (start == 0 && end == engine.source.length) return raw;
    if (!engine.sourceMode) {
      final doc = engine.document;
      final rows = doc.projection.rows;
      final from = doc.displayOf(start), to = doc.displayOf(end);
      final first = rows[from.row], last = rows[to.row];

      // Include the delimiters and destination of fully selected inline runs.
      // Compare visible offsets so nested formatting is included as well.
      for (final row in {first, last}) {
        for (final owner in doc.ownersOf(row)) {
          final left = row.displayForSource(owner.contentStart).$1;
          final right = row.displayForSource(owner.contentEnd).$1;
          if (left == right ||
              (row == first && left < from.offset) ||
              (row == last && right > to.offset)) {
            continue;
          }
          if (owner.start < start) start = owner.start;
          if (owner.end > end) end = owner.end;
        }
      }

      // Both endpoints can project into one cell even when their source
      // anchors include table padding. Keep inline markup, not table syntax.
      if (first == last &&
          first.kind == live.RowKind.tableCell &&
          first.tableRowBlock >= 0 &&
          doc.model.lineOfUtf16(selection.start) == first.firstLine &&
          doc.model.lineOfUtf16(selection.end) == first.firstLine) {
        return raw.substring(
          source.rawOffsetForLogical(
            start.clamp(first.sourceStart, first.sourceEnd),
          ),
          source.rawOffsetForLogical(
            end.clamp(first.sourceStart, first.sourceEnd),
          ),
        );
      }

      // Each table cell is a separate projected row on one source line.
      // Expand to the physical line only when its visible content is covered.
      final startsLine =
          first.kind != live.RowKind.tableCell || first.column == 0;
      final endsLine =
          last.kind != live.RowKind.tableCell ||
          last.index + 1 == rows.length ||
          rows[last.index + 1].tableRowBlock != last.tableRowBlock;
      final sameLine = first.firstLine == last.firstLine;
      final startsRow = from.offset == 0 && startsLine;
      final endsRow = to.offset == last.text.length && endsLine;
      if (startsRow && (!sameLine || endsRow)) {
        final lineStart = doc.model.lineStartUtf16(first.firstLine);
        if (lineStart < start) start = lineStart;
      }
      if (endsRow && (!sameLine || startsRow)) {
        final lineEnd = doc.projection.lineContentEnd(
          last.firstLine + last.lineCount - 1,
        );
        if (lineEnd > end) end = lineEnd;
      }
    }
    return raw.substring(
      source.rawOffsetForLogical(start),
      source.rawOffsetForLogical(end),
    );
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
