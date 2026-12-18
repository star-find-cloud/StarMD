import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flark/flark.dart';
import 'package:flark/code.dart';
import 'package:flark/render_model.dart' show BlockFlag;

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, kIsWeb, listEquals, mapEquals, setEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'theme.dart';
import 'source_window.dart';
import 'image_previews.dart';

part 'horizontal_overflow.dart';
part 'viewport_rows.dart';

/// Emitted from actual paint, after all visible rows and the caret are drawn.
/// Tests can distinguish a current, styled frame from a settled text transcript.
class FlarkPaintObservation {
  const FlarkPaintObservation(
    this.revision,
    this.snapshot,
    this.rows,
    this.styles,
    this.caret,
    this.caretSource,
    this.selectionRects,
    this.resolvedStyles,
    this.frameNumber, {
    this.images = const [],
  });
  final int revision;
  final FlarkEditorSnapshot snapshot;
  final List<String> rows;
  final List<List<int>> styles;
  final List<List<TextStyle>> resolvedStyles;
  final int frameNumber;
  final Rect? caret;
  final int caretSource;
  final List<Rect> selectionRects;
  final List<FlarkImageObservation> images;
}

class FlarkImageObservation {
  const FlarkImageObservation(
    this.sourceStart,
    this.destination,
    this.rect,
    this.state,
  );
  final int sourceStart;
  final String destination, state;
  final Rect rect;
}

/// A derived illustration in logical pixels at its natural size.
typedef FencePreview = ({Size size, CustomPainter painter});
typedef FencePreviewBuilder =
    FencePreview? Function(String language, String source);

typedef FlarkBlockInset = ({int source, double height});
typedef FlarkInlineBlock = ({int source, int after, double height});

/// Ordered, non-overlapping UTF-16 matches, independent of editor selection.
class FlarkSearchHighlights {
  const FlarkSearchHighlights({this.ranges = const [], this.active});

  final List<({int start, int end})> ranges;
  final int? active;
}

class FlarkSurface extends LeafRenderObjectWidget {
  const FlarkSurface({
    super.key,
    required this.controller,
    required this.theme,
    this.textScaler = TextScaler.noScaling,
    required this.focused,
    required this.viewportHeight,
    required this.scrollOffset,
    this.readOnly = false,
    this.selectable = false,
    this.onCopy,
    this.onPaint,
    this.onFocus,
    this.revealDuringLayout,
    this.preserveReadingViewport = false,
    this.searchHighlights,
    this.searchHighlightColor,
    this.activeSearchHighlightColor,
    this.searchPageOffset,
    this.baseUri,
    this.imageProvider,
    this.showImagePreviews = true,
    this.editingCodeRow,
    this.fencePreviewBuilder,
    this.hostedProjection,
    this.blockInsets = const {},
    this.inlineBlocks = const {},
    this.hiddenBlockSources = const {},
    this.onHostBlockPaint,
    this.emptyCodeLanguageLabel,
    this.handles,
  });
  final Uri? baseUri;
  final FlarkImageProvider? imageProvider;
  final bool showImagePreviews;
  final int? editingCodeRow;
  final FencePreviewBuilder? fencePreviewBuilder;

  /// Host-owned space below a row, keyed by UTF-16 source start.
  final Projection? hostedProjection;
  final Map<int, FlarkBlockInset> blockInsets;

  /// Physical-line host slots by owning projected row. [FlarkInlineBlock.after]
  /// is the display offset after the real line break, not a source offset.
  final Map<int, List<FlarkInlineBlock>> inlineBlocks;
  final Set<int> hiddenBlockSources;
  final VoidCallback? onHostBlockPaint;
  final String? emptyCodeLanguageLabel;
  final FlarkSurfaceController controller;
  final FlarkThemeData theme;
  final TextScaler textScaler;
  final bool focused, readOnly, selectable;
  final VoidCallback? onCopy;
  final double viewportHeight, scrollOffset;
  final ValueChanged<FlarkPaintObservation>? onPaint;
  final VoidCallback? onFocus;
  final double Function(Rect, double, double)? revealDuringLayout;

  /// Keep the reading line, rather than the caret, on geometry-only changes.
  final bool preserveReadingViewport;
  final ValueListenable<FlarkSearchHighlights>? searchHighlights;
  final Color? searchHighlightColor, activeSearchHighlightColor;
  final int? searchPageOffset;

  /// Anchors for touch selection handles at the selection's start and end.
  final (LayerLink, LayerLink)? handles;
  @override
  RenderFlarkSurface createRenderObject(BuildContext context) =>
      RenderFlarkSurface(
        controller,
        theme,
        textScaler,
        focused,
        readOnly,
        viewportHeight,
        scrollOffset,
        onPaint,
        revealDuringLayout,
        preserveReadingViewport: preserveReadingViewport,
        searchHighlights: searchHighlights,
        searchHighlightColor: searchHighlightColor,
        activeSearchHighlightColor: activeSearchHighlightColor,
        searchPageOffset: searchPageOffset,
        position: Scrollable.maybeOf(context, axis: Axis.vertical)?.position,
        onFocus: onFocus,
        selectable: selectable,
        onCopy: onCopy,
        baseUri: baseUri,
        imageProvider: imageProvider,
        showImagePreviews: showImagePreviews,
        editingCodeRow: editingCodeRow,
        fencePreviewBuilder: fencePreviewBuilder,
        hostedProjection: hostedProjection,
        blockInsets: blockInsets,
        inlineBlocks: inlineBlocks,
        hiddenBlockSources: hiddenBlockSources,
        onHostBlockPaint: onHostBlockPaint,
        emptyCodeLanguageLabel: emptyCodeLanguageLabel,
        handles: handles,
      );
  @override
  void updateRenderObject(
    BuildContext context,
    RenderFlarkSurface renderObject,
  ) => renderObject.update(
    controller,
    theme,
    textScaler,
    focused,
    readOnly,
    viewportHeight,
    scrollOffset,
    onPaint,
    revealDuringLayout,
    preserveReadingViewport: preserveReadingViewport,
    searchHighlights: searchHighlights,
    searchHighlightColor: searchHighlightColor,
    activeSearchHighlightColor: activeSearchHighlightColor,
    searchPageOffset: searchPageOffset,
    position: Scrollable.maybeOf(context, axis: Axis.vertical)?.position,
    onFocus: onFocus,
    selectable: selectable,
    onCopy: onCopy,
    baseUri: baseUri,
    imageProvider: imageProvider,
    showImagePreviews: showImagePreviews,
    editingCodeRow: editingCodeRow,
    fencePreviewBuilder: fencePreviewBuilder,
    hostedProjection: hostedProjection,
    blockInsets: blockInsets,
    inlineBlocks: inlineBlocks,
    hiddenBlockSources: hiddenBlockSources,
    onHostBlockPaint: onHostBlockPaint,
    emptyCodeLanguageLabel: emptyCodeLanguageLabel,
    handles: handles,
  );
}

class _InlineCodeGap extends TextSpan {
  _InlineCodeGap(TextStyle style, {bool wrap = false})
    : super(text: wrap ? '\n' : ' ', style: style);
}

// Paint tabs as normal text so caret height and baseline match adjacent glyphs.
// Only the painter uses these offsets. Flark continues to edit the original.
class _CodeTabs {
  _CodeTabs(String source) {
    final buffer = StringBuffer();
    var column = 0;
    for (final unit in source.codeUnits) {
      if (unit == 9) {
        final width = 4 - column % 4;
        buffer.write(' ' * width);
        column += width;
      } else {
        buffer.writeCharCode(unit);
        column = unit == 10 ? 0 : column + 1;
      }
      offsets.add(buffer.length);
    }
    text = buffer.toString();
  }
  late final String text;
  final offsets = <int>[0];

  int sourceOffset(int paint) {
    var lo = 0, hi = offsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (offsets[mid] < paint) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo > 0 && paint - offsets[lo - 1] < offsets[lo] - paint) return lo - 1;
    return lo;
  }
}

class _RowLayout {
  _RowLayout(
    this.row,
    this.sourceStart,
    this.text,
    this.styles,
    this.gaps,
    this.hosts,
    this.tabs,
    this.painter,
    this.width,
    this.codeInfo,
    this.base,
  );
  ProjectedRow? row;
  int sourceStart;
  final String text;
  final List<int> styles;
  // UTF-16 display offsets where the painter inserts a spacer.
  final List<int> gaps;
  final List<FlarkInlineBlock> hosts;
  final _CodeTabs? tabs;
  int paintOffset(int display, {bool after = true}) {
    if (tabs != null) return tabs!.offsets[display];
    var offset = display;
    for (final gap in gaps) {
      if (gap > display || (!after && gap == display)) break;
      offset++;
    }
    return offset;
  }

  int displayOffset(int paint) {
    if (tabs != null) return tabs!.sourceOffset(paint);
    var display = paint;
    for (final gap in gaps) {
      if (gap >= display) break;
      display--;
    }
    return display;
  }

  bool followsHost(int display) => hosts.any((host) => host.after == display);

  int caretOffset(int display, int source) {
    final after =
        !gaps.contains(display) ||
        source >= row!.sourceForDisplay(display, anchor: Anchor.after);
    if (after) return paintOffset(display);
    // Delimiter anchors may sit on either side of ordinary code spacers,
    // but no text anchor belongs in a host-only line. Both must skip the
    // placeholder and its synthetic newline.
    return paintOffset(display, after: false) + (followsHost(display) ? 2 : 0);
  }

  List<ui.TextBox> boxes(int start, int end) => start >= end
      ? const []
      : painter.getBoxesForSelection(
          TextSelection(
            baseOffset: paintOffset(start),
            extentOffset: paintOffset(end, after: false),
          ),
        );

  bool hitFromRight(int paint, double x, double caretX) {
    final display = displayOffset(paint);
    if (gaps.contains(display)) return paint == paintOffset(display);
    return x > caretX;
  }

  final TextPainter painter;
  _HorizontalOverflow? overflow;
  double minimumCodeWidth = 0;
  double width;
  final String codeInfo;
  TextPainter? languageLabel;
  FencePreview? preview;
  Rect previewRect = Rect.zero;
  int? hostBlockSource;
  Rect? hostBlockRect;
  Map<int, Rect> hostLineRects = const {};
  bool hostSourceHidden = false;
  bool showSource = true;

  void dispose() {
    painter.dispose();
    languageLabel?.dispose();
  }

  /// The row style the painter was shaped with. Reuse requires the same style
  /// inputs, so a reused row does not merge its text styles again.
  final TextStyle base;
  Rect rect = Rect.zero;
  Rect blockRect = Rect.zero;
  Offset origin = Offset.zero;
  List<({Shell shell, double left, double width})> containers = const [];
  List<({InlineResource resource, Rect rect})> images = [];
}

/// Uses the same hit test as checkbox activation, including after scrolling or
/// a layout change underneath a stationary pointer.
class _TaskCursorTarget extends MouseTrackerAnnotation
    implements HitTestTarget {
  const _TaskCursorTarget() : super(cursor: SystemMouseCursors.click);

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {}
}

