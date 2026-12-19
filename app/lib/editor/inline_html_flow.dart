import 'package:flark/code.dart' show codeInfoLanguage;
import 'package:flark/render_model.dart' show RunKind;
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import '../ui/offline_html_viewport.dart';
import 'document_source_changes.dart';
import 'inline_html_block.dart';
import 'live_document_controller.dart';

typedef InlineHtmlEdit = void Function(
  String reference,
  ({int start, int end}) range,
  int revision,
  bool remove,
);

enum _HtmlSlotKind { reference, fragment, fence }

class _Slot {
  _Slot(this.kind, this.text) : showSource = kind == _HtmlSlotKind.fence;
  final _HtmlSlotKind kind;
  final String text;
  bool running = false;
  OfflineHtmlViewport? desktopViewport;
  bool showSource;
  Rect? lastPosition;
  int length = 0;

  double get height => switch (kind) {
    _HtmlSlotKind.reference => _referenceHeight,
    _HtmlSlotKind.fragment => showSource ? 52 : 100,
    _HtmlSlotKind.fence => showSource ? 52 : 164,
  };

  double get _referenceHeight {
    if (!running) return 146;
    final viewport = desktopViewport;
    final rect = lastPosition;
    if (viewport == null || rect == null) return 736;
    return viewport.inlineHeight(rect.width) +
        InlineHtmlReference.cardChromeHeight;
  }
}

/// Hosts interactive children beside the painted editor. The editor reserves
/// the slots in its own scroll layout and owns all text and selection.
class InlineHtmlFlow extends StatefulWidget {
  const InlineHtmlFlow({
    super.key,
    required this.controller,
    required this.editor,
    required this.editorKey,
    required this.document,
    required this.references,
    required this.current,
    required this.captureReturnFocus,
    this.covered = false,
    this.onReferenceEdit,
  });

  final LiveDocumentController controller;
  final Widget Function(
    live.Projection? hostedProjection,
    Map<int, live.FlarkBlockInset> insets,
    Map<int, List<live.FlarkInlineBlock>> inlineBlocks,
    Set<int> hiddenSources,
    VoidCallback? onPaint,
  )
  editor;
  final GlobalKey<live.FlarkEditorWidgetState> editorKey;
  final String? document;
  final WorkspaceReferences? references;
  final bool Function()? current;
  final VoidCallback Function() captureReturnFocus;
  final bool covered;
  final InlineHtmlEdit? onReferenceEdit;

  @override
  State<InlineHtmlFlow> createState() => _InlineHtmlFlowState();
}

class _InlineHtmlFlowState extends State<InlineHtmlFlow> {
  final _host = GlobalKey();
  static final _marker = RegExp(r'^ {0,3}!\[\[([^\[\]]+)\]\][ \t]*$');
  Map<int, _Slot> _slots = {};
  Map<int, Rect> _positions = {};
  Map<int, int> _blockRows = {};
  Map<int, List<({int source, int after})>> _lineAnchors = {};
  Rect _clip = Rect.zero;
  live.Projection? _projection;
  bool? _sourceMode;
  bool _pending = false;
  _Slot? _expanded;
  VoidCallback? _collapsePreview;

  _Slot? get _activePreview {
    final slot = _expanded;
    return slot != null &&
            !widget.controller.engine.sourceMode &&
            _slots.containsValue(slot)
        ? slot
        : null;
  }

  bool _dismissExpandedHtml() {
    final collapse = _collapsePreview;
    if (_activePreview == null || collapse == null) return false;
    collapse();
    return true;
  }

  void _unbindPreview(LiveDocumentController controller) {
    if (controller.dismissExpandedHtml == _dismissExpandedHtml) {
      controller.dismissExpandedHtml = null;
    }
    _collapsePreview = null;
    _expanded = null;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.sourceChanges.addListener(_moveSlots);
  }

  @override
  void dispose() {
    widget.controller.sourceChanges.removeListener(_moveSlots);
    _unbindPreview(widget.controller);
    super.dispose();
  }

  void _moveSlots(List<SourceSplice> edits) {
    _projection = null;
    if (_slots.isEmpty) return;
    if (edits.isEmpty) {
      _slots = {};
      _positions = {};
      return;
    }
    for (final edit in edits) {
      final next = <int, _Slot>{};
      final positions = <int, Rect>{};
      for (final MapEntry(key: start, value: slot) in _slots.entries) {
        final int moved;
        if (start >= edit.end) {
          moved = start + edit.length - (edit.end - edit.start);
        } else if (start + slot.length <= edit.start) {
          moved = start;
        } else {
          // The original occurrence was changed; never give its run or
          // approval to a replacement with coincidentally identical text.
          continue;
        }
        next[moved] = slot;
        if (_positions[start] case final rect?) positions[moved] = rect;
      }
      _slots = next;
      _positions = positions;
    }
  }

