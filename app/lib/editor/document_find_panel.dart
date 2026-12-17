import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../l10n/document_find_strings.dart';
import '../l10n/strings.dart';
import '../ui/prototype_widgets.dart';

Strings _strings(BuildContext context) =>
    Strings(Localizations.localeOf(context).languageCode == 'zh');

class DocumentFindExitIcon extends StatelessWidget {
  const DocumentFindExitIcon({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _ExitPainter(IconTheme.of(context).color ?? context.foreground),
  );
}

class _ExitPainter extends CustomPainter {
  const _ExitPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(const Offset(9, 9), 6.5, paint);
    canvas.drawLine(const Offset(14, 14), const Offset(20, 20), paint);
    canvas.drawLine(const Offset(7, 7), const Offset(11, 11), paint);
    canvas.drawLine(const Offset(11, 7), const Offset(7, 11), paint);
  }

  @override
  bool shouldRepaint(_ExitPainter oldDelegate) => oldDelegate.color != color;
}

class DocumentFindPanel extends StatelessWidget {
  const DocumentFindPanel({
    super.key,
    required this.query,
    required this.replacement,
    required this.queryFocus,
    required this.replacementFocus,
    required this.compact,
    this.shortView = false,
    required this.caseSensitive,
    required this.regex,
    required this.replacing,
    required this.resultsOpen,
    required this.working,
    required this.count,
    required this.index,
    required this.notice,
    required this.preview,
    required this.canReplace,
    required this.canReplaceAll,
    required this.canUndo,
    required this.onClose,
    required this.onToggleCase,
    required this.onToggleRegex,
    required this.onToggleReplace,
    required this.onToggleResults,
    required this.onPrevious,
    required this.onNext,
    required this.onReplace,
    required this.onReplaceAll,
    required this.onUndo,
  });

  final TextEditingController query, replacement;
  final FocusNode queryFocus, replacementFocus;
  final bool compact, shortView, caseSensitive, regex, replacing;
  final bool resultsOpen, working;
  final int count;
  final int? index;
  final String? notice, preview;
  final bool canReplace, canReplaceAll, canUndo;
  final VoidCallback onClose,
      onToggleCase,
      onToggleRegex,
      onToggleReplace,
      onToggleResults,
      onPrevious,
      onNext,
      onReplace,
      onReplaceAll,
      onUndo;

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final material = MaterialLocalizations.of(context);
    final accent = context.documentFindAccent;
    final scaler = MediaQuery.textScalerOf(context);
    final largeText = scaler.scale(16) > 20;
    final usePlatformSubmit =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;