class RenderFlarkSurface extends RenderBox
    with RelayoutWhenSystemFontsChangeMixin {
  RenderFlarkSurface(
    this.controller,
    this.theme,
    this.textScaler,
    this.focused,
    this.readOnly,
    this.viewportHeight,
    this.scrollOffset,
    this.onPaint,
    this.revealDuringLayout, {
    this.preserveReadingViewport = false,
    ValueListenable<FlarkSearchHighlights>? searchHighlights,
    this.searchHighlightColor,
    this.activeSearchHighlightColor,
    this.searchPageOffset,
    this.position,
    this.onFocus,
    this.selectable = false,
    this.onCopy,
    Uri? baseUri,
    FlarkImageProvider? imageProvider,
    this.showImagePreviews = true,
    this.editingCodeRow,
    this.fencePreviewBuilder,
    this.hostedProjection,
    this.blockInsets = const {},
    this.inlineBlocks = const {},
    this.hiddenBlockSources = const {},
    this.onHostBlockPaint,
    this.emptyCodeLanguageLabel,
    this.handles,
  }) {
    _setSearchHighlights(searchHighlights);
    _images.configure(baseUri, imageProvider);
    _snapshot = controller.editor.snapshot;
    controller.addListener(_changed);
  }

  /// Rows shaped by surfaces in this isolate. Reuse regressions assert that an
  /// edit shapes only the rows whose presentation changed.
  static int shapedRows = 0;

  late final _images = SurfaceImageCache(markNeedsPaint);
  bool showImagePreviews;
  int? editingCodeRow;
  FencePreviewBuilder? fencePreviewBuilder;
  Projection? hostedProjection;
  Map<int, FlarkBlockInset> blockInsets;
  Map<int, List<FlarkInlineBlock>> inlineBlocks;
  Set<int> hiddenBlockSources;
  VoidCallback? onHostBlockPaint;
  String? emptyCodeLanguageLabel;
  FlarkSurfaceController controller;
  FlarkThemeData theme;
  TextScaler textScaler;
  TextStyle get style => theme.styles[FlarkTextRole.body]!;
  double metric(FlarkMetric role) => theme.metrics[role]!;
  Color color(FlarkColorRole role) => theme.colors[role]!;
  VoidCallback? onFocus;
  bool focused, readOnly, selectable;
  VoidCallback? onCopy;
  double viewportHeight, scrollOffset;
  ValueChanged<FlarkPaintObservation>? onPaint;
  double Function(Rect, double, double)? revealDuringLayout;
  bool preserveReadingViewport;
  ValueListenable<FlarkSearchHighlights>? _searchHighlights;
  Color? searchHighlightColor, activeSearchHighlightColor;
  int? searchPageOffset;

  void _setSearchHighlights(ValueListenable<FlarkSearchHighlights>? value) {
    if (_searchHighlights == value) return;
    _searchHighlights?.removeListener(markNeedsPaint);
    _searchHighlights = value;
    _searchHighlights?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  bool _needsReveal = true;
  ({FlarkEditorSnapshot snapshot, int source, double y, double pixels})?
  _readingAnchor;
  double _contentHeight = 0;
  Rect? _leadingParagraph, _trailingParagraph;
  bool? get _fenceBoundaryBefore => switch (controller) {
    FlarkController(:final fenceBoundaryBefore) => fenceBoundaryBefore,
    _ => null,
  };

  /// Leaders for the selection handles, painted at the bottom of the
  /// selection's first and last carets while a touch selection shows them.
  (LayerLink, LayerLink)? handles;
  @override
  bool get alwaysNeedsCompositing => handles != null;
  List<_RowLayout> _rows = [];
  ScrollPosition? position;
  _ViewportRows? _heights;
  int _firstRow = 0;
  bool _prefetch = false, _scheduled = false, _windowDirty = true;
  static const _lineMargin = 100;

  /// Inclusive Markdown line bounds of resident painters, for diagnostics.
  (int, int)? get laidOutLines {
    if (_rows.isEmpty || _rows.first.row == null) return null;
    final last = _rows.last.row!;
    return (_rows.first.row!.firstLine, last.firstLine + last.lineCount - 1);
  }

  void _schedulePrefetch() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached || _heights == null) return;
      _prefetch = _windowDirty = true;
      markNeedsLayout();
    });
  }

  final _overflows = <(bool, int), _HorizontalOverflow>{};
  _HorizontalOverflow? _dragBar;
  double _grab = 0;

  bool beginHorizontalScroll(Offset point) {
    for (final bar in _overflows.values) {
      if (!bar.track.contains(point)) continue;
      _dragBar = bar;
      _grab = bar.thumb.contains(point)
          ? point.dx - bar.thumb.left
          : bar.thumb.width / 2;
      dragHorizontalScroll(point);
      return true;
    }
    return false;
  }

  void dragHorizontalScroll(Offset point) {
    final bar = _dragBar;
    if (bar == null) return;
    bar.scrollTo(
      (point.dx - bar.track.left - _grab) *
          bar.maximum /
          (bar.track.width - bar.thumb.width),
    );
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  void endHorizontalScroll() => _dragBar = null;

  // Keep one layout per mode. A temporary Source excursion must not discard
  // every shaped live paragraph. Both lists remain bounded by admission/page
  // limits, and every reused row is checked against the current presentation.
  List<_RowLayout> _otherRows = [];
  bool _sourceLayout = false;
  // List marker painters from the last paint. Their style and text scale only
  // change through _clearRows, which disposes them.
  Map<String, TextPainter> _markers = {};
  late FlarkEditorSnapshot _snapshot;
  int _revision = 0;
  double? _layoutWidth;
  Object? _layoutContent;
  double get _visibleHeight =>
      viewportHeight > 0 ? viewportHeight : size.height;

  double get _padding => metric(FlarkMetric.documentPadding);
  double get _contentTop => _leadingParagraph?.bottom ?? _padding;
  static const _caretPrototype = Rect.fromLTWH(0, 0, 1.5, 22);

  void update(
    FlarkSurfaceController next,
    FlarkThemeData nextTheme,
    TextScaler nextScaler,
    bool focus,
    bool readonly,
    double height,
    double scroll,
    ValueChanged<FlarkPaintObservation>? observer,
    double Function(Rect, double, double)? reveal, {
    bool preserveReadingViewport = false,
    ValueListenable<FlarkSearchHighlights>? searchHighlights,
    Color? searchHighlightColor,
    Color? activeSearchHighlightColor,
    int? searchPageOffset,
    ScrollPosition? position,
    VoidCallback? onFocus,
    bool selectable = false,
    VoidCallback? onCopy,
    Uri? baseUri,
    FlarkImageProvider? imageProvider,
    bool showImagePreviews = true,
    int? editingCodeRow,
    FencePreviewBuilder? fencePreviewBuilder,
    Projection? hostedProjection,
    Map<int, FlarkBlockInset> blockInsets = const {},
    Map<int, List<FlarkInlineBlock>> inlineBlocks = const {},
    Set<int> hiddenBlockSources = const {},
    VoidCallback? onHostBlockPaint,
    String? emptyCodeLanguageLabel,
    (LayerLink, LayerLink)? handles,
  }) {
    // The editor rebuilds for every edit, focus change and toolbar update.
    // Edits already reach this object through its controller listener, so only
    // mark the work that a changed argument requires. Invalidating layout and
    // semantics unconditionally rebuilt the document's semantic text each time.
    // Check before replacing the shaped rows. If the user scrolled away from
    // the caret, text scaling must follow the reading anchor instead.
    final keepVisibleCaret =
        preserveReadingViewport &&
        nextScaler != textScaler &&
        focused &&
        focus &&
        !readOnly &&
        !readonly &&
        identical(next, controller) &&
        this.searchPageOffset == null &&
        searchPageOffset == null &&
        hasSize &&
        visibleRect.overlaps(caretRect);
    this.position = position;
    this.preserveReadingViewport = preserveReadingViewport;
    var layout = false, paint = false, semantics = false;
    _setSearchHighlights(searchHighlights);
    if (this.searchHighlightColor != searchHighlightColor ||
        this.activeSearchHighlightColor != activeSearchHighlightColor) {
      this.searchHighlightColor = searchHighlightColor;
      this.activeSearchHighlightColor = activeSearchHighlightColor;
      paint = true;
    }
    if (this.searchPageOffset != searchPageOffset) {
      this.searchPageOffset = searchPageOffset;
      _needsReveal = false;
      layout = true;
    }
    if (this.onFocus != onFocus) {
      this.onFocus = onFocus;
      semantics = true;
    }
    if (this.selectable != selectable || this.onCopy != onCopy) {
      this.selectable = selectable;
      this.onCopy = onCopy;
      semantics = true;
    }
    if (_images.configure(baseUri, imageProvider)) paint = true;
    if (this.editingCodeRow != editingCodeRow) {
      this.editingCodeRow = editingCodeRow;
      layout = true;
    }
    if (this.fencePreviewBuilder != fencePreviewBuilder) {
      this.fencePreviewBuilder = fencePreviewBuilder;
      _clearRows();
      layout = true;
    }
    this.onHostBlockPaint = onHostBlockPaint;
    final projectionChanged = !identical(
      this.hostedProjection,
      hostedProjection,
    );
    this.hostedProjection = hostedProjection;
    if ((projectionChanged &&
            (blockInsets.isNotEmpty ||
                inlineBlocks.isNotEmpty ||
                hiddenBlockSources.isNotEmpty)) ||
        !mapEquals(this.blockInsets, blockInsets) ||
        this.inlineBlocks.length != inlineBlocks.length ||
        inlineBlocks.entries.any(
          (e) => !listEquals(this.inlineBlocks[e.key], e.value),
        ) ||
        !setEquals(this.hiddenBlockSources, hiddenBlockSources)) {
      this.blockInsets = blockInsets;
      this.inlineBlocks = inlineBlocks;
      this.hiddenBlockSources = hiddenBlockSources;
      _clearRows();
      layout = true;
    }
    if (this.emptyCodeLanguageLabel != emptyCodeLanguageLabel) {
      this.emptyCodeLanguageLabel = emptyCodeLanguageLabel;
      _clearRows();
      layout = true;
    }
    if (this.showImagePreviews != showImagePreviews) {
      this.showImagePreviews = showImagePreviews;
      _clearRows();
      layout = true;
    }
    if (this.handles != handles) {
      this.handles = handles;
      markNeedsCompositingBitsUpdate();
      paint = true;
    }
    if (next != controller) {
      controller.removeListener(_changed);
      _described = null;
      _needsReveal = true;
      _images.clear();
      controller = next;
      controller.addListener(_changed);
      _clearRows();
      layout = semantics = true;
    }
    if (nextTheme != theme || nextScaler != textScaler) {
      final geometryChanged =
          nextScaler != textScaler ||
          !mapEquals(nextTheme.metrics, theme.metrics) ||
          {...theme.styles.keys, ...nextTheme.styles.keys}.any(
            (role) =>
                (theme.styles[role] ?? const TextStyle()).compareTo(
                  nextTheme.styles[role] ?? const TextStyle(),
                ) ==
                RenderComparison.layout,
          );
      theme = nextTheme;
      textScaler = nextScaler;
      _clearRows();
      if (keepVisibleCaret || geometryChanged && !preserveReadingViewport) {
        _needsReveal = true;
      }
      layout = true;
    }
    if (!preserveReadingViewport &&
        ((!focused && focus) || viewportHeight != height)) {
      _needsReveal = true;
    }
    if (focused != focus || readOnly != readonly || viewportHeight != height) {
      layout = semantics = true;
    }
    focused = focus;
    readOnly = readonly;
    viewportHeight = height;
    if (onPaint != observer) {
      onPaint = observer;
      paint = true;
    }
    revealDuringLayout = reveal;
    if (layout) {
      scrollOffset = scroll;
      markNeedsLayout();
    } else {
      scrolled(scroll);
      if (paint) markNeedsPaint();
    }
    if (semantics) markNeedsSemanticsUpdate();
  }

  /// Scrolling never changes the editing snapshot or input connection.
  void scrolled(double offset) {
    if (offset == scrollOffset) return;
    scrollOffset = offset;
    if (_heights != null) {
      markNeedsLayout();
    } else if (preserveReadingViewport &&
        _layoutWidth != null &&
        !_windowDirty &&
        _snapshot is FlarkSourceSnapshot &&
        identical(_snapshot, controller.editor.snapshot)) {
      // Raw source lays out the whole bounded page, so scrolling repaints
      // without laying out again. Capture from the existing shaped rows.
      _rememberReadingAnchor();
    }
    markNeedsPaint();
  }

  void _changed() {
    _needsReveal = true;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  /// The snapshot the semantics last described. Flutter's web engine moves
  /// DOM focus to a focused text field's semantics element whenever that
  /// node changes, and a browser ends its composition when the input element
  /// loses focus. With accessibility on, every composed update was committed
  /// and the next one appended ("nににほ日本" for 日本). While the platform
  /// composes on the web, the semantics keep describing the document as it
  /// was before, so that the node does not change until the composition ends.
  FlarkEditorSnapshot? _described;

  bool get _composingOnWeb => kIsWeb && controller.composing;

  void _clearRows() {
    _heights = null;
    _firstRow = 0;
    _prefetch = false;
    _layoutContent = null;
    _overflows.clear();
    _dragBar = null;
    for (final row in [..._rows, ..._otherRows]) {
      row.dispose();
    }
    for (final painter in _markers.values) {
      painter.dispose();
    }
    _rows = [];
    _otherRows = [];
    _markers = {};
  }

  @override
  void reassemble() {
    _clearRows();
    super.reassemble();
  }

  @override
  void systemFontsDidChange() {
    super.systemFontsDidChange();
    _clearRows();
    _needsReveal = true;
    markNeedsSemanticsUpdate();
  }

  @override
  void dispose() {
    _setSearchHighlights(null);
    controller.removeListener(_changed);
    _clearRows();
    _images.clear();
    super.dispose();
  }

  static bool _quoted(ProjectedRow row) =>
      row.shells.any((s) => s.kind == ShellKind.blockQuote);

  TextStyle _rowStyle(ProjectedRow? row) {
    var s = style;
    if (row != null && _quoted(row)) {
      s = s.merge(theme.styles[FlarkTextRole.quote]);
    }
    if (row?.kind == RowKind.heading) {
      s = s
          .copyWith(
            fontSize: style.fontSize! * (1.75 - (row!.headingLevel - 1) * .12),
            fontWeight: FontWeight.w700,
            height: 1.35,
          )
          .merge(
            theme.styles[FlarkTextRole.values[FlarkTextRole.heading1.index +
                row.headingLevel -
                1]],
          );
    }
    if (row?.kind == RowKind.codeBlock || controller.editor.sourceMode) {
      s = s
          .copyWith(fontSize: style.fontSize! * .9)
          .merge(theme.styles[FlarkTextRole.codeBlock]);
    }
    if (row?.header == true) {
      s = s.merge(theme.styles[FlarkTextRole.tableHeader]);
    }
    return s;
  }

  TextStyle _inlineStyle(TextStyle base, int bits) {
    var result = base;
    for (final (bit, role) in const [
      (Style.strong, FlarkTextRole.strong),
      (Style.emphasis, FlarkTextRole.emphasis),
      (Style.code, FlarkTextRole.inlineCode),
      (Style.strikethrough, FlarkTextRole.strikethrough),
      (Style.link, FlarkTextRole.link),
    ]) {
      if (bits & bit == 0) continue;
      final addition = theme.styles[role];
      final decorations = [
        if (result.decoration != null) result.decoration!,
        if (addition?.decoration != null) addition!.decoration!,
      ];
      result = result.merge(addition);
      if (decorations.isNotEmpty) {
        result = result.copyWith(
          decoration: TextDecoration.combine(decorations),
        );
      }
    }
    if (bits & Style.code != 0 && theme.inlineCodeDecoration != null) {
      result = result.copyWith(backgroundColor: const Color(0x00000000));
    }
    return result;
  }

  void _paintInlineCode(Canvas canvas, _RowLayout layout, Offset offset) {
    final decoration = theme.inlineCodeDecoration;
    final row = layout.row;
    if (decoration == null || row == null || row.kind == RowKind.codeBlock) {
      return;
    }
    final painter = decoration.createBoxPainter();
    void paintRange(int start, int end) {
      for (final box in layout.boxes(start, end)) {
        final rect = box
            .toRect()
            .inflate(_inlineCodeInset)
            .shift(offset + layout.origin);
        painter.paint(
          canvas,
          rect.topLeft,
          ImageConfiguration(size: rect.size, textDirection: TextDirection.ltr),
        );
      }
    }

    int? start;
    var end = 0;
    for (final segment in row.segments) {
      if (segment.styles & Style.code != 0) {
        start ??= segment.displayStart;
        end = segment.displayEnd;
      } else if (start != null) {
        paintRange(start, end);
        start = null;
      }
    }
    if (start != null) paintRange(start, end);
    painter.dispose();
  }

  Color? _codeColor(String? kind) => switch (codeSyntaxRole(kind)) {
    // The scope-to-role table is shared with every other host; only the
    // colours are this one's.
    CodeSyntaxRole.keyword => theme.syntaxColors[FlarkSyntaxRole.keyword],
    CodeSyntaxRole.string => theme.syntaxColors[FlarkSyntaxRole.string],
    CodeSyntaxRole.number => theme.syntaxColors[FlarkSyntaxRole.number],
    CodeSyntaxRole.comment => theme.syntaxColors[FlarkSyntaxRole.comment],
    CodeSyntaxRole.function => theme.syntaxColors[FlarkSyntaxRole.function],
    CodeSyntaxRole.variable => theme.syntaxColors[FlarkSyntaxRole.variable],
    null => null,
  };

  /// Whether a layout shaped for [before] can paint [after]: the text, its
  /// segment styles and every input of [_rowStyle] and the text's alignment
  /// are the same. Source rows (null) are compared by their text alone.
  static bool _samePresentation(ProjectedRow? before, ProjectedRow? after) =>
      before == null || after == null
      ? before == after
      : before.samePresentation(after);

  FlarkEditorSnapshot? _restoringFocus;

  /// A replacement view may regain focus a frame after restoring a reading
  /// position. Do not scroll to its offscreen caret unless input has changed.
  void keepViewportOnFocus() {
    _restoringFocus = controller.editor.snapshot;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final widthChanged = _layoutWidth != constraints.maxWidth;
    if (widthChanged && !preserveReadingViewport) _needsReveal = true;
    if (identical(_restoringFocus, controller.editor.snapshot)) {
      _needsReveal = false;
    }
    _restoringFocus = null;
    final previous = _readingAnchor;
    final anchor =
        preserveReadingViewport &&
            !_needsReveal &&
            previous != null &&
            identical(previous.snapshot, controller.editor.snapshot) &&
            previous.pixels == scrollOffset
        ? previous
        : null;
    _windowDirty = true;
    _prepareRows(duringLayout: true, readingSource: anchor?.source);
    final viewport = position;
    if (anchor != null && viewport != null) {
      // Keep the same source line through both viewport layout and deferred
      // measurement of neighbouring Markdown rows. A pixel correction can
      // change which row is near the top; it is not a new reading position.
      void alignReadingLine() {
        final maximum = math.max(0.0, _contentHeight - viewportHeight);
        final target = (_laidOutCaretRectAt(anchor.source).top - anchor.y)
            .clamp(0.0, maximum);
        final delta = target - viewport.pixels;
        if (delta.abs() > .01) viewport.correctBy(delta);
        scrollOffset = viewport.pixels;
      }

      alignReadingLine();
      if (_heights != null) {
        // Include the viewport below a line deep inside a wrapped paragraph.
        // The second pass can also measure rows above the anchor, so align
        // again from its shaped line, not from the estimated top row.
        _windowDirty = true;
        _prepareRows();
        alignReadingLine();
      }
    }
    size = constraints.constrain(
      Size(constraints.maxWidth, math.max(viewportHeight, _contentHeight)),
    );
    if (_needsReveal && focused && !readOnly && revealDuringLayout != null) {
      final selection = _snapshot.selection;
      final row =
          _rows[_display(selection.extent, tableCell: selection.tableCell).$1];
      final bar = row.overflow;
      if (bar != null && _dragBar == null) {
        final caret = caretRect;
        if (caret.left < bar.track.left + 4) {
          bar.scrollTo(bar.offset + caret.left - bar.track.left - 4);
        } else if (caret.right > bar.track.right - 4) {
          bar.scrollTo(bar.offset + caret.right - bar.track.right + 4);
        }
      }
      scrollOffset = revealDuringLayout!(
        caretRect,
        _contentHeight,
        viewportHeight,
      );
      _needsReveal = false;
    }
    if (preserveReadingViewport) {
      // A deferred caret reveal must not fire when a layout control returns
      // focus to the editor. Explicit editing still invalidates via _changed.
      _needsReveal = false;
      if (anchor == null) {
        _rememberReadingAnchor();
      } else {
        _readingAnchor = (
          snapshot: anchor.snapshot,
          source: anchor.source,
          y: anchor.y,
          pixels: scrollOffset,
        );
      }
    }
  }

  void _rememberReadingAnchor() {
    if (scrollOffset <= 0 || _rows.isEmpty) {
      _readingAnchor = null;
      return;
    }
    // Raw source may be one wrapped line for the entire page. Use the
    // topmost visual line so reflow does not discard visible tokens above it.
    final inset = _snapshot is FlarkSourceSnapshot ? 1.0 : 24.0;
    final offset = _hitAt(Offset(_padding, scrollOffset + inset)).source;
    _readingAnchor = (
      snapshot: _snapshot,
      source: offset,
      y: _laidOutCaretRectAt(offset).top - scrollOffset,
      pixels: scrollOffset,
    );
  }

  static const _inlineCodeInset = 2.0;
  // Leave visual breathing room on both sides, including font rounding at
  // the following line's caret. The host itself keeps its requested height.
  static const _inlineBlockMargin = 2.0;

  List<InlineSpan> _inlineSpans(
    ProjectedRow row,
    TextStyle base,
    List<int> gaps,
    Map<TextStyle, (double, double)> widths,
    List<FlarkInlineBlock> hosts,
    List<FlarkInlineBlock> emitted, [
    Set<int> breaks = const {},
  ]) {
    final spans = <InlineSpan>[];
    var host = 0;
    void appendHost(int at) {
      // The existing Markdown newline has already put us on a new line.
      // Reserve that line for the card, then start the next original line.
      gaps.addAll([at, at]);
      spans.add(
        const WidgetSpan(
          child: SizedBox(),
          alignment: ui.PlaceholderAlignment.top,
        ),
      );
      spans.add(TextSpan(text: '\n', style: base));
      emitted.add(hosts[host++]);
    }

    bool? previousCode;
    for (final segment in row.segments) {
      final start = segment.displayStart;
      if (start == segment.displayEnd) continue;
      final code = segment.styles & Style.code != 0;
      while (host < hosts.length && hosts[host].after == start) {
        appendHost(start);
      }
      if (breaks.contains(start)) {
        gaps.add(start);
        spans.add(_InlineCodeGap(base, wrap: true));
      } else if (theme.inlineCodeDecoration != null &&
          previousCode != null &&
          previousCode != code) {
        final (letter, space) = widths.putIfAbsent(base, () {
          final sample = TextPainter(
            text: TextSpan(text: 'n n', style: base),
            textDirection: TextDirection.ltr,
            textScaler: textScaler,
          )..layout();
          final n = sample
              .getOffsetForCaret(const TextPosition(offset: 1), Rect.zero)
              .dx;
          final ns = sample
              .getOffsetForCaret(const TextPosition(offset: 2), Rect.zero)
              .dx;
          sample.dispose();
          return (n, ns - n);
        });
        var spaces = 0;
        for (
          var i = code ? start - 1 : start;
          i >= 0 && i < row.text.length && row.text.codeUnitAt(i) == 32;
          i += code ? -1 : 1
        ) {
          spaces++;
        }
        final width = letter + _inlineCodeInset - spaces * space;
        if (width > 0) {
          gaps.add(start);
          spans.add(
            _InlineCodeGap(
              base.copyWith(
                // Include this spacer's advance in shaping and line breaking.
                // With wordSpacing, a wrapped line can clip its last glyph.
                letterSpacing: (base.letterSpacing ?? 0) + (width - space),
              ),
            ),
          );
        }
      }
      final segmentStyle = _inlineStyle(base, segment.styles);
      var cursor = start;
      while (host < hosts.length && hosts[host].after < segment.displayEnd) {
        final next = hosts[host].after;
        if (next < cursor) {
          // Only a display coordinate the painter actually reaches can
          // produce a placeholder and a matching dimensions entry.
          host++;
          continue;
        }
        if (next > cursor) {
          spans.add(
            TextSpan(
              text: row.text.substring(cursor, next),
              style: segmentStyle,
            ),
          );
        }
        appendHost(next);
        cursor = next;
      }
      if (cursor < segment.displayEnd) {
        spans.add(
          TextSpan(
            text: row.text.substring(cursor, segment.displayEnd),
            style: segmentStyle,
          ),
        );
      }
      previousCode = code;
    }
    return spans;
  }

  void _setInlineBlockDimensions(
    TextPainter painter,
    List<FlarkInlineBlock> hosts,
    double width,
  ) {
    painter.setPlaceholderDimensions([
      for (final host in hosts)
        PlaceholderDimensions(
          size: Size(width, host.height + 2 * _inlineBlockMargin),
          alignment: ui.PlaceholderAlignment.top,
        ),
    ]);
  }

  List<TextSpan> _codeSpans(
    String text,
    String info,
    TextStyle base,
    _CodeTabs? tabs,
  ) {
    final tokens =
        controller.editor.codeEditing?.highlight(text, info).tokens ??
        [CodeToken(0, text.length, null)];
    final painted = tabs?.text ?? text;
    return [
      for (final token in tokens)
        TextSpan(
          text: painted.substring(
            tabs?.offsets[token.start] ?? token.start,
            tabs?.offsets[token.end] ?? token.end,
          ),
          style: base.copyWith(color: _codeColor(token.kind)),
        ),
    ];
  }

  bool _isClosedBoundaryFence(ProjectedRow? row) =>
      !readOnly &&
      controller is FlarkController &&
      row != null &&
      row.fenced &&
      (_snapshot as FlarkLiveSnapshot).document.model.blockFlags(row.block) &
              BlockFlag.closed !=
          0;

  // Input can arrive several times before Flutter lays out the next frame.
  // Geometry must use the current source and selection, including in that burst.
  void _prepareRows({bool duringLayout = false, int? readingSource}) {
    _snapshot = controller.editor.snapshot;
    _revision = controller.editor.revision;
    final sourceMode = _snapshot is FlarkSourceSnapshot;
    if (sourceMode != _sourceLayout) {
      final previousRows = _rows;
      _rows = _otherRows;
      _otherRows = previousRows;
      _sourceLayout = sourceMode;
      _layoutContent = null;
    }
    final window = _snapshot is FlarkSourceSnapshot
        ? SourceWindow.at(
            _snapshot.source,
            searchPageOffset ?? _snapshot.selection.extent,
          )
        : null;
    final hostLayoutCurrent =
        hostedProjection == null ||
        (_snapshot is FlarkLiveSnapshot &&
            identical(
              (_snapshot as FlarkLiveSnapshot).projection,
              hostedProjection,
            ));
    final afterRows = hostLayoutCurrent
        ? blockInsets
        : const <int, FlarkBlockInset>{};
    final lineHosts = hostLayoutCurrent
        ? inlineBlocks
        : const <int, List<FlarkInlineBlock>>{};
    final hiddenSources = hostLayoutCurrent
        ? hiddenBlockSources
        : const <int>{};
    final activePreviewRow =
        !sourceMode &&
            (fencePreviewBuilder != null || hiddenSources.isNotEmpty) &&
            focused &&
            !readOnly &&
            _fenceBoundaryBefore == null
        ? (_snapshot as FlarkLiveSnapshot).document.caretRow.index
        : editingCodeRow ?? -1;
    final content = _snapshot is FlarkLiveSnapshot
        ? ((_snapshot as FlarkLiveSnapshot).projection, activePreviewRow)
        : (_snapshot.source, window!.start, window.end);
    final sameWidth = constraints.maxWidth == _layoutWidth;
    final sameContent =
        content == _layoutContent && sameWidth && _rows.isNotEmpty;
    if (sameContent && !_windowDirty) {
      return;
    }
    _windowDirty = false;
    final all = _snapshot is FlarkLiveSnapshot
        ? (_snapshot as FlarkLiveSnapshot).projection.rows
        : null;
    final paragraphHeight =
        textScaler.scale(style.fontSize!) * (style.height ?? 1.4);
    final hadLeadingParagraph = _leadingParagraph != null;
    _leadingParagraph =
        _isClosedBoundaryFence(all?.firstOrNull) &&
            !controller.text.startsWith('\n')
        ? Rect.fromLTWH(_padding, _padding, 1.5, paragraphHeight)
        : null;
    final oldFirst = _firstRow;
    final oldHeights = _heights;
    var start = 0, end = all?.length ?? 0, anchor = 0;
    var anchorTop = 0.0;
    if (all != null &&
        all.isNotEmpty &&
        viewportHeight.isFinite &&
        viewportHeight > 0) {
      if (!sameWidth || !identical(oldHeights?.rows, all)) {
        final line = textScaler.scale(style.fontSize!) * (style.height ?? 1.4);
        _heights = _ViewportRows(
          all,
          line + metric(FlarkMetric.rowSpacing),
          sameWidth ? oldHeights : null,
          {
            for (final entry in afterRows.entries)
              entry.key: entry.value.height,
            for (final entry in lineHosts.entries)
              entry.key: entry.value.fold<double>(
                afterRows[entry.key]?.height ?? 0,
                (sum, block) => sum + block.height,
              ),
          },
        );
      }
      final heights = _heights!;
      final readingRow = readingSource == null
          ? null
          : (_snapshot as FlarkLiveSnapshot).projection
                .displayForSource(readingSource)
                ?.row;
      final y = readingRow == null
          ? math.max(0.0, scrollOffset - _contentTop)
          : heights.top(readingRow);
      anchor = readingRow ?? heights.at(y);
      anchorTop = heights.top(anchor);
      var first = anchor, last = heights.at(y + viewportHeight);
      if (_needsReveal && focused && !readOnly && revealDuringLayout != null) {
        final selection = _snapshot.selection;
        final target = (_snapshot as FlarkLiveSnapshot).projection
            .displayForSource(selection.extent, tableCell: selection.tableCell)!
            .row;
        if (target < first || target > last) {
          first = heights.at(
            math.max(0.0, heights.top(target) - viewportHeight),
          );
          last = heights.at(heights.top(target) + viewportHeight);
        }
      }
      // A jump has no reusable neighbourhood. Paint it before warming the
      // adjacent source lines on the next frame.
      if (oldHeights == null ||
          !sameWidth ||
          last < oldFirst ||
          first >= oldFirst + _rows.length) {
        _prefetch = false;
      }
      (start, end) = heights.range(first, last, _prefetch ? _lineMargin : 0);
      if (!_prefetch && (start > 0 || end < all.length)) _schedulePrefetch();
    } else {
      _heights = null;
    }
    if (sameContent &&
        hadLeadingParagraph == (_leadingParagraph != null) &&
        start == oldFirst &&
        (all == null || end - start == _rows.length))
      return;
    _firstRow = start;
    _layoutContent = content;
    _layoutWidth = constraints.maxWidth;
    final available = math.max(40.0, constraints.maxWidth - 2 * _padding);
    final old = _rows;
    final next = <_RowLayout>[];
    final sourceLines = _snapshot is FlarkSourceSnapshot
        ? _snapshot.source.substring(window!.start, window.end).split('\n')
        : null;
    final projected = all?.sublist(start, end);
    final imageRows = <int, List<InlineResource>>{};
    if (showImagePreviews && _snapshot is FlarkLiveSnapshot) {
      final doc = (_snapshot as FlarkLiveSnapshot).document;
      for (final resource in doc.images) {
        if (resource.isImage) {
          (imageRows[doc.displayOf(resource.contentStart).row - start] ??= [])
              .add(resource);
        }
      }
    }
    final count = projected?.length ?? sourceLines!.length;
    String textAt(int i) =>
        projected?[i].text ?? sourceLines![i].replaceAll('\r', '');
    // Projected rows exist only in a live snapshot.
    String codeInfoOf(ProjectedRow? row) => row == null
        ? ''
        : (_snapshot as FlarkLiveSnapshot).document.codeInfo(row) ?? '';
    // A code row's colors follow from its text and info string alone.
    bool reusable(int previous, int i) {
      final layout = old[previous], row = projected?[i];
      return layout.text == textAt(i) &&
          layout.codeInfo == codeInfoOf(row) &&
          listEquals(layout.hosts, lineHosts[row?.sourceStart] ?? const []) &&
          _samePresentation(layout.row, row);
    }

    // An edit replaces one contiguous run of rows; the rest only move. Match
    // unchanged rows from both ends so a row inserted or removed near the top
    // does not misalign, and reshape, every layout after it.
    var head = 0, tail = 0;
    final sameRows = all != null && identical(oldHeights, _heights);
    while (!sameRows &&
        head < count &&
        head < old.length &&
        reusable(head, head)) {
      head++;
    }
    while (!sameRows &&
        tail < count - head &&
        tail < old.length - head &&
        reusable(old.length - 1 - tail, count - 1 - tail)) {
      tail++;
    }
    int previousIndex(int i) {
      if (sameRows) {
        final prior = i + start - oldFirst;
        return prior >= 0 && prior < old.length ? prior : -1;
      }
      return i < head
          ? i
          : i >= count - tail
          ? i - count + old.length
          : i < old.length - tail && reusable(i, i)
          ? i
          : -1;
    }

    final kept = List<bool>.filled(old.length, false);
    final inlineWidths = <TextStyle, (double, double)>{};

    final previousOffsets = _overflows.map(
      (key, bar) => MapEntry(key, bar.offset),
    );
    _overflows.clear();
    _dragBar = null;
    final minimums = <int, double>{};
    final measured = <(TextStyle, String), double>{};
    final tableMinimums = <int, Map<int, double>>{};
    if (projected != null && theme.inlineCodeDecoration != null) {
      for (final row in projected) {
        if (row.kind == RowKind.codeBlock) continue;
        final local = row.index - start;
        final previous = previousIndex(local);
        if (previous >= 0) {
          final cached = old[previous].minimumCodeWidth;
          if (cached > 0) minimums[local] = cached;
        } else {
          for (final segment in row.segments) {
            if (segment.styles & Style.code == 0) continue;
            final style = _inlineStyle(_rowStyle(row), segment.styles);
            final code = row.text.substring(
              segment.displayStart,
              segment.displayEnd,
            );
            final width = measured.putIfAbsent((style, code), () {
              final sample = TextPainter(
                text: TextSpan(text: code, style: style),
                textDirection: TextDirection.ltr,
                textScaler: textScaler,
              )..layout();
              final width =
                  sample.maxIntrinsicWidth.ceilToDouble() +
                  2 * _inlineCodeInset;
              sample.dispose();
              return width;
            });
            minimums[local] = math.max(minimums[local] ?? 0.0, width);
          }
        }
        if (row.kind == RowKind.tableCell && minimums.containsKey(local)) {
          final widths = tableMinimums[row.tableBlock] ??= <int, double>{};
          widths[row.column] = math.max(
            widths[row.column] ?? 0.0,
            minimums[local]!,
          );
        }
      }
    }
    var firstCell = 0;
    final tables = <int, _ColumnLayout>{};
    var sourceOffset = window?.start ?? 0,
        y = _contentTop + (_heights?.top(start) ?? 0);
    var tableRow = -1, tableTop = 0.0, tableHeight = 0.0;
    for (var i = 0; i < count; i++) {
      final row = projected?[i];
      final hosts = lineHosts[row?.sourceStart] ?? const <FlarkInlineBlock>[];

      final shells =
          row?.shells
              .where(
                (s) =>
                    s.kind == ShellKind.item || s.kind == ShellKind.blockQuote,
              )
              .toList() ??
          <Shell>[];
      double inset(Shell shell) => metric(
        shell.kind == ShellKind.blockQuote
            ? FlarkMetric.quoteIndent
            : FlarkMetric.listIndent,
      );
      final requested = shells.fold(0.0, (sum, shell) => sum + inset(shell));
      final scale = requested == 0
          ? 1.0
          : math.min(1.0, math.max(0.0, available - 40) / requested);
      final containers = <({Shell shell, double left, double width})>[];
      var contentLeft = _padding;
      for (final shell in shells) {
        final width = inset(shell) * scale;
        containers.add((shell: shell, left: contentLeft, width: width));
        contentLeft += width;
      }
      final tablePadding = math.min(
        metric(FlarkMetric.tablePadding),
        available / 4,
      );
      final codePadding = row?.kind == RowKind.codeBlock
          ? math.min(metric(FlarkMetric.codePadding), available / 4)
          : 0.0;
      var x = contentLeft;
      var width = math.max(24.0, available - (contentLeft - _padding));
      final viewportWidth = width;
      var contentWidth = math.max(width, minimums[i] ?? 0.0);
      width = contentWidth;
      if (row?.kind == RowKind.tableCell) {
        final model = (_snapshot as FlarkLiveSnapshot).document.model;
        final columns = model.blockAttr(row!.tableBlock);
        final table = tables.putIfAbsent(row.tableBlock, () {
          firstCell = i;
          return _ColumnLayout(
            columns,
            viewportWidth,
            tablePadding,
            tableMinimums[row.tableBlock],
          );
        });
        width = table.widths[row.column];
        contentWidth = table.total;
        x = contentLeft + table.lefts[row.column] + tablePadding;
        if (tableRow != row.tableRowBlock) {
          y += tableHeight;
          tableTop = y;
          tableHeight = 0;
          tableRow = row.tableRowBlock;
        }
      } else if (tableRow != -1) {
        y += tableHeight;
        tableHeight = 0;
        tableRow = -1;
      }
      x += codePadding;
      width = math.max(24.0, width - 2 * codePadding);
      final previous = previousIndex(i);
      _RowLayout layout;
      final hasCode = minimums.containsKey(i);
      if (previous >= 0 && (!hasCode || old[previous].width == width)) {
        kept[previous] = true;
        layout = old[previous];
        layout.row = row;
        layout.sourceStart = row?.sourceStart ?? sourceOffset;
        if (layout.width != width) {
          if (layout.hosts.isNotEmpty) {
            _setInlineBlockDimensions(layout.painter, layout.hosts, width);
          }
          // TextPainter can reflow its existing paragraph at a new width;
          // rebuilding all spans and shaping again makes a resize expensive.
          layout.painter.layout(maxWidth: width);
          layout.languageLabel?.layout(maxWidth: width);
          layout.width = width;
        }
      } else {
        final text = textAt(i), codeInfo = codeInfoOf(row);
        final base = _rowStyle(row);
        final bits = row?.segments.map((s) => s.styles).toList() ?? [0];
        final gaps = <int>[];
        final emitted = <FlarkInlineBlock>[];
        final tabs = row?.kind == RowKind.codeBlock && text.contains('\t')
            ? _CodeTabs(text)
            : null;
        final span = TextSpan(
          style: base,
          children: row?.kind == RowKind.codeBlock
              ? _codeSpans(text, codeInfo, base, tabs)
              : row == null
              ? [TextSpan(text: text)]
              : _inlineSpans(row, base, gaps, inlineWidths, hosts, emitted),
        );
        shapedRows++;
        final painter = TextPainter(
          text: span,
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          textAlign: row?.alignment == 2
              ? TextAlign.center
              : row?.alignment == 3
              ? TextAlign.right
              : TextAlign.left,
        );

        if (emitted.isNotEmpty)
          _setInlineBlockDimensions(painter, emitted, width);
        painter.layout(maxWidth: width);
        layout = _RowLayout(
          row,
          row?.sourceStart ?? sourceOffset,
          text,
          bits,
          gaps,
          emitted,
          tabs,
          painter,
          width,
          codeInfo,
          base,
        );
        if (hasCode && row != null) {
          // Insert line breaks only into the paint projection. The spacer
          // mapping keeps selection, hits and Markdown offsets unchanged.
          final breaks = <int>{};
          while (true) {
            final previousCount = breaks.length;
            for (final segment in row.segments) {
              if (segment.styles & Style.code == 0 ||
                  segment.displayStart == 0 ||
                  breaks.contains(segment.displayStart))
                continue;
              final boxes = layout.boxes(
                segment.displayStart,
                segment.displayEnd,
              );
              if (boxes.length > 1 &&
                  (boxes.first.top - boxes.last.top).abs() > 1) {
                breaks.add(segment.displayStart);
              }
            }
            if (breaks.length == previousCount) break;
            gaps.clear();
            emitted.clear();
            painter.text = TextSpan(
              style: base,
              children: _inlineSpans(
                row,
                base,
                gaps,
                inlineWidths,
                hosts,
                emitted,
                breaks,
              ),
            );
            if (emitted.isNotEmpty)
              _setInlineBlockDimensions(painter, emitted, width);
            painter.layout(maxWidth: width);
          }
        }
        final language = codeInfoLanguage(codeInfo);
        if (row?.fenced == true) {
          layout.preview = fencePreviewBuilder?.call(
            language.toLowerCase(),
            text,
          );
        }
        if (row?.fenced == true &&
            (language.isNotEmpty || emptyCodeLanguageLabel != null)) {
          layout.languageLabel = TextPainter(
            text: TextSpan(
              text: language.isEmpty ? emptyCodeLanguageLabel : language,
              style: base.copyWith(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            textDirection: TextDirection.ltr,
            textScaler: textScaler,
            maxLines: 1,
            ellipsis: '…',
          )..layout(maxWidth: width);
        }
      }
      final base = layout.base;
      final labelHeight = layout.languageLabel == null
          ? 0.0
          : math.max(24.0, layout.languageLabel!.height);
      final height = math.max(
        textScaler.scale(base.fontSize!) * (base.height ?? 1.4),
        layout.painter.height,
      );
      final top = row?.kind == RowKind.tableCell ? tableTop : y;
      final images = imageRows[i] ?? const <InlineResource>[];
      // Stable slots keep async decoding out of caret/layout transactions.
      layout.images = [
        for (var n = 0; n < images.length; n++)
          (
            resource: images[n],
            rect: Rect.fromLTWH(
              x,
              top +
                  height +
                  2 * codePadding +
                  metric(FlarkMetric.imageSpacing) +
                  n *
                      (metric(FlarkMetric.imageHeight) +
                          metric(FlarkMetric.imageSpacing)),
              math.min(width, metric(FlarkMetric.imageMaxWidth)),
              metric(FlarkMetric.imageHeight),
            ),
          ),
      ];
      final spacing = metric(
        row?.kind == RowKind.heading
            ? FlarkMetric.headingSpacing
            : FlarkMetric.rowSpacing,
      );
      final preview = layout.preview;
      layout.showSource = preview == null || i + start == activePreviewRow;
      layout.hostSourceHidden =
          hiddenSources.contains(row?.sourceStart) &&
          i + start != activePreviewRow;
      final sourceHeight = layout.showSource && !layout.hostSourceHidden
          ? labelHeight + height
          : 0.0;
      final scaleToFit = preview == null
          ? 0.0
          : math.min(1.0, width / preview.size.width);
      final previewHeight = preview == null
          ? 0.0
          : preview.size.height * scaleToFit;
      layout.previewRect = preview == null
          ? Rect.zero
          : Rect.fromLTWH(
              x + (width - preview.size.width * scaleToFit) / 2,
              top +
                  math.min(metric(FlarkMetric.rowInset), spacing / 2) +
                  (layout.showSource ? 2 : 1) * codePadding +
                  sourceHeight,
              preview.size.width * scaleToFit,
              previewHeight,
            );
      final textAndDecorationHeight =
          sourceHeight +
          previewHeight +
          spacing +
          2 * codePadding +
          images.length *
              (metric(FlarkMetric.imageHeight) +
                  metric(FlarkMetric.imageSpacing));

      final tailBlock = row == null ? null : afterRows[row.sourceStart];
      final extra = tailBlock?.height;
      layout.hostBlockSource = tailBlock?.source;
      layout.hostBlockRect = extra == null
          ? null
          : Rect.fromLTWH(x, top + textAndDecorationHeight, width, extra);
      final totalHeight = textAndDecorationHeight + (extra ?? 0);

      layout.containers = containers;
      layout.origin = Offset(
        x,
        top +
            math.min(metric(FlarkMetric.rowInset), spacing / 2) +
            codePadding +
            labelHeight,
      );
      if (layout.hosts.isNotEmpty) {
        final blocks = layout.hosts;
        final boxes = layout.painter.inlinePlaceholderBoxes!;
        layout.hostLineRects = {
          for (var i = 0; i < boxes.length; i++)
            blocks[i].source: Rect.fromLTWH(
              layout.origin.dx + boxes[i].left,
              layout.origin.dy + boxes[i].top + _inlineBlockMargin,
              boxes[i].right - boxes[i].left,
              blocks[i].height,
            ),
        };
      } else {
        layout.hostLineRects = const {};
      }
      layout.rect = Rect.fromLTWH(
        x - (row?.kind == RowKind.tableCell ? tablePadding : codePadding),
        top,
        width +
            2 * (row?.kind == RowKind.tableCell ? tablePadding : codePadding),
        totalHeight,
      );
      layout.blockRect = row?.kind == RowKind.codeBlock
          ? Rect.fromLTWH(
              layout.rect.left,
              top + math.min(metric(FlarkMetric.rowInset), spacing / 2),
              layout.rect.width,
              labelHeight + height + 2 * codePadding,
            )
          : layout.rect;
      if (row?.kind == RowKind.tableCell) {
        tableHeight = math.max(tableHeight, totalHeight);
      } else {
        y += totalHeight;
      }
      layout.minimumCodeWidth = minimums[i] ?? 0;
      layout.overflow = null;
      next.add(layout);
      final cell = row?.kind == RowKind.tableCell;
      if (contentWidth > viewportWidth + .5 &&
          (!cell ||
              i + 1 == count ||
              projected![i + 1].tableBlock != row!.tableBlock)) {
        final key = (cell, cell ? row!.tableBlock : i + start);
        final bottom = y + tableHeight;
        final bar = _HorizontalOverflow(
          next.sublist(cell ? firstCell : i),
          Rect.fromLTWH(contentLeft, bottom, viewportWidth, 20),
          contentWidth,
        );
        _overflows[key] = bar;
        bar.scrollTo(previousOffsets[key] ?? 0);
        if (cell) {
          tableHeight += bar.track.height;
        } else {
          y += bar.track.height;
        }
      }
      sourceOffset += (sourceLines?[i].length ?? 0) + 1;
    }
    for (var i = 0; i < old.length; i++) {
      if (!kept[i]) old[i].dispose();
    }
    // A table row shares one height across its independently wrapped cells.
    for (var start = 0; start < next.length;) {
      final row = next[start].row;
      if (row?.kind != RowKind.tableCell) {
        start++;
        continue;
      }
      var end = start + 1, height = next[start].rect.height;
      while (end < next.length &&
          next[end].row?.tableRowBlock == row!.tableRowBlock) {
        height = math.max(height, next[end].rect.height);
        end++;
      }
      for (var i = start; i < end; i++) {
        final r = next[i].rect;
        next[i].rect = Rect.fromLTWH(r.left, r.top, r.width, height);
      }
      start = end;
    }
    _rows = next;
    final heights = _heights;
    if (heights != null) {
      for (var i = 0; i < next.length; i++) {
        final top = next[i].rect.top;
        final bottom = i + 1 == next.length
            ? y + tableHeight
            : next[i + 1].rect.top;
        if (bottom > top) heights.measure(start + i, bottom - top);
      }
    }
    _trailingParagraph = null;
    final last = next.lastOrNull;
    if (last != null &&
        end == all?.length &&
        !controller.text.endsWith('\n') &&
        _isClosedBoundaryFence(last.row)) {
      _trailingParagraph = Rect.fromLTWH(
        _padding,
        last.overflow?.track.bottom ?? last.rect.bottom,
        1.5,
        paragraphHeight,
      );
    }
    final bottom = heights == null
        ? y + tableHeight
        : _contentTop + heights.top(heights.rows.length);
    final previousHeight = _contentHeight;
    _contentHeight = (_trailingParagraph?.bottom ?? bottom) + _padding;
    if (duringLayout &&
        readingSource == null &&
        heights != null &&
        position != null &&
        anchor >= start &&
        anchor < end) {
      // Pin a scrollbar dragged to the end even when the newly measured
      // paragraphs wrap. Otherwise preserve the top source row.
      final atEnd =
          sameRows &&
          end == all.length &&
          previousHeight > viewportHeight &&
          scrollOffset + viewportHeight >= previousHeight - .5;
      final delta = atEnd
          ? _contentHeight - previousHeight
          : heights.top(anchor) - anchorTop;
      if (delta.abs() > .01) {
        position!.correctBy(delta);
        scrollOffset = position!.pixels;
      }
    }
  }

  (int, int) _display(int source, {int? tableCell}) {
    if (_snapshot is FlarkLiveSnapshot) {
      final p = (_snapshot as FlarkLiveSnapshot).projection.displayForSource(
        source,
        tableCell: tableCell,
      )!;
      return (p.row - _firstRow, p.offset);
    }
    for (var i = _rows.length - 1; i >= 0; i--) {
      if (source >= _rows[i].sourceStart) {
        return (
          i,
          (source - _rows[i].sourceStart).clamp(0, _rows[i].text.length),
        );
      }
    }
    return (0, 0);
  }

  void revealSearchHorizontally(int start, int end) {
    _prepareRows();
    final (index, first) = _display(start);
    if (index < 0 || index >= _rows.length) return;
    final layout = _rows[index];
    final bar = layout.overflow;
    if (bar == null) return;
    final row = layout.row;
    final last =
        row?.displayForSource(math.min(end, row.sourceEnd)).$1 ??
        (end - layout.sourceStart).clamp(0, layout.text.length);
    final boxes = layout.boxes(first, last);
    final caret = _laidOutCaretRectAt(start);
    var left = caret.left, right = caret.right;
    if (boxes.isNotEmpty) {
      left = boxes.map((box) => box.left).reduce(math.min) + layout.origin.dx;
      right = boxes.map((box) => box.right).reduce(math.max) + layout.origin.dx;
    }
    final track = bar.track;
    final padding = math.min(4.0, track.width / 4);
    final min = track.left + padding, max = track.right - padding;
    final double shift;
    if (right - left > max - min && boxes.isNotEmpty) {
      // A visually oversized match cannot fit. Show its logical beginning,
      // accounting for the first box's direction rather than forcing LTR.
      final firstBox = boxes.first;
      shift = firstBox.direction == TextDirection.rtl
          ? firstBox.right + layout.origin.dx - max
          : firstBox.left + layout.origin.dx - min;
    } else if (left < min) {
      shift = left - min;
    } else if (right > max) {
      shift = right - max;
    } else {
      return;
    }
    bar.scrollTo(bar.offset + shift);
    markNeedsPaint();
  }

  // Geometry-driven editor commands target the editing page, never the
  // transient page borrowed by an off-page search result.
  void returnToEditingPage() {
    if (searchPageOffset == null) return;
    searchPageOffset = null;
    _windowDirty = true;
    markNeedsLayout();
  }

  Rect get caretRect {
    if (_layoutWidth == null) return Rect.zero;
    // Preparing rows catches the snapshot up with unpainted input.
    _prepareRows();
    final boundary = switch (_fenceBoundaryBefore) {
      true => _leadingParagraph,
      false => _trailingParagraph,
      null => null,
    };
    if (boundary != null) return boundary;
    final selection = _snapshot.selection;
    return caretRectAt(selection.extent, tableCell: selection.tableCell);
  }

  /// The visible part of the document, in this surface's coordinates.
  Rect get visibleRect =>
      Rect.fromLTWH(0, scrollOffset, size.width, _visibleHeight);

  /// The line holding a caret at [source]: its row's width at the caret's
  /// height.
  Rect lineRectAt(int source) {
    final caret = caretRectAt(source);
    if (_layoutWidth == null) return caret;
    final index = _display(source).$1;
    if (index < 0 || index >= _rows.length) return caret;
    final row = _rows[index].rect;
    return Rect.fromLTRB(row.left, caret.top, row.right, caret.bottom);
  }

  /// The selection endpoint drawn upstream, and the snapshot it belongs to:
  /// at the end of a soft-wrapped line, where End or a hit past that end put
  /// it, rather than at the start of the next line, which has the same
  /// offset. The kernel keeps no affinity, so every later snapshot is drawn
  /// downstream again unless a placement records it anew.
  ({FlarkEditorSnapshot snapshot, int offset})? _upstream;

  TextAffinity _affinityAt(int source) {
    final upstream = _upstream;
    return upstream != null &&
            identical(upstream.snapshot, _snapshot) &&
            source == upstream.offset
        ? TextAffinity.upstream
        : TextAffinity.downstream;
  }

  /// Records whether [offset], a selection endpoint of the snapshot the last
  /// command produced, is drawn upstream.
  void _placedAt(int offset, {required bool upstream}) {
    final snapshot = controller.editor.snapshot;
    final current = _upstream;
    if (upstream
        ? current != null &&
              identical(current.snapshot, snapshot) &&
              current.offset == offset
        : current == null) {
      return;
    }
    _upstream = upstream ? (snapshot: snapshot, offset: offset) : null;
    // The endpoint may not have moved, only the line it is drawn on.
    markNeedsPaint();
  }

  /// Records whether the selection a placement just produced ends upstream.
  void _placed({required bool upstream}) =>
      _placedAt(controller.editor.selection.extent, upstream: upstream);

  /// Whether [offset] in [row] ends one visual line and starts the next.
  static bool _wrapsAt(_RowLayout row, int offset) {
    if (offset <= 0 || offset >= row.paintOffset(row.text.length)) return false;
    final upstream = row.painter.getOffsetForCaret(
      TextPosition(offset: offset, affinity: TextAffinity.upstream),
      _caretPrototype,
    );
    final downstream = row.painter.getOffsetForCaret(
      TextPosition(offset: offset),
      _caretPrototype,
    );
    return upstream.dy != downstream.dy;
  }

  Rect caretRectAt(int source, {int? tableCell}) {
    if (_layoutWidth == null) return Rect.zero;
    _prepareRows();
    return _laidOutCaretRectAt(source, tableCell: tableCell);
  }

  Rect _laidOutCaretRectAt(int source, {int? tableCell}) {
    // A collapsed preview has no editable source painted at this offset.
    // For ordinary fences EOF may be the real caret of a compact code body.
    if (_trailingParagraph != null &&
        source == controller.text.length &&
        !_rows.last.showSource) {
      return _trailingParagraph!;
    }
    final (index, offset) = _display(source, tableCell: tableCell);
    if (index < 0 || index >= _rows.length) {
      final top = _contentTop + _heights!.top(index + _firstRow);
      return Rect.fromLTWH(
        _padding,
        top,
        1.5,
        textScaler.scale(style.fontSize!),
      );
    }
    final row = _rows[index];
    final position = TextPosition(
      offset: row.caretOffset(offset, source),
      affinity: row.followsHost(offset)
          ? TextAffinity.downstream
          : _affinityAt(source),
    );
    final p = row.painter.getOffsetForCaret(position, _caretPrototype);
    final height = math.max(
      textScaler.scale(style.fontSize!) * 1.4,
      row.painter.getFullHeightForCaret(position, _caretPrototype),
    );
    return Rect.fromLTWH(
      row.origin.dx + p.dx,
      row.origin.dy + p.dy,
      1.5,
      height,
    );
  }

  int sourceAt(Offset position) => hitAt(position).source;

  /// A collapsed diagram owns its row. In an expanded fence the source and
  /// language header keep their normal text-editing gestures.
  ({int row, FencePreview preview})? fencePreviewAt(Offset point) {
    _prepareRows();
    final layout = _rowAt(point);
    final preview = layout.preview;
    if (preview == null || _fenceBoundaryAt(point) != null) return null;
    final bounds = layout.showSource ? layout.previewRect : layout.rect;
    return bounds.contains(point)
        ? (row: layout.row!.index, preview: preview)
        : null;
  }

  ProjectedRow? projectedRowAt(Offset position) {
    _prepareRows();
    if (_fenceBoundaryAt(position) != null) return null;
    final layout = _rowAt(position);
    return layout.rect.contains(position) ? layout.row : null;
  }

  /// Laid-out embedded slots and their clip, in surface logical coordinates.
  Map<int, Rect> get visibleHostBlocks => {
    for (final layout in _rows) ...{
      if (layout.hostBlockRect case final rect? when visibleRect.overlaps(rect))
        layout.hostBlockSource!: rect,
      for (final entry in layout.hostLineRects.entries)
        if (visibleRect.overlaps(entry.value)) entry.key: entry.value,
    },
  };

  /// Editable header in surface coordinates, excluding the code body.
  Rect? codeLanguageRect(int rowIndex) {
    _prepareRows();
    rowIndex -= _firstRow;
    if (rowIndex < 0 || rowIndex >= _rows.length) return null;
    final layout = _rows[rowIndex];
    final label = layout.languageLabel;
    if (!layout.showSource || label == null) return null;
    final height = math.max(24.0, label.height);
    return Rect.fromLTWH(
      layout.origin.dx,
      layout.origin.dy - height,
      layout.width,
      height,
    );
  }

  /// The source offset a pointer at [position] selects, and whether it lies
  /// past the end of a soft-wrapped line, where an extent placed at it stays
  /// drawn ([extentPlaced]).
  ({int source, bool lineEnd}) hitAt(Offset position) {
    _prepareRows();
    return _hitAt(position);
  }

  ({int source, bool lineEnd}) _hitAt(Offset position) {
    if (_fenceBoundaryAt(position) case final before?) {
      return (source: before ? 0 : controller.text.length, lineEnd: false);
    }
    final row = _rowAt(position);
    if (!row.showSource || row.previewRect.contains(position)) {
      return (source: row.row!.sourceForDisplay(0), lineEnd: false);
    }
    final relative = position - row.origin;
    final p = row.painter.getPositionForOffset(relative);
    final lineEnd =
        p.affinity == TextAffinity.upstream && _wrapsAt(row, p.offset);
    if (row.row == null) {
      return (source: row.sourceStart + p.offset, lineEnd: lineEnd);
    }
    final doc = (_snapshot as FlarkLiveSnapshot).document;
    final caret = row.painter.getOffsetForCaret(p, _caretPrototype);
    return (
      source: doc.pointerAnchorAt(
        row.row!.index,
        row.displayOffset(p.offset),
        leadingHalf: row.hitFromRight(p.offset, relative.dx, caret.dx),
      ),
      lineEnd: lineEnd,
    );
  }

  /// Whether [offset] is drawn at the end of a soft-wrapped line.
  bool drawnAtLineEnd(int offset) =>
      _affinityAt(offset) == TextAffinity.upstream;

  /// Records whether [offset], a selection endpoint the last command placed,
  /// is drawn at the end of a soft-wrapped line: where a [hitAt] past that
  /// end put it, or where it was drawn before.
  void placedAt(int offset, {required bool lineEnd}) =>
      _placedAt(offset, upstream: lineEnd);

  _RowLayout _rowAt(Offset point) {
    for (final row in _rows) {
      if (row.rect.contains(point)) return row;
    }
    var nearest = _rows.first;
    var distance = double.infinity;
    for (final row in _rows) {
      final dy = point.dy < row.rect.top
          ? row.rect.top - point.dy
          : point.dy > row.rect.bottom
          ? point.dy - row.rect.bottom
          : 0.0;
      if (dy < distance) {
        nearest = row;
        distance = dy;
      }
    }
    return nearest;
  }

  int? _taskSourceAt(Offset point) {
    _prepareRows();
    if (_snapshot is! FlarkLiveSnapshot) return null;
    final layout = _rowAt(point),
        model = (_snapshot as FlarkLiveSnapshot).document.model;
    final row = layout.row;
    if (row == null) return null;
    for (final container in layout.containers) {
      final shell = container.shell;
      if (shell.kind == ShellKind.item) {
        if (shell.task &&
            row.firstLine == model.blockFirstLine(shell.block) &&
            Rect.fromLTWH(
              container.left,
              layout.origin.dy,
              container.width,
              math.max(24, textScaler.scale(style.fontSize!) * 1.4),
            ).contains(point)) {
          return row.sourceStart;
        }
      }
    }
    return null;
  }

  bool toggleTaskAt(Offset point) {
    final source = _taskSourceAt(point);
    if (source == null) return false;
    controller.command(SetSelection.caret(source));
    return controller.command(const ToggleTask());
  }

  bool _belowFinalFence(Offset point) => switch (_trailingParagraph) {
    final paragraph? =>
      point.dy >=
          (_rows.last.overflow != null
              ? paragraph.top
              : _rows.last.preview != null
              ? _rows.last.previewRect.bottom
              : _rows.last.blockRect.bottom),
    null => false,
  };

  bool? _fenceBoundaryAt(Offset point) {
    if (_leadingParagraph != null && _firstRow == 0) {
      final first = _rows.first;
      final top = first.showSource
          ? first.blockRect.top
          : first.previewRect.top;
      if (point.dy < top) return true;
    }
    return _belowFinalFence(point) ? false : null;
  }

  /// The side of a closed fence at a document edge, or null for editable text.
  bool? fenceBoundaryAt(Offset point) {
    _prepareRows();
    return _fenceBoundaryAt(point);
  }

  bool place(Offset point, {bool extend = false, int? extendFrom}) {
    _prepareRows();
    if (_fenceBoundaryAt(point) case final before?) {
      final edge = before ? 0 : controller.text.length;
      final base =
          extendFrom ??
          switch (_fenceBoundaryBefore) {
            true => 0,
            false => controller.text.length,
            null => _snapshot.selection.base,
          };
      if (!extend || base == edge) {
        return (controller as FlarkController).placeAtFenceBoundary(
          before: before,
        );
      }
      return controller.command(SetSelection(base, edge));
    }
    if (extendFrom != null) {
      final hit = _hitAt(point);
      final changed = controller.command(SetSelection(extendFrom, hit.source));
      _placed(upstream: hit.lineEnd);
      return changed;
    }
    final layout = _rowAt(point), row = layout.row;
    if (!layout.showSource || layout.previewRect.contains(point)) {
      return controller.command(PlaceCaret(row!.index, 0, extend: extend));
    }
    final relative = point - layout.origin;
    final position = layout.painter.getPositionForOffset(relative);
    final bool changed;
    if (row != null) {
      final caret = layout.painter.getOffsetForCaret(position, _caretPrototype);
      changed = controller.command(
        PlaceCaret(
          row.index,
          layout.displayOffset(position.offset),
          leadingHalf: layout.hitFromRight(
            position.offset,
            relative.dx,
            caret.dx,
          ),
          extend: extend,
        ),
      );
    } else {
      final target = layout.sourceStart + position.offset;
      changed = controller.command(
        SetSelection(
          extend ? controller.editor.selection.base : target,
          target,
        ),
      );
    }
    // A hit past the end of a soft-wrapped line leaves the caret drawn there.
    _placed(
      upstream:
          position.affinity == TextAffinity.upstream &&
          _wrapsAt(layout, position.offset),
    );
    return changed;
  }

  void selectWordAt(Offset point) {
    if (fenceBoundaryAt(point) != null) {
      place(point);
      return;
    }
    final (start, end) = wordAt(point);
    controller.command(SetSelection(start, end));
  }

  /// The source range of the word drawn at [point].
  (int, int) wordAt(Offset point) {
    _prepareRows();
    final row = _rowAt(point);
    final position = row.painter.getPositionForOffset(point - row.origin);
    final word = row.painter.getWordBoundary(position);
    final start =
        row.row?.sourceForDisplay(
          row.displayOffset(word.start),
          anchor: Anchor.after,
        ) ??
        row.sourceStart + word.start;
    final end =
        row.row?.sourceForDisplay(
          row.displayOffset(word.end),
          anchor: Anchor.before,
        ) ??
        row.sourceStart + word.end;
    return (start, end);
  }

  InlineResource? imageAt(Offset point) {
    _prepareRows();
    for (final layout in _rows) {
      for (final image in layout.images) {
        if (image.rect.contains(point)) return image.resource;
      }
    }
    return null;
  }

  InlineResource? linkAt(Offset point) {
    _prepareRows();
    if (_snapshot is! FlarkLiveSnapshot) return null;
    final doc = (_snapshot as FlarkLiveSnapshot).document;
    final layout = _rowAt(point);
    final index = layout.row!.index;
    for (final resource in doc.resources.reversed) {
      if (resource.isImage) continue;
      final start = doc.displayOf(resource.contentStart);
      final end = doc.displayOf(resource.contentEnd);
      if (index < start.row || index > end.row) continue;
      final boxes = layout.boxes(
        index == start.row ? start.offset : 0,
        index == end.row ? end.offset : layout.text.length,
      );
      if (boxes.any(
        (box) => box.toRect().shift(layout.origin).contains(point),
      )) {
        return resource;
      }
      if (layout.images.any(
        (image) =>
            resource.start <= image.resource.start &&
            image.resource.end <= resource.end &&
            image.rect.contains(point),
      )) {
        return resource;
      }
    }
    return null;
  }

  Rect? linkRect(InlineResource resource, {required int nearSource}) {
    _prepareRows();
    if (_snapshot is! FlarkLiveSnapshot) return null;
    final doc = (_snapshot as FlarkLiveSnapshot).document;
    final start = doc.displayOf(resource.contentStart),
        end = doc.displayOf(resource.contentEnd);
    final near = doc.displayOf(nearSource);
    final rowIndex = near.row.clamp(start.row, end.row);
    final local = rowIndex - _firstRow;
    if (local < 0 || local >= _rows.length) return null;
    final row = _rows[local];
    final boxes = row.boxes(
      rowIndex == start.row ? start.offset : 0,
      rowIndex == end.row ? end.offset : row.text.length,
    );
    if (boxes.isEmpty) return null;
    final caret = caretRect;
    return boxes
        .map((box) => box.toRect().shift(row.origin))
        .reduce(
          (a, b) =>
              (a.center.dy - caret.center.dy).abs() <=
                  (b.center.dy - caret.center.dy).abs()
              ? a
              : b,
        );
  }

  bool movePastFenceBoundary({required bool before}) {
    _prepareRows();
    final snapshot = _snapshot;
    if (snapshot is! FlarkLiveSnapshot ||
        _fenceBoundaryBefore != null ||
        !snapshot.selection.isCollapsed) {
      return false;
    }
    // The caret can be on a row outside the viewport. Only drawing and
    // pointer hit testing depend on that row's measured rectangle.
    final rows = snapshot.projection.rows;
    final row = before ? rows.firstOrNull : rows.lastOrNull;
    if (row == null ||
        !_isClosedBoundaryFence(row) ||
        (before
            ? snapshot.source.startsWith('\n')
            : snapshot.source.endsWith('\n'))) {
      return false;
    }
    if (_snapshot.selection.extent !=
        row.sourceForDisplay(before ? 0 : row.text.length)) {
      return false;
    }
    return (controller as FlarkController).placeAtFenceBoundary(before: before);
  }

  void _prepareKeyboardTarget() {
    _prepareRows();
    final i = _display(_snapshot.selection.extent).$1;
    if (i >= 0 && i < _rows.length) return;
    _needsReveal = _windowDirty = true;
    _prepareRows();
    markNeedsLayout();
  }

  bool vertical(bool down, {bool extend = false, double? goalX}) {
    _prepareKeyboardTarget();
    final caret = caretRect;
    if (_fenceBoundaryBefore case final before?) {
      if (down != before) return false;
      final row = before ? _rows.first.row! : _rows.last.row!;
      return controller.command(
        PlaceCaret(row.index, before ? 0 : row.text.length, extend: extend),
      );
    }
    final (index, _) = _display(
      _snapshot.selection.extent,
      tableCell: _snapshot.selection.tableCell,
    );
    if (index < 0 || index >= _rows.length) return false;
    final row = _rows[index];
    final lines = row.painter.computeLineMetrics();
    final localY = caret.top - row.origin.dy;
    var line = -1, distance = double.infinity;
    for (var i = 0; i < lines.length; i++) {
      final delta = (localY - (lines[i].baseline - lines[i].ascent)).abs();
      if (delta < distance) {
        line = i;
        distance = delta;
      }
    }
    final step = down ? 1 : -1;
    var adjacent = line + step;
    // Placeholder-only lines have a paint position but no editable text.
    // Skip them when traversing with arrows so moving up and down is symmetric.
    while (adjacent >= 0 && adjacent < lines.length) {
      final candidate = lines[adjacent];
      final center =
          row.origin.dy +
          candidate.baseline -
          candidate.ascent +
          candidate.height / 2;
      if (!row.hostLineRects.values.any(
        (r) => center >= r.top && center <= r.bottom,
      )) {
        break;
      }
      adjacent += step;
    }
    // Up on the first line or Down on the last has nowhere to go. It is no
    // press: a pending style and the typing's undo step outlast it, as they
    // do Left at the document's start.
    if (!extend &&
        (adjacent < 0 || adjacent >= lines.length) &&
        (down ? index == _rows.length - 1 : index == 0)) {
      if (down
          ? _trailingParagraph != null
          : _leadingParagraph != null && _firstRow == 0) {
        return (controller as FlarkController).placeAtFenceBoundary(
          before: !down,
        );
      }
      return false;
    }
    final double y;
    if (adjacent >= 0 && adjacent < lines.length) {
      final next = lines[adjacent];
      y = row.origin.dy + next.baseline - next.ascent + next.height / 2;
    } else {
      // Cross the row's padding as well as its glyphs. A fixed caret-relative
      // step can hit the same row forever, especially for empty paragraphs.
      y = down ? row.rect.bottom + .5 : row.rect.top - .5;
    }
    final x = goalX ?? caret.left;
    return place(Offset(x, y), extend: extend);
  }

  /// The start or end of the visual line the selection's extent is drawn on:
  /// its outermost source anchor, as row edges take, with the row and the
  /// display offset. Null for a caret in a missing table cell, which has no
  /// source of its own to move within.
  ({int target, _RowLayout row, int at})? _lineEdge(bool end) {
    _prepareKeyboardTarget();
    if (_fenceBoundaryBefore != null) return null;
    final selection = _snapshot.selection;
    if (selection.tableCell != null) return null;
    final (index, offset) = _display(selection.extent);
    if (index < 0 || index >= _rows.length) return null;
    final row = _rows[index];
    final line = row.painter.getLineBoundary(
      TextPosition(
        offset: row.caretOffset(offset, selection.extent),
        affinity: row.followsHost(offset)
            ? TextAffinity.downstream
            : _affinityAt(selection.extent),
      ),
    );
    final at = row.displayOffset(end ? line.end : line.start);
    var target =
        row.row?.sourceForDisplay(
          at,
          anchor: end ? Anchor.after : Anchor.before,
        ) ??
        row.sourceStart + at;
    if (_snapshot is FlarkLiveSnapshot) {
      final anchors = (_snapshot as FlarkLiveSnapshot).document.anchorsAt(
        target,
      );
      target = end ? anchors.last : anchors.first;
    }
    return (target: target, row: row, at: at);
  }

  /// The source offset [lineEdge] moves the extent to, without moving it.
  int? lineEdgeTarget(bool end) => _lineEdge(end)?.target;

  bool lineEdge(bool end, {bool extend = false}) {
    final edge = _lineEdge(end);
    if (edge == null) return false;
    final changed = controller.command(
      SetSelection(
        extend ? controller.editor.selection.base : edge.target,
        edge.target,
      ),
    );
    // The end of a soft-wrapped line is also the start of the next one. The
    // caret End reaches stays drawn on the line it was on.
    _placed(
      upstream:
          end && _wrapsAt(edge.row, edge.row.caretOffset(edge.at, edge.target)),
    );
    return changed;
  }

  @override
  bool hitTestSelf(Offset position) => true;
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (!readOnly &&
            (_taskSourceAt(position) != null || imageAt(position) != null) ||
        readOnly && linkAt(position) != null) {
      result.add(HitTestEntry(const _TaskCursorTarget()));
    }
    return false;
  }

  void _paintSearch(
    Canvas canvas,
    _RowLayout layout,
    Offset offset,
    Rect visible,
  ) {
    final highlights = _searchHighlights?.value;
    if (highlights == null || highlights.ranges.isEmpty) return;
    final row = layout.row;
    final painter = layout.painter;
    // A raw page or projected paragraph can be one tall wrapped row. Limit
    // the range search to logical bounds of its visible visual lines. Line
    // boundaries (not the hit-tested X offsets) also cover RTL text.
    final padding = painter.preferredLineHeight;
    final top = visible.top - layout.origin.dy - padding;
    final bottom = visible.bottom - layout.origin.dy + padding;
    TextRange lineAt(double y) =>
        painter.getLineBoundary(painter.getPositionForOffset(Offset(0, y)));
    final first = row == null || top <= 0
        ? 0
        : layout.displayOffset(lineAt(top).start);
    final last = row == null || bottom >= painter.height
        ? layout.text.length
        : layout.displayOffset(lineAt(bottom).end);
    final start =
        row?.sourceForDisplay(first, anchor: Anchor.before) ??
        layout.sourceStart + first;
    final end =
        row?.sourceForDisplay(last, anchor: Anchor.after) ??
        layout.sourceStart + last;
    final ranges = highlights.ranges;
    var low = 0, high = ranges.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (ranges[mid].end <= start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final paint = Paint();
    for (var i = low; i < ranges.length && ranges[i].start < end; i++) {
      final from = math.max(start, ranges[i].start);
      final to = math.min(end, ranges[i].end);
      final left = row?.displayForSource(from).$1 ?? from - start;
      final right = row?.displayForSource(to).$1 ?? to - start;
      if (left >= right) continue;
      final shade = i == highlights.active
          ? activeSearchHighlightColor ?? searchHighlightColor
          : searchHighlightColor;
      if (shade == null) continue;
      paint.color = shade;
      for (final box in layout.boxes(left, right)) {
        final rect = box.toRect().shift(layout.origin).intersect(visible);
        if (!rect.isEmpty) canvas.drawRect(rect.shift(offset), paint);
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    final selected = _snapshot.selection;
    canvas.drawRect(
      Rect.fromLTWH(
        offset.dx,
        offset.dy + scrollOffset,
        size.width,
        _visibleHeight,
      ),
      Paint()..color = color(FlarkColorRole.canvas),
    );
    final (baseRow, baseOffset) = _display(selected.start);
    final (endRow, endOffset) = _display(selected.end);
    final visible = Rect.fromLTWH(0, scrollOffset, size.width, _visibleHeight);
    _images.visible([
      for (final layout in _rows)
        for (final image in layout.images)
          if (image.rect.overlaps(visible)) image.resource.destination,
    ]);
    // Observations exist for tests and qualification probes. Without an
    // observer, do not rebuild plain text and merged styles on every frame.
    final observed = onPaint != null;
    final painted = <String>[],
        styles = <List<int>>[],
        selectionRects = <Rect>[];
    final resolvedStyles = <List<TextStyle>>[];
    final paintedImages = <FlarkImageObservation>[];
    final markers = <String, TextPainter>{};
    for (var i = 0; i < _rows.length; i++) {
      final layout = _rows[i];
      if (!layout.rect.overlaps(visible)) continue;
      final bar = layout.overflow;
      if (bar != null) {
        canvas.save();
        canvas.clipRect(
          Rect.fromLTRB(
            bar.track.left,
            visible.top,
            bar.track.right,
            visible.bottom,
          ).shift(offset),
        );
      }
      if (layout.row?.shells.any((s) => s.kind == ShellKind.blockQuote) ==
          true) {
        canvas.drawRect(
          layout.rect.shift(offset),
          Paint()..color = color(FlarkColorRole.quoteBackground),
        );
      }
      for (final image in layout.images) {
        if (!image.rect.overlaps(visible)) continue;
        final rect = image.rect.shift(offset);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect,
            Radius.circular(metric(FlarkMetric.imageRadius)),
          ),
          Paint()..color = color(FlarkColorRole.imageBackground),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect,
            Radius.circular(metric(FlarkMetric.imageRadius)),
          ),
          Paint()
            ..color = color(FlarkColorRole.imageBorder)
            ..style = PaintingStyle.stroke,
        );
        final entry = _images.get(image.resource.destination);
        if (observed) {
          paintedImages.add(
            FlarkImageObservation(
              image.resource.start,
              image.resource.destination,
              image.rect,
              entry?.info != null
                  ? 'loaded'
                  : entry == null || entry.failed
                  ? 'failed'
                  : 'loading',
            ),
          );
        }
        if (entry?.info != null) {
          paintImage(
            canvas: canvas,
            rect: rect.deflate(6),
            image: entry!.info!.image,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          );
        } else {
          final label = TextPainter(
            text: TextSpan(
              text: entry == null || entry.failed
                  ? 'Image unavailable'
                  : 'Loading image…',
              style: style.merge(theme.styles[FlarkTextRole.imageLabel]),
            ),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: math.max(1, rect.width - 16));
          label.paint(
            canvas,
            rect.center - Offset(label.width / 2, label.height / 2),
          );
          label.dispose();
        }
      }
      final row = layout.row;
      final preview = layout.preview;
      if (preview != null) {
        final rect = layout.previewRect.shift(offset);
        canvas.save();
        canvas.clipRect(rect);
        canvas.translate(rect.left, rect.top);
        canvas.scale(rect.width / preview.size.width);
        preview.painter.paint(canvas, preview.size);
        canvas.restore();
      }
      if (layout.showSource &&
          !layout.hostSourceHidden &&
          row?.kind == RowKind.codeBlock) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            layout.blockRect.shift(offset),
            Radius.circular(metric(FlarkMetric.codeRadius)),
          ),
          Paint()..color = color(FlarkColorRole.codeBackground),
        );
        final label = layout.languageLabel;
        if (label != null) {
          label.paint(canvas, offset + layout.origin - Offset(0, label.height));
        }
      }
      if (row?.kind == RowKind.tableCell) {
        if (row!.header) {
          canvas.drawRect(
            layout.rect.shift(offset),
            Paint()..color = color(FlarkColorRole.tableHeaderBackground),
          );
        }
        canvas.drawRect(
          layout.rect.shift(offset).deflate(.5),
          Paint()
            ..color = color(FlarkColorRole.tableBorder)
            ..style = PaintingStyle.stroke,
        );
      }
      if (row?.kind == RowKind.thematicBreak) {
        canvas.drawLine(
          offset + layout.rect.centerLeft,
          offset + layout.rect.centerRight,
          Paint()
            ..color = color(FlarkColorRole.rule)
            ..strokeWidth = metric(FlarkMetric.ruleWidth),
        );
      }
      if (row != null) {
        for (final container in layout.containers) {
          final shell = container.shell;
          if (shell.kind == ShellKind.blockQuote) {
            final railWidth = math.min(
              metric(FlarkMetric.quoteRailWidth),
              container.width,
            );
            canvas.drawLine(
              offset + Offset(container.left + railWidth / 2, layout.rect.top),
              offset +
                  Offset(container.left + railWidth / 2, layout.rect.bottom),
              Paint()
                ..color = color(FlarkColorRole.quoteRail)
                ..strokeWidth = railWidth,
            );
          }
          if (shell.kind == ShellKind.item) {
            final model = (_snapshot as FlarkLiveSnapshot).document.model;
            if (row.firstLine == model.blockFirstLine(shell.block)) {
              if (shell.task) {
                // Task state is UI geometry, independent of symbol-font fallback.
                final fontSize = textScaler.scale(style.fontSize!);
                final gutter = math.max(
                  0.0,
                  container.width - metric(FlarkMetric.listMarkerGap),
                );
                final boxSize = math.min(fontSize * .8, gutter);
                final box = Rect.fromLTWH(
                  offset.dx + container.left + (gutter - boxSize) / 2,
                  offset.dy + layout.origin.dy + fontSize * .3,
                  boxSize,
                  boxSize,
                );
                final pen = Paint()
                  ..color = color(FlarkColorRole.taskBorder)
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 1.4
                  ..strokeCap = StrokeCap.round
                  ..strokeJoin = StrokeJoin.round;
                canvas.drawRRect(
                  RRect.fromRectAndRadius(box, const Radius.circular(2)),
                  Paint()..color = color(FlarkColorRole.taskFill),
                );
                canvas.drawRRect(
                  RRect.fromRectAndRadius(box, const Radius.circular(2)),
                  pen,
                );
                if (shell.checked) {
                  pen.color = color(FlarkColorRole.taskCheck);
                  canvas.drawPath(
                    Path()
                      ..moveTo(
                        box.left + box.width * .2,
                        box.top + box.height * .5,
                      )
                      ..lineTo(
                        box.left + box.width * .43,
                        box.top + box.height * .73,
                      )
                      ..lineTo(
                        box.left + box.width * .8,
                        box.top + box.height * .25,
                      ),
                    pen,
                  );
                }
              } else {
                final marker = shell.ordered
                    ? '${shell.start + shell.itemIndex}.'
                    : '•';
                // Markers visible in the previous paint keep their shaped
                // painters; typing or scrolling reshaped every one per frame.
                final painter = markers[marker] ??=
                    _markers.remove(marker) ??
                    (TextPainter(
                      text: TextSpan(
                        text: marker,
                        style: style.merge(
                          theme.styles[FlarkTextRole.listMarker],
                        ),
                      ),
                      textScaler: textScaler,
                      textDirection: TextDirection.ltr,
                    )..layout());
                final gutter = math.max(
                  0.0,
                  container.width - metric(FlarkMetric.listMarkerGap),
                );
                painter.paint(
                  canvas,
                  offset +
                      Offset(
                        container.left +
                            math.max(
                              0.0,
                              shell.ordered
                                  ? gutter - painter.width
                                  : (gutter - painter.width) / 2,
                            ),
                        layout.origin.dy,
                      ),
                );
              }
            }
          }
        }
      }
      if (!layout.showSource || layout.hostSourceHidden) {
        if (bar != null) canvas.restore();
        continue;
      }
      _paintInlineCode(canvas, layout, offset);
      _paintSearch(canvas, layout, offset, visible);
      if (searchPageOffset == null &&
          !selected.isCollapsed &&
          i >= baseRow &&
          i <= endRow) {
        final boxes = layout.boxes(
          i == baseRow ? baseOffset : 0,
          i == endRow ? endOffset : layout.text.length,
        );
        for (final box in boxes) {
          final rect = box.toRect().shift(layout.origin);
          if (observed) selectionRects.add(rect);
          canvas.drawRect(
            rect.shift(offset),
            Paint()..color = color(FlarkColorRole.selection),
          );
        }
      }
      layout.painter.paint(canvas, offset + layout.origin);
      if (bar != null) canvas.restore();
      if (!observed) continue;
      painted.add(layout.text);
      styles.add(List.unmodifiable(layout.styles));
      resolvedStyles.add(
        List.unmodifiable(
          ((layout.painter.text as TextSpan).children ?? [])
              .whereType<TextSpan>()
              .where((span) => span is! _InlineCodeGap)
              .map(
                (s) =>
                    (layout.painter.text as TextSpan).style?.merge(s.style) ??
                    s.style ??
                    style,
              ),
        ),
      );
    }
    for (final painter in _markers.values) {
      painter.dispose();
    }
    _markers = markers;
    for (final bar in _overflows.values) {
      if (bar.track.overlaps(visible)) {
        bar.paint(canvas, offset, color(FlarkColorRole.caret));
      }
    }
    final candidateCaret =
        searchPageOffset == null &&
            focused &&
            !readOnly &&
            (selected.isCollapsed || _fenceBoundaryBefore != null)
        ? caretRect
        : null;
    final caret = candidateCaret != null && candidateCaret.overlaps(visible)
        ? candidateCaret
        : null;
    if (caret != null) {
      canvas.drawRect(
        caret.shift(offset),
        Paint()..color = color(FlarkColorRole.caret),
      );
    }
    final handles = this.handles;
    if (searchPageOffset == null && handles != null && !selected.isCollapsed) {
      for (final (link, source) in [
        (handles.$1, selected.start),
        (handles.$2, selected.end),
      ]) {
        // An end scrolled out of view has no leader, so its handle hides.
        final end = caretRectAt(source).bottomLeft;
        if (end.dy < visible.top - .5 || end.dy > visible.bottom + .5) continue;
        context.pushLayer(
          LeaderLayer(link: link, offset: offset + end),
          (_, _) {},
          Offset.zero,
        );
      }
    }
    onHostBlockPaint?.call();
    onPaint?.call(
      FlarkPaintObservation(
        _revision,
        _snapshot,
        List.unmodifiable(painted),
        List.unmodifiable(styles),
        caret,
        selected.extent,
        List.unmodifiable(selectionRects),
        List.unmodifiable(resolvedStyles),
        ui.PlatformDispatcher.instance.frameData.frameNumber,
        images: List.unmodifiable(paintedImages),
      ),
    );
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.isTextField = !readOnly;
    config.isReadOnly = readOnly;
    config.isFocused = focused;
    if (!readOnly || selectable) {
      config.isEnabled = true;
      config.onFocus = onFocus;
    }
    config.isMultiline = true;
    config.textDirection = TextDirection.ltr;
    final current = _composingOnWeb
        ? _described ?? controller.editor.snapshot
        : controller.editor.snapshot;
    _described = current;
    final rows = current is FlarkLiveSnapshot ? current.projection.rows : null;
    final window = current is FlarkSourceSnapshot
        ? SourceWindow.at(current.source, current.selection.extent)
        : null;
    final texts =
        rows?.map((r) => r.text).toList() ??
        current.source.substring(window!.start, window.end).split('\n');
    final value = texts.join('\n');
    config.value = value;
    int displayOffset(int source, {int? tableCell}) {
      if (current is! FlarkLiveSnapshot) {
        return (source - window!.start).clamp(0, window.end - window.start);
      }
      final p = current.projection.displayForSource(
        source,
        tableCell: tableCell,
      )!;
      return texts.take(p.row).fold(0, (sum, r) => sum + r.length + 1) +
          p.offset;
    }

    int sourceOffset(int display, {Anchor anchor = Anchor.after}) {
      if (rows == null) {
        return (window!.start + display).clamp(window.start, window.end);
      }
      var remaining = display;
      for (final row in rows) {
        if (remaining <= row.text.length) {
          return row.sourceForDisplay(remaining, anchor: anchor);
        }
        remaining -= row.text.length + 1;
      }
      return current.source.length;
    }

    // The row holding a visible offset, and the offset within it.
    (ProjectedRow, int) rowAt(int display) {
      var remaining = display;
      for (final row in rows!) {
        if (remaining <= row.text.length) return (row, remaining);
        remaining -= row.text.length + 1;
      }
      return (rows.last, rows.last.text.length);
    }

    final caret = displayOffset(
      current.selection.extent,
      tableCell: current.selection.tableCell,
    );
    config.textSelection = TextSelection(
      baseOffset: displayOffset(
        current.selection.base,
        tableCell: current.selection.tableCell,
      ),
      extentOffset: caret,
    );
    if (!readOnly || selectable) {
      if (onCopy != null) config.onCopy = onCopy!;
      config.onSetSelection = (selection) {
        if (rows != null && selection.isCollapsed) {
          var offset = selection.extentOffset;
          for (final row in rows) {
            if (offset <= row.text.length) {
              controller.command(PlaceCaret(row.index, offset));
              return;
            }
            offset -= row.text.length + 1;
          }
        }
        controller.command(
          SetSelection(
            sourceOffset(
              selection.baseOffset,
              anchor: selection.baseOffset <= selection.extentOffset
                  ? Anchor.after
                  : Anchor.before,
            ),
            sourceOffset(
              selection.extentOffset,
              anchor: selection.baseOffset < selection.extentOffset
                  ? Anchor.before
                  : Anchor.after,
            ),
          ),
        );
      };
    }
    if (!readOnly) {
      config.onSetText = (text) {
        // The edited text is this snapshot's value. Applied after a later
        // edit, it would quietly revert that edit.
        if (!identical(controller.editor.snapshot, current)) return;
        if (window != null) {
          // A pathological single grapheme may exceed a source page. Never
          // let a page replacement expand into its neighboring page.
          if (CharacterRange.at(current.source, window.start).isNotEmpty ||
              CharacterRange.at(current.source, window.end).isNotEmpty) {
            return;
          }
          controller.command(ReplaceRange(window.start, window.end, text));
          return;
        }
        // Rendered text omits hidden Markdown, so it cannot replace the
        // source. Android Voice Access sends the whole edited value for
        // "replace X with Y" or dictation: apply only the visible range that
        // changed. An edit the kernel cannot express is rejected with the
        // controller's notice and leaves the document as it was.
        final edit = _visibleEdit(value, text, caret: caret);
        if (edit == null) return;
        if (edit.start == edit.end) {
          // Inserted text goes where typing it at that visible offset would:
          // a caret is placed there as a pointer places one, then the text is
          // typed, so a list continues and a missing table cell fills. At the
          // caret it is typed there, in the caret's context: a press would
          // drop a style chosen for the next text.
          if (!current.selection.isCollapsed || edit.start != caret) {
            final (row, offset) = rowAt(edit.start);
            controller.command(
              PlaceCaret(row.index, offset, leadingHalf: false),
            );
          }
          controller.command(
            edit.text == '\n' ? const Newline() : InsertText(edit.text),
          );
          return;
        }
        // A replaced range takes the outermost source offsets at its edges, so
        // formatting it reaches into is covered whole. The kernel narrows a
        // range that lies within one span to that span's content.
        final document = (current as FlarkLiveSnapshot).document;
        controller.command(
          ReplaceRange(
            document
                .anchorsAt(sourceOffset(edit.start, anchor: Anchor.before))
                .first,
            document
                .anchorsAt(sourceOffset(edit.end, anchor: Anchor.after))
                .last,
            edit.text,
          ),
        );
      };
    }
  }
}