  @override
  void didUpdateWidget(covariant InlineHtmlFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.sourceChanges.removeListener(_moveSlots);
      widget.controller.sourceChanges.addListener(_moveSlots);
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.document != widget.document ||
        oldWidget.references?.browser != widget.references?.browser) {
      _slots = {};
      _positions = {};
      _projection = null;
      _sourceMode = null;
      _blockRows = {};
      _lineAnchors = {};
      _unbindPreview(oldWidget.controller);
    }
  }

  void _collect() {
    final engine = widget.controller.engine;
    final source = engine.source;
    final projection = engine.sourceMode ? null : engine.document.projection;
    if (identical(_projection, projection) &&
        _sourceMode == engine.sourceMode) {
      return;
    }
    _sourceMode = engine.sourceMode;
    if (engine.sourceMode) {
      _positions = {};
      // Returning from source mode requires another explicit run.
      _slots = {};
      _projection = null;
      _unbindPreview(widget.controller);
      return;
    }
    _projection = projection;
    final next = <int, _Slot>{};
    final positions = <int, Rect>{};
    final blocks = <int, int>{};
    final lines = <int, List<({int source, int after})>>{};
    void register(
      live.ProjectedRow row,
      int start,
      int end,
      _HtmlSlotKind kind,
      String text, {
      int? after,
    }) {
      final old = _slots[start];
      final slot =
          old != null &&
                    old.kind == kind &&
                    old.text == text &&
                    old.length == end - start
                ? old
                : _Slot(kind, text)
            ..length = end - start;
      next[start] = slot;
      if (after == null) {
        blocks[row.sourceStart] = start;
      } else {
        (lines[row.sourceStart] ??= []).add((source: start, after: after));
      }
      final rect = _positions[start];
      if (identical(slot, old) && rect != null) positions[start] = rect;
    }

    final doc = engine.document;
    // Use full parser ranges, not just styled display segments. The
    // destination and title of a Markdown link do not produce display spans.
    final excluded = doc.model.runs
        .where(
          (run) =>
              run.kind == RunKind.link ||
              run.kind == RunKind.autolink ||
              run.kind == RunKind.image ||
              run.kind == RunKind.code,
        )
        .iterator;
    var hasExcluded = excluded.moveNext();
    for (final row in doc.projection.rows) {
      if (row.shells.isNotEmpty) continue;
      if (row.kind == live.RowKind.paragraph &&
          widget.document != null &&
          widget.references != null) {
        for (
          var line = row.firstLine;
          line < row.firstLine + row.lineCount;
          line++
        ) {
          final start = doc.model.lineStartUtf16(line);
          final end = doc.projection.lineContentEnd(line);
          final match = _marker.firstMatch(source.substring(start, end));
          if (match == null) continue;
          while (hasExcluded && excluded.current.endUtf16 <= start) {
            hasExcluded = excluded.moveNext();
          }
          if (hasExcluded && excluded.current.startUtf16 < end) continue;
          final text = match[1]!.trim();
          if (WorkspaceResourceKind.of(Uri.tryParse(text)?.path ?? '') ==
              WorkspaceResourceKind.html) {
            final hasFollowingLine = line + 1 < row.firstLine + row.lineCount;
            register(
              row,
              start,
              end,
              _HtmlSlotKind.reference,
              text,
              after: hasFollowingLine
                  ? row.displayForSource(doc.model.lineStartUtf16(line + 1)).$1
                  : null,
            );
          }
        }
      } else if (row.kind == live.RowKind.htmlBlock) {
        register(
          row,
          row.sourceStart,
          row.sourceEnd,
          _HtmlSlotKind.fragment,
          row.text,
        );
      } else if (row.fenced &&
          codeInfoLanguage(doc.codeInfo(row) ?? '').toLowerCase() == 'html') {
        register(
          row,
          row.sourceStart,
          row.sourceEnd,
          _HtmlSlotKind.fence,
          row.text,
        );
      }
    }
    _blockRows = blocks;
    _lineAnchors = lines;
    _slots = next;
    _positions = positions;
    if (_expanded != null && _activePreview == null) {
      _unbindPreview(widget.controller);
    }
  }

  void _paint() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!mounted) return;
      final geometry = widget.editorKey.currentState?.hostBlockGeometry;
      final box = _host.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || geometry == null) return;
      final next = geometry.blocks;
      if (mapEquals(_positions, next) && _clip == geometry.clip) return;
      setState(() {
        _clip = geometry.clip;
        _positions = next;
        for (final entry in next.entries) {
          _slots[entry.key]?.lastPosition = entry.value;
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller.input,
    builder: (context, _) {
      _collect();
      final enabled = !widget.controller.engine.sourceMode;
      final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
      final host = _host.currentContext?.findRenderObject();
      final origin = host is RenderBox && host.hasSize
          ? host.localToGlobal(Offset.zero)
          : Offset.zero;
      return Stack(
        key: _host,
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: _activePreview != null,
            child: widget.editor(
              _projection,
              enabled
                  ? _blockRows.map(
                      (row, source) => MapEntry(row, (
                        source: source,
                        height: _slots[source]!.height,
                      )),
                    )
                  : const {},
              enabled
                  ? _lineAnchors.map(
                      (row, anchors) => MapEntry(row, [
                        for (final anchor in anchors)
                          (
                            source: anchor.source,
                            after: anchor.after,
                            height: _slots[anchor.source]!.height,
                          ),
                      ]),
                    )
                  : const {},
              enabled
                  ? {
                      for (final entry in _slots.entries)
                        if (entry.value.kind != _HtmlSlotKind.reference &&
                            !entry.value.showSource)
                          entry.key,
                    }
                  : const {},
              enabled && _slots.isNotEmpty ? _paint : null,
            ),
          ),
          if (enabled)
            for (final entry in _slots.entries)
              if ((_positions[entry.key] ?? entry.value.lastPosition)
                  case final rect?)
                Positioned.fromRect(
                  key: ObjectKey(entry.value),
                  rect: rect.shift(-origin),
                  child: Offstage(
                    offstage: !_positions.containsKey(entry.key),
                    child: _buildSlot(s, entry.key, entry.value),
                  ),
                ),
        ],
      );
    },
  );

  Widget _buildSlot(Strings s, int start, _Slot slot) {
    if (slot.kind == _HtmlSlotKind.reference) {
      final edit = widget.onReferenceEdit;
      final revision = widget.controller.engine.revision;
      void apply(bool remove) {
        if (_slots[start] != slot) return;
        edit?.call(
          slot.text,
          (start: start, end: start + slot.length),
          revision,
          remove,
        );
      }

      final active = _activePreview;
      // The native page can still be visible after its toolbar has scrolled
      // out. Retire tooltips with their anchors, including during fade-out.
      final rect = _positions[start];
      return TooltipVisibility(
        visible:
            active == null &&
            rect != null &&
            rect.top + InlineHtmlReference.toolbarHeight > _clip.top,
        child: InlineHtmlReference(
          references: widget.references!,
          document: widget.document!,
          reference: slot.text,
          onReplace: edit == null ? null : () => apply(false),
          onRemove: edit == null ? null : () => apply(true),
          current: () =>
              mounted &&
              _slots.containsValue(slot) &&
              (widget.current?.call() ?? true),
          clip: _clip,
          captureReturnFocus: widget.captureReturnFocus,
          // Workspace panels may cover the inline cards, not the preview
          // above them. The native surface also checks the current route.
          visible:
              active == slot ||
              (!widget.covered &&
                  active == null &&
                  _positions.containsKey(start)),
          onRunning: (value) => setState(() {
            slot.running = value;
            if (!value) slot.desktopViewport = null;
          }),
          onDesktopViewport: (layout) =>
              setState(() => slot.desktopViewport = layout),
          onExpanded: (collapse) => setState(() {
            if (collapse != null) {
              _expanded = slot;
              _collapsePreview = collapse;
              widget.controller.dismissExpandedHtml = _dismissExpandedHtml;
            } else if (_expanded == slot) {
              _unbindPreview(widget.controller);
            }
          }),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: () => setState(() => slot.showSource = !slot.showSource),
            child: Text(
              s.get(
                slot.showSource ? 'inlineHtmlPreview' : 'projectViewSource',
              ),
            ),
          ),
        ),
        if (!slot.showSource)
          Expanded(child: InlineHtmlFragment(source: slot.text)),
      ],
    );
  }
}