    Widget icon(
      String key,
      String label,
      Widget child,
      VoidCallback? action, {
      bool selected = false,
      double width = 34,
      double height = 40,
      Color? foreground,
    }) => SizedBox(
      width: width,
      height: height,
      child: IconButton(
        key: ValueKey('document-find-$key'),
        tooltip: label,
        onPressed: action,
        isSelected: selected,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        iconSize: 19,
        icon: child,
        style: IconButton.styleFrom(
          foregroundColor:
              foreground ?? (selected ? accent : context.foreground),
          backgroundColor: selected ? accent.withValues(alpha: .12) : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );

    Widget field(
      TextEditingController control,
      FocusNode focus,
      String key,
      String label,
      VoidCallback submit,
    ) => Expanded(
      child: TextField(
        key: ValueKey('document-find-$key'),
        controller: control,
        focusNode: focus,
        maxLines: 1,
        style: TextStyle(fontSize: 16, color: context.foreground),
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          hintText: label,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(
            vertical: shortView || largeText ? 2 : 9,
          ),
        ),
        // Desktop Enter is handled by the workspace. A non-null onSubmitted
        // also makes Flutter restart the IME connection on a completion action.
        onEditingComplete: () {},
        onSubmitted: usePlatformSubmit
            ? (_) {
                final composing = control.value.composing;
                if (!composing.isValid || composing.isCollapsed) submit();
              }
            : null,
      ),
    );

    // Pointer-down on these controls is part of field interaction, not
    // outside-click dismissal. Keyboard traversal remains unchanged.
    final panel = Material(
      key: const ValueKey('document-find-panel'),
      color: context.surfaceColor,
      child: Padding(
        padding: shortView
            ? const EdgeInsets.fromLTRB(6, 3, 8, 2)
            : const EdgeInsets.fromLTRB(6, 6, 8, 4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final phone = compact || constraints.maxWidth < 610;
            // Keep the approved layout at normal text sizes. At larger
            // scales give text controls and the preview their own space.
            final stackToolbar = phone || largeText || shortView;
            final overflowTheme = shortView ? panelTheme(context) : null;
            final textButtonWidth = largeText ? scaler.scale(26) + 8 : 34.0;
            final textButtonHeight = largeText
                ? scaler.scale(19) + (shortView ? 2 : 8)
                : 40.0;

            Widget previewLabel(String value) => Tooltip(
              message: value,
              child: Text(
                value,
                key: const ValueKey('document-find-preview'),
                maxLines: largeText ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(color: accent, fontSize: 12),
              ),
            );
            final queryRow = Row(
              children: [
                field(
                  query,
                  queryFocus,
                  'query',
                  regex ? s.findRegex : s.findQuery,
                  onNext,
                ),
                ValueListenableBuilder(
                  valueListenable: query,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : icon(
                          'clear',
                          s.findClear,
                          const Icon(Icons.close, size: 16),
                          () {
                            query.clear();
                            queryFocus.requestFocus();
                          },
                          width: 27,
                        ),
                ),
                icon(
                  'case',
                  s.findCase,
                  const Text('Aa'),
                  onToggleCase,
                  selected: caseSensitive,
                  width: textButtonWidth,
                  height: textButtonHeight,
                ),
                icon(
                  'regex',
                  s.findRegex,
                  const Text(
                    '.*',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  onToggleRegex,
                  selected: regex,
                  width: textButtonWidth,
                  height: textButtonHeight,
                ),
              ],
            );
            final fields = DecoratedBox(
              decoration: BoxDecoration(
                color: context.panelColor,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    queryRow,
                    if (replacing) ...[
                      Divider(height: 1, color: context.ruleColor),
                      SizedBox(
                        height: largeText ? null : 41,
                        child: Row(
                          children: [
                            field(
                              replacement,
                              replacementFocus,
                              'replacement',
                              regex
                                  ? '${s.findReplacement} · \$1'
                                  : s.findReplacement,
                              () {
                                if (canReplace && replacement.text.isNotEmpty) {
                                  onReplace();
                                }
                              },
                            ),
                            if (!shortView && !largeText && preview != null)
                              Expanded(child: previewLabel(preview!)),
                          ],
                        ),
                      ),
                      if (!shortView && largeText && preview != null)
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: previewLabel(preview!),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            );
            final close = icon(
              'exit',
              s.findClose,
              const DocumentFindExitIcon(),
              onClose,
            );
            final fold = icon(
              'toggle-replace',
              s.findFold,
              const Icon(Icons.keyboard_arrow_up),
              onToggleReplace,
            );
            final countButton = Tooltip(
              message: resultsOpen ? s.findCloseResults : s.findResults,
              child: TextButton(
                key: const ValueKey('document-find-count'),
                onPressed: onToggleResults,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 36),
                  foregroundColor: context.secondaryText,
                ),
                child: ValueListenableBuilder(
                  valueListenable: query,
                  builder: (context, value, _) => Text(
                    working
                        ? s.findWorking
                        : count == 0 && value.text.isNotEmpty
                        ? s.findNoResults
                        : '${material.formatDecimal(index == null ? 0 : index! + 1)} / ${material.formatDecimal(count)}',
                    style: shortView ? const TextStyle(fontSize: 12) : null,
                    maxLines: largeText && !shortView ? null : 1,
                    overflow: largeText && !shortView
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                  ),
                ),
              ),
            );
            final controls = <Widget>[
              icon(
                'previous',
                s.findPrevious,
                const Icon(Icons.keyboard_arrow_up),
                !working && count > 0 ? onPrevious : null,
                width: 31,
              ),
              icon(
                'next',
                s.findNext,
                const Icon(Icons.keyboard_arrow_down),
                !working && count > 0 ? onNext : null,
                width: 31,
              ),
              if (!largeText) const SizedBox(width: 6),
              if (replacing) ...[
                icon(
                  'undo',
                  s.findUndo,
                  const Icon(Icons.undo),
                  canUndo ? onUndo : null,
                  width: 31,
                ),
                ValueListenableBuilder(
                  valueListenable: replacement,
                  builder: (context, value, _) => action(
                    phone,
                    'replace',
                    value.text.isEmpty ? s.findDeleteOne : s.findReplace,
                    canReplace ? onReplace : null,
                    largeText: largeText,
                  ),
                ),
                if (!largeText) const SizedBox(width: 4),
                ValueListenableBuilder(
                  valueListenable: replacement,
                  builder: (context, value, _) => action(
                    phone,
                    'replace-all',
                    value.text.isEmpty ? s.findDeleteAll : s.findReplaceAll,
                    canReplaceAll ? onReplaceAll : null,
                    primary: true,
                    largeText: largeText,
                  ),
                ),
              ] else
                action(
                  phone,
                  'toggle-replace',
                  s.findReplace,
                  onToggleReplace,
                  largeText: largeText,
                ),
            ];
            Widget shortReplace(TextEditingValue value, {required bool all}) {
              final key = all ? 'replace-all' : 'replace';
              final invoke = all
                  ? (canReplaceAll ? onReplaceAll : null)
                  : (canReplace ? onReplace : null);
              if (value.text.isNotEmpty) {
                return icon(
                  key,
                  all ? s.findReplaceAll : s.findReplace,
                  Icon(all ? Icons.playlist_add_check : Icons.find_replace),
                  invoke,
                );
              }
              return icon(
                key,
                all ? s.findDeleteAll : s.findDeleteOne,
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      all ? Icons.delete_sweep_outlined : Icons.delete_outline,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      all ? s.findAll : material.formatDecimal(1),
                      style: const TextStyle(fontSize: 9),
                    ),
                  ],
                ),
                invoke,
                width: all ? 78 : 48,
                foreground: Theme.of(context).colorScheme.error,
              );
            }

            final toolbar = shortView
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Flexible(child: countButton),
                      if (replacing)
                        ValueListenableBuilder(
                          valueListenable: replacement,
                          builder: (context, value, _) =>
                              shortReplace(value, all: false),
                        ),
                      ValueListenableBuilder(
                        valueListenable: replacement,
                        builder: (context, value, _) => replacing
                            ? shortReplace(value, all: true)
                            : icon(
                                'toggle-replace',
                                s.findReplace,
                                const Icon(Icons.find_replace),
                                onToggleReplace,
                              ),
                      ),
                      Semantics(
                        liveRegion: notice != null,
                        label: notice,
                        child: Theme(
                          data: overflowTheme!,
                          child: MenuAnchor(
                            style: MenuStyle(
                              backgroundColor: WidgetStatePropertyAll(
                                overflowTheme.colorScheme.surface,
                              ),
                              surfaceTintColor: WidgetStatePropertyAll(
                                overflowTheme.colorScheme.surfaceTint,
                              ),
                              maximumSize: const WidgetStatePropertyAll(
                                Size(280, 136),
                              ),
                            ),
                            menuChildren: [
                              MenuItemButton(
                                onPressed: !working && count > 0
                                    ? onNext
                                    : null,
                                child: Text(s.findNext),
                              ),
                              if (preview case final text?)
                                Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Text(text),
                                ),
                              MenuItemButton(
                                onPressed: !working && count > 0
                                    ? onPrevious
                                    : null,
                                child: Text(s.findPrevious),
                              ),
                              if (replacing)
                                MenuItemButton(
                                  onPressed: canUndo ? onUndo : null,
                                  child: Text(s.findUndo),
                                ),
                              if (notice case final text?)
                                Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Text(text),
                                ),
                            ],
                            builder: (context, menu, _) => icon(
                              'more',
                              s.get('more'),
                              Badge(
                                isLabelVisible: notice != null,
                                child: const Icon(Icons.more_horiz),
                              ),
                              () => menu.isOpen ? menu.close() : menu.open(),
                              width: 40,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : largeText
                ? Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    runSpacing: 2,
                    children: [countButton, ...controls],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: countButton),
                      ...controls,
                    ],
                  );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [close, if (replacing) fold],
                    ),
                    Expanded(child: fields),
                    if (!stackToolbar) ...[const SizedBox(width: 8), toolbar],
                  ],
                ),
                if (!shortView && notice != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 36, top: 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        notice!,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                if (stackToolbar)
                  Align(alignment: Alignment.centerRight, child: toolbar),
              ],
            );
          },
        ),
      ),
    );
    return TextFieldTapRegion(child: panel);
  }

  Widget action(
    bool compact,
    String key,
    String title,
    VoidCallback? invoke, {
    bool primary = false,
    bool largeText = false,
  }) {
    final style = TextButton.styleFrom(
      padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 12),
      minimumSize: const Size(0, 36),
      textStyle: TextStyle(fontSize: compact ? 12 : 13),
    );
    final child = largeText
        ? Text(title, textAlign: TextAlign.center)
        : FittedBox(fit: BoxFit.scaleDown, child: Text(title, maxLines: 1));
    final valueKey = ValueKey('document-find-$key');
    final button = primary
        ? FilledButton(
            key: valueKey,
            onPressed: invoke,
            style: style,
            child: child,
          )
        : TextButton(
            key: valueKey,
            onPressed: invoke,
            style: style,
            child: child,
          );
    return compact && !largeText
        ? SizedBox(width: primary ? 77 : 60, child: button)
        : button;
  }
}

