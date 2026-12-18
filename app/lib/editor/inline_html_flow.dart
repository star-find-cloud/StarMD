import 'package:flark/code.dart' show codeInfoLanguage;
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../files/workspace_references.dart';
import '../l10n/strings.dart';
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

  @override
  State<InlineHtmlFlow> createState() => _InlineHtmlFlowState();
}

class _InlineHtmlFlowState extends State<InlineHtmlFlow> {
  final _host = GlobalKey();
  static final _marker = RegExp(r'^ {0,3}!\[\[([^\[\]]+)\]\][ \t]*$');
  Map<int, _Slot> _slots = {};
  Map<int, Rect> _positions = {};
  Rect _clip = Rect.zero;
  String? _source;
  bool? _sourceMode;
  bool _pending = false;

  @override
  void didUpdateWidget(covariant InlineHtmlFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.document != widget.document ||
        oldWidget.references?.browser != widget.references?.browser) {
      _slots = {};
      _positions = {};
      _source = null;
      _sourceMode = null;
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
    final oldSource = _source;
    _source = source;
    var prefix = 0;
    var tail = 0;
    var delta = 0;
    if (oldSource != null) {
      final limit = oldSource.length < source.length
          ? oldSource.length
          : source.length;
      while (prefix < limit &&
          oldSource.codeUnitAt(prefix) == source.codeUnitAt(prefix)) {
        prefix++;
      }
      while (tail < limit - prefix &&
          oldSource.codeUnitAt(oldSource.length - 1 - tail) ==
              source.codeUnitAt(source.length - 1 - tail)) {
        tail++;
      }
      delta = source.length - oldSource.length;
    }
    final next = <int, _Slot>{};
    final nextPositions = <int, Rect>{};
    final doc = engine.document;
    for (final row in doc.projection.rows) {
      if (row.shells.isNotEmpty) continue;
      final start = row.sourceStart;
      final end = row.sourceEnd;
      final _HtmlSlotKind kind;
      final String text;
      if (row.kind == live.RowKind.paragraph &&
          row.lineCount == 1 &&
          widget.document != null &&
          widget.references != null) {
        final raw = source.substring(start, end).trimRight();
        final match = _marker.firstMatch(raw);
        if (match == null) continue;
        text = match[1]!.trim();
        if (WorkspaceResourceKind.of(Uri.tryParse(text)?.path ?? '') !=
            WorkspaceResourceKind.html) {
          continue;
        }
        kind = _HtmlSlotKind.reference;
      } else if (row.kind == live.RowKind.htmlBlock) {
        kind = _HtmlSlotKind.fragment;
        text = row.text;
      } else if (row.fenced &&
          codeInfoLanguage(doc.codeInfo(row) ?? '').toLowerCase() == 'html') {
        kind = _HtmlSlotKind.fence;
        text = row.text;
      } else {
        continue;
      }
      final previousStart = end <= prefix
          ? start
          : start >= source.length - tail
          ? start - delta
          : null;
      final previous = _slots[previousStart];
      if (previous != null && previous.kind == kind && previous.text == text) {
        next[start] = previous;
        if (_positions[previousStart] case final rect?) {
          nextPositions[start] = rect;
        }
      } else {
        next[start] = _Slot(kind, text);
      }
    }
    _slots = next;
    _positions = nextPositions;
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
          widget.editor(
            enabled
                ? _slots.map((pos, slot) => MapEntry(pos, slot.height))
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
        visible: _positions.containsKey(start),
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