/// The visible range of [before] that [after] replaces, and its replacement,
/// or null when they are equal. An insertion at [caret] is read there when it
/// explains the change: a diff alone cannot tell which of two equal
/// neighbors, two line breaks say, is the new one. Otherwise the range is
/// widened over the unchanged text on either side until both strings break
/// graphemes at its edges, so a surrogate pair or combining sequence is never
/// split.
({int start, int end, String text})? _visibleEdit(
  String before,
  String after, {
  int? caret,
}) {
  if (before == after) return null;
  final added = after.length - before.length;
  if (caret != null &&
      added > 0 &&
      caret >= 0 &&
      caret <= before.length &&
      after.startsWith(before.substring(0, caret)) &&
      after.endsWith(before.substring(caret)) &&
      CharacterRange.at(after, caret).isEmpty &&
      CharacterRange.at(after, caret + added).isEmpty) {
    return (
      start: caret,
      end: caret,
      text: after.substring(caret, caret + added),
    );
  }
  var start = 0;
  final shorter = math.min(before.length, after.length);
  while (start < shorter &&
      before.codeUnitAt(start) == after.codeUnitAt(start)) {
    start++;
  }
  var end = before.length, afterEnd = after.length;
  while (end > start &&
      afterEnd > start &&
      before.codeUnitAt(end - 1) == after.codeUnitAt(afterEnd - 1)) {
    end--;
    afterEnd--;
  }
  // Inside the unchanged prefix and suffix both strings break graphemes at
  // the same places, so the outer of their nearest breaks is one in both.
  int breakBefore(String text, int offset) {
    final range = CharacterRange.at(text, offset);
    return range.isEmpty ? offset : range.stringBeforeLength;
  }

  int breakAfter(String text, int offset) {
    final range = CharacterRange.at(text, offset);
    return range.isEmpty ? offset : text.length - range.stringAfterLength;
  }

  start = math.min(breakBefore(before, start), breakBefore(after, start));
  final widened = math.max(
    breakAfter(before, end),
    end + breakAfter(after, afterEnd) - afterEnd,
  );
  afterEnd += widened - end;
  end = widened;
  return (start: start, end: end, text: after.substring(start, afterEnd));
}