class DocumentFindResultRow {
  const DocumentFindResultRow({
    required this.before,
    required this.match,
    required this.after,
    required this.line,
    this.section,
  });
  final String before, match, after;
  final int line;
  final String? section;
}

class DocumentFindResults extends StatefulWidget {
  const DocumentFindResults({
    super.key,
    required this.count,
    required this.index,
    required this.working,
    required this.hasQuery,
    required this.rowAt,
    required this.onSelect,
    required this.onClose,
  });

  final int count;
  final int? index;
  final bool working, hasQuery;
  final DocumentFindResultRow Function(int) rowAt;
  final ValueChanged<int> onSelect;
  final VoidCallback onClose;

  @override
  State<DocumentFindResults> createState() => _DocumentFindResultsState();
}

class _DocumentFindResultsState extends State<DocumentFindResults> {
  static const _rowExtent = 76.0;
  final _scroll = ScrollController();

  void _keepActiveVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final index = widget.index;
      if (!_scroll.hasClients ||
          index == null ||
          index < 0 ||
          index >= widget.count) {
        return;
      }
      final position = _scroll.position;
      final top = index * _rowExtent;
      final bottom = top + _rowExtent;
      final current = position.pixels;
      final next = top < current
          ? top
          : bottom > current + position.viewportDimension
          ? bottom - position.viewportDimension
          : current;
      final target = next.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (target != current) _scroll.jumpTo(target);
    });
  }

  @override
  void initState() {
    super.initState();
    _keepActiveVisible();
  }

  @override
  void didUpdateWidget(DocumentFindResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index ||
        oldWidget.count != widget.count ||
        oldWidget.working != widget.working) {
      _keepActiveVisible();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final material = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    return Material(
      key: const ValueKey('document-find-results'),
      color: context.surfaceColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(s.findResults, style: theme.textTheme.titleSmall),
                ),
                Text(
                  material.formatDecimal(widget.count),
                  style: theme.textTheme.labelMedium,
                ),
                IconButton(
                  onPressed: widget.onClose,
                  tooltip: s.findCloseResults,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: context.ruleColor),
          Expanded(
            child: widget.working || widget.count == 0
                ? Center(
                    child: Text(
                      widget.working
                          ? s.findWorking
                          : widget.hasQuery
                          ? s.findNoResults
                          : s.findQuery,
                    ),
                  )
                : ListView.builder(
                    itemCount: widget.count,
                    controller: _scroll,
                    padding: EdgeInsets.zero,
                    itemExtent: _rowExtent,
                    itemBuilder: (context, i) {
                      final row = widget.rowAt(i);
                      final line = s.findLine(material.formatDecimal(row.line));
                      return ListTile(
                        key: ValueKey('document-find-result:$i'),
                        selected: i == widget.index,
                        selectedTileColor: context.panelColor,
                        onTap: () => widget.onSelect(i),
                        title: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: row.before),
                              TextSpan(
                                text: row.match,
                                style: TextStyle(
                                  backgroundColor: i == widget.index
                                      ? context.documentFindCurrent
                                      : context.documentFindMatch,
                                  color: context.foreground,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              TextSpan(text: row.after),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          row.section == null ? line : '$line · ${row.section}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
