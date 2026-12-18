import 'package:flark/code.dart' show codeInfoLanguage;
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'document_source_changes.dart';
import 'inline_html_block.dart';
import 'live_document_controller.dart';

enum _HtmlSlotKind { reference, fragment, fence }

class _Slot {
  _Slot(this.kind, this.text) : showSource = kind == _HtmlSlotKind.fence;
  final _HtmlSlotKind kind;
  final String text;
  bool running = false;
  bool showSource;
  Rect? lastPosition;
  int length = 0;

  double get height => switch (kind) {
    _HtmlSlotKind.reference => running ? 736 : 146,
    _HtmlSlotKind.fragment => showSource ? 52 : 100,
    _HtmlSlotKind.fence => showSource ? 52 : 164,
  };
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
    this.covered = false,
  });

  final LiveDocumentController controller;
  final Widget Function(
    Map<int, double> insets,
    Set<int> hiddenSources,
    VoidCallback? onPaint,
  )
  editor;
  final GlobalKey<live.FlarkEditorWidgetState> editorKey;
  final String? document;
  final WorkspaceReferences? references;
  final bool Function()? current;
  final bool covered;

  @override
  State<InlineHtmlFlow> createState() => _InlineHtmlFlowState();
}

class _InlineHtmlFlowState extends State<InlineHtmlFlow> {
  final _host = GlobalKey();
  static final _marker = RegExp(r'^ {0,3}!\[\[([^\[\]]+)\]\][ \t]*$');
  Map<int, _Slot> _slots = {};
  Map<int, Rect> _positions = {};
  Map<int, List<int>> _rows = {};
  Rect _clip = Rect.zero;
  String? _source;
  bool? _sourceMode;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    widget.controller.sourceChanges.addListener(_moveSlots);
  }

  @override
  void dispose() {
    widget.controller.sourceChanges.removeListener(_moveSlots);
    super.dispose();
  }

  void _moveSlots(List<SourceSplice> edits) {
    _source = null;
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
      _source = null;
      _sourceMode = null;
      _rows = {};
    }
  }

  void _collect() {
    final engine = widget.controller.engine;
    final source = engine.source;
    if (_source == source && _sourceMode == engine.sourceMode) return;
    _sourceMode = engine.sourceMode;
    if (engine.sourceMode) {
      _positions = {};
      // Returning from source mode requires another explicit run.
      _slots = {};
      _source = null;
      return;
    }
    _source = source;
    final next = <int, _Slot>{};
    final positions = <int, Rect>{};
    final rows = <int, List<int>>{};
    void register(
      live.ProjectedRow row,
      int start,
      int end,
      _HtmlSlotKind kind,
      String text,
    ) {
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
      (rows[row.sourceStart] ??= []).add(start);
      final rect = _positions[start];
      if (identical(slot, old) && rect != null) positions[start] = rect;
    }

    final doc = engine.document;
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
          final text = match[1]!.trim();
          if (WorkspaceResourceKind.of(Uri.tryParse(text)?.path ?? '') ==
              WorkspaceResourceKind.html) {
            register(row, start, end, _HtmlSlotKind.reference, text);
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
    _rows = rows;
    _slots = next;
    _positions = positions;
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
      final next = <int, Rect>{};
      for (final MapEntry(key: row, value: band) in geometry.blocks.entries) {
        var top = band.top;
        for (final start in _rows[row] ?? const <int>[]) {
          final height = _slots[start]!.height;
          final rect = Rect.fromLTWH(band.left, top, band.width, height);
          if (geometry.clip.overlaps(rect)) next[start] = rect;
          top += height;
        }
      }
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
          widget.editor(
            enabled
                ? _rows.map(
                    (pos, children) => MapEntry(
                      pos,
                      children.fold<double>(
                        0,
                        (sum, start) => sum + _slots[start]!.height,
                      ),
                    ),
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
      return InlineHtmlReference(
        references: widget.references!,
        document: widget.document!,
        reference: slot.text,
        current: () =>
            mounted &&
            _slots.containsValue(slot) &&
            (widget.current?.call() ?? true),
        clip: _clip,
        visible: _positions.containsKey(start) && !widget.covered,
        onRunning: (value) => setState(() => slot.running = value),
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
