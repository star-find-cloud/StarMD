part of 'live_document_editor.dart';

enum _MenuGroup { paragraph, insert }

enum _MenuPanel { main, submenu }

const _clipboard = [
  _MenuAction.cut,
  _MenuAction.copy,
  _MenuAction.paste,
  _MenuAction.selectAll,
];
const _styles = [
  _MenuAction.bold,
  _MenuAction.italic,
  _MenuAction.strike,
  _MenuAction.inlineCode,
  _MenuAction.link,
];
const _paragraphs = [
  _MenuAction.paragraph,
  _MenuAction.heading1,
  _MenuAction.heading2,
  _MenuAction.heading3,
  _MenuAction.bullets,
];
const _inserts = [
  _MenuAction.table,
  _MenuAction.code,
  _MenuAction.quote,
  _MenuAction.referenceHtml,
];
const _cells = [
  _MenuAction.rowAbove,
  _MenuAction.rowBelow,
  _MenuAction.columnLeft,
  _MenuAction.columnRight,
  _MenuAction.deleteRow,
  _MenuAction.deleteColumn,
];

class _EditorMenu extends StatefulWidget {
  const _EditorMenu({
    required this.strings,
    required this.anchor,
    required this.mobile,
    required this.hasSelection,
    required this.sourceMode,
    required this.onTouchMenuTop,
    required this.table,
    required this.fence,
    required this.canPreview,
    required this.enabled,
    required this.active,
    required this.clipboard,
  });

  final Strings strings;
  final Offset anchor;
  final bool mobile, sourceMode, hasSelection, table, fence, canPreview;
  final ValueChanged<double> onTouchMenuTop;
  final bool Function(_MenuAction) enabled;
  final bool Function(_MenuAction) active;
  final Future<bool> clipboard;

  @override
  State<_EditorMenu> createState() => _EditorMenuState();
}

class _EditorMenuState extends State<_EditorMenu> {
  _MenuGroup? _group;
  final _mainBounds = GlobalKey();
  final _subBounds = GlobalKey();
  Timer? _hoverSwitch;
  Offset? _hoverOrigin;
  bool _chosen = false;

  void _choose(_MenuAction action) {
    if (_chosen || ModalRoute.of(context)?.isCurrent != true) return;
    _chosen = true;
    Navigator.pop(context, action);
  }

  KeyEventResult _shortcut(FocusNode _, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed ||
        keyboard.isShiftPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final action = switch (event.logicalKey) {
      LogicalKeyboardKey.keyX => _MenuAction.cut,
      LogicalKeyboardKey.keyC => _MenuAction.copy,
      LogicalKeyboardKey.keyV => _MenuAction.paste,
      LogicalKeyboardKey.keyA => _MenuAction.selectAll,
      LogicalKeyboardKey.keyB => _MenuAction.bold,
      LogicalKeyboardKey.keyI => _MenuAction.italic,
      LogicalKeyboardKey.keyK => _MenuAction.link,
      _ => null,
    };
    if (action == null) return KeyEventResult.ignored;
    // Do not hand disabled commands or repeat events to the editor below.
    if (event is KeyDownEvent &&
        !widget.table &&
        (_clipboard.contains(action) ||
            (!widget.fence && !widget.sourceMode && widget.hasSelection)) &&
        widget.enabled(action)) {
      if (action == _MenuAction.paste) {
        widget.clipboard.then((available) {
          if (mounted && available) _choose(action);
        });
      } else {
        _choose(action);
      }
    }
    return KeyEventResult.handled;
  }

  Rect? _bounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  bool _movingToStackedSubmenu(Offset point) {
    final origin = _hoverOrigin;
    final main = _bounds(_mainBounds);
    final sub = _bounds(_subBounds);
    if (origin == null || main == null || sub == null) return false;
    final double edge;
    if (sub.bottom <= main.top) {
      edge = sub.bottom;
    } else if (sub.top >= main.bottom) {
      edge = sub.top;
    } else {
      return false;
    }
    if (edge == origin.dy) return false;
    final t = (point.dy - origin.dy) / (edge - origin.dy);
    if (t < 0 || t > 1) return false;
    final left = origin.dx + (sub.left - origin.dx) * t;
    final right = origin.dx + (sub.right - origin.dx) * t;
    return point.dx >= left - 8 && point.dx <= right + 8;
  }

  bool _paragraphTab = false;
  bool get mobile => widget.mobile;
  Strings get s => widget.strings;

  String _label(_MenuAction action) {
    final material = MaterialLocalizations.of(context);
    return switch (action) {
      _MenuAction.cut => material.cutButtonLabel,
      _MenuAction.copy => material.copyButtonLabel,
      _MenuAction.paste => material.pasteButtonLabel,
      _MenuAction.selectAll => material.selectAllButtonLabel,
      _MenuAction.previewHtml => s.runHtmlPreview,
      _MenuAction.codeLanguage => s.get('fenceLanguage'),
      _MenuAction.table => s.get('insertTable'),
      _MenuAction.code => s.get('insertCodeBlock'),
      _MenuAction.quote => s.get('insertQuote'),
      _MenuAction.referenceHtml => s.get('htmlReferenceTitle'),
      _ when action.tableAction != null => s.get(action.tableAction!.name),
      _ => s.get(switch (action) {
        _MenuAction.bold => 'editorMenuBold',
        _MenuAction.italic => 'editorMenuItalic',
        _MenuAction.strike => 'editorMenuStrike',
        _MenuAction.inlineCode => 'editorMenuInlineCode',
        _MenuAction.link => 'editorMenuLink',
        _MenuAction.paragraph => 'editorMenuText',
        _MenuAction.heading1 => 'editorMenuHeading1',
        _MenuAction.heading2 => 'editorMenuHeading2',
        _MenuAction.heading3 => 'editorMenuHeading3',
        _MenuAction.bullets => 'editorMenuBullets',
        _ => throw StateError('Missing editor menu label'),
      }),
    };
  }

  Widget _action(
    _MenuAction action, {
    bool grid = false,
    bool iconsOnly = false,
  }) {
    final name = _label(action);
    final shortcut = switch (action) {
      _MenuAction.cut => 'X',
      _MenuAction.copy => 'C',
      _MenuAction.paste => 'V',
      _MenuAction.selectAll => 'A',
      _MenuAction.bold => 'B',
      _MenuAction.italic => 'I',
      _MenuAction.link => 'K',
      _ => null,
    };
    final icon = switch (action) {
      _MenuAction.cut => Icons.content_cut,
      _MenuAction.copy => Icons.content_copy,
      _MenuAction.paste => Icons.content_paste,
      _MenuAction.selectAll => Icons.select_all,
      _MenuAction.bold => Icons.format_bold,
      _MenuAction.italic => Icons.format_italic,
      _MenuAction.strike => Icons.strikethrough_s,
      _MenuAction.inlineCode => Icons.code,
      _MenuAction.link => Icons.link,
      _MenuAction.paragraph => Icons.notes,
      _MenuAction.heading1 ||
      _MenuAction.heading2 ||
      _MenuAction.heading3 => Icons.title,
      _MenuAction.bullets => Icons.format_list_bulleted,
      _MenuAction.table => Icons.grid_on,
      _MenuAction.code || _MenuAction.codeLanguage => Icons.code,
      _MenuAction.quote => Icons.format_quote,
      _MenuAction.referenceHtml => Icons.html,
      _MenuAction.rowAbove => Icons.vertical_align_top,
      _MenuAction.rowBelow => Icons.vertical_align_bottom,
      _MenuAction.columnLeft => Icons.align_horizontal_left,
      _MenuAction.columnRight => Icons.align_horizontal_right,
      _MenuAction.deleteRow ||
      _MenuAction.deleteColumn => Icons.remove_circle_outline,
      _MenuAction.previewHtml => Icons.play_arrow_outlined,
    };
    final selected = widget.active(action);
    final colors = Theme.of(context).colorScheme;
    Widget button(bool enabled) => Semantics(
      label: iconsOnly ? name : null,
      selected: selected ? true : null,
      child: TextButton(
        key: ValueKey('editor-menu-${action.name}'),
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          foregroundColor:
              action == _MenuAction.deleteRow ||
                  action == _MenuAction.deleteColumn
              ? colors.error
              : colors.onSurface,
          backgroundColor: selected ? navSurface : null,
          minimumSize: Size(0, grid ? (mobile ? 58 : 42) : (mobile ? 48 : 34)),
          padding: EdgeInsets.symmetric(horizontal: grid ? 2 : 10, vertical: 4),
          tapTargetSize: mobile
              ? MaterialTapTargetSize.padded
              : MaterialTapTargetSize.shrinkWrap,
          textStyle: Theme.of(context).textTheme.bodyMedium,
        ),
        onPressed: enabled ? () => _choose(action) : null,
        child: grid
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (action.level case final int level when level > 0)
                    Text(
                      'H$level',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    )
                  else
                    Icon(icon, size: 20),
                  if (!iconsOnly) ...[
                    const SizedBox(height: 3),
                    Text(
                      name,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ],
              )
            : Row(
                children: [
                  Icon(icon, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(name)),
                  if (selected) const Icon(Icons.check, size: 15),
                ],
              ),
      ),
    );
    final child = action == _MenuAction.paste
        ? FutureBuilder<bool>(
            future: widget.clipboard,
            builder: (_, snapshot) => button(snapshot.data ?? false),
          )
        : button(widget.enabled(action));
    if (mobile) return child;
    return MouseRegion(
      onEnter: (event) {
        if (_movingToStackedSubmenu(event.position)) return;
        // Keep the submenu open when moving into its own action list.
        if (!_paragraphs.contains(action) && !_inserts.contains(action)) {
          _selectGroup(null);
        }
      },
      child: Tooltip(
        message: shortcut == null ? name : '$name  Ctrl+$shortcut',
        child: child,
      ),
    );
  }

  void _selectGroup(_MenuGroup? value) {
    if (value != _group) setState(() => _group = value);
  }

  Widget _grid(List<_MenuAction> actions, {bool iconsOnly = false}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final action in actions)
        Expanded(child: _action(action, grid: true, iconsOnly: iconsOnly)),
    ],
  );

  void _hoverGroup(_MenuGroup group, Offset point) {
    _hoverSwitch?.cancel();
    if (group != _group && _movingToStackedSubmenu(point)) {
      // Crossing a sibling on the way to a stacked submenu is harmless,
      // but resting on that sibling is an intentional switch.
      _hoverSwitch = Timer(const Duration(milliseconds: 220), () {
        _hoverOrigin = point;
        _selectGroup(group);
      });
      return;
    }
    if (group == _group) return;
    _hoverOrigin = point;
    _selectGroup(group);
  }

  @override
  void dispose() {
    _hoverSwitch?.cancel();
    super.dispose();
  }

  Widget _groupButton(_MenuGroup group) => MouseRegion(
    onEnter: (event) => _hoverGroup(group, event.position),
    onHover: (event) => _hoverGroup(group, event.position),
    onExit: (_) => _hoverSwitch?.cancel(),
    child: Builder(
      builder: (buttonContext) => TextButton(
        key: ValueKey('editor-menu-group-${group.name}'),
        style: TextButton.styleFrom(
          foregroundColor: ink,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          backgroundColor: _group == group ? navSurface : null,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () {
          _hoverSwitch?.cancel();
          final box = buttonContext.findRenderObject()! as RenderBox;
          _hoverOrigin = box.localToGlobal(box.size.center(Offset.zero));
          _selectGroup(group);
        },
        child: Row(
          children: [
            Icon(
              group == _MenuGroup.paragraph ? Icons.notes : Icons.add,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                s.get(
                  group == _MenuGroup.paragraph
                      ? 'editorMenuParagraph'
                      : 'htmlReferenceInsert',
                ),
              ),
            ),
            const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    ),
  );

  Widget _rule() => Divider(
    height: 9,
    indent: mobile ? 0 : 5,
    endIndent: mobile ? 0 : 5,
    color: line,
  );

  Widget _heading(String caption) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Text(caption, style: const TextStyle(fontWeight: FontWeight.w600)),
  );

  List<Widget> _body() => [
    if (widget.table) ...[
      if (mobile) _heading(s.get('insertTable')),
      for (var i = 0; i < _cells.length; i += mobile ? 2 : 1) ...[
        if (i == 2 || i == 4) _rule(),
        if (mobile)
          Row(
            children: [
              Expanded(child: _action(_cells[i])),
              Expanded(child: _action(_cells[i + 1])),
            ],
          )
        else
          _action(_cells[i]),
      ],
    ] else ...[
      _grid(_clipboard),
      if (!widget.sourceMode) _rule(),
      if (widget.sourceMode)
        const SizedBox.shrink()
      else if (widget.fence) ...[
        _action(_MenuAction.codeLanguage),
        if (widget.canPreview) _action(_MenuAction.previewHtml),
      ] else if (!mobile) ...[
        if (widget.hasSelection) ...[_grid(_styles, iconsOnly: true), _rule()],
        _groupButton(_MenuGroup.paragraph),
        _groupButton(_MenuGroup.insert),
      ] else ...[
        if (widget.hasSelection)
          Row(
            children: [
              TextButton(
                style: TextButton.styleFrom(
                  backgroundColor: !_paragraphTab ? navSurface : null,
                ),
                onPressed: () => setState(() => _paragraphTab = false),
                child: Text(s.get('editorMenuStyles')),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  backgroundColor: _paragraphTab ? navSurface : null,
                ),
                onPressed: () => setState(() => _paragraphTab = true),
                child: Text(s.get('editorMenuParagraph')),
              ),
            ],
          )
        else
          _heading(s.get('editorMenuParagraph')),
        _grid(widget.hasSelection && !_paragraphTab ? _styles : _paragraphs),
        _rule(),
        _heading(s.get('htmlReferenceInsert')),
        _grid(_inserts),
      ],
    ],
  ];

  Widget _surface(List<Widget> children, {Key? key}) => Material(
    key: key,
    color: Colors.white,
    elevation: mobile ? 0 : 7,
    borderRadius: BorderRadius.circular(8),
    clipBehavior: Clip.antiAlias,
    child: SingleChildScrollView(
      primary: false,
      padding: EdgeInsets.fromLTRB(
        mobile ? 14 : 6,
        mobile ? 0 : 6,
        mobile ? 14 : 6,
        mobile ? 12 : 6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (mobile) {
      final animation = ModalRoute.of(context)!.animation!;
      return AnimatedBuilder(
        animation: animation,
        builder: (_, child) {
          if (animation.isCompleted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
              context.visitAncestorElements((element) {
                if (element.widget is! BottomSheet) return true;
                final box = element.findRenderObject();
                if (box is RenderBox && box.hasSize) {
                  widget.onTouchMenuTop(box.localToGlobal(Offset.zero).dy);
                }
                return false;
              });
            });
          }
          return child!;
        },
        child: SafeArea(
          top: false,
          child: _surface(_body(), key: const ValueKey('editor-touch-menu')),
        ),
      );
    }
    return Focus(
      autofocus: true,
      onKeyEvent: _shortcut,
      child: CustomMultiChildLayout(
        delegate: _EditorMenuLayout(widget.anchor, _group),
        children: [
          LayoutId(
            id: _MenuPanel.main,
            child: KeyedSubtree(
              key: _mainBounds,
              child: _surface(
                _body(),
                key: const ValueKey('editor-desktop-menu'),
              ),
            ),
          ),
          if (_group case final group?)
            LayoutId(
              id: _MenuPanel.submenu,
              child: MouseRegion(
                key: _subBounds,
                onEnter: (_) {
                  _hoverSwitch?.cancel();
                  _hoverOrigin = null;
                },
                child: _surface([
                  for (final action
                      in group == _MenuGroup.insert
                          ? _inserts
                          : _paragraphs) ...[
                    if (action == _MenuAction.referenceHtml ||
                        action == _MenuAction.bullets)
                      _rule(),
                    _action(action),
                  ],
                ], key: const ValueKey('editor-desktop-submenu')),
              ),
            ),
        ],
      ),
    );
  }
}

class _EditorMenuLayout extends MultiChildLayoutDelegate {
  _EditorMenuLayout(this.anchor, this.group);
  final Offset anchor;
  final _MenuGroup? group;

  @override
  void performLayout(Size size) {
    const edge = 6.0, gap = 2.0;
    final availableWidth = math.max(0.0, size.width - edge * 2);
    final availableHeight = math.max(0.0, size.height - edge * 2);
    final mainWidth = math.min(228.0, availableWidth);
    final subWidth = math.min(182.0, availableWidth);
    final x = (anchor.dx + 2).clamp(edge, edge + availableWidth - mainWidth);
    final rightFits = x + mainWidth + gap + subWidth <= size.width - edge;
    final leftFits = x - gap - subWidth >= edge;
    final stacked = group != null && !rightFits && !leftFits;
    final main = layoutChild(
      _MenuPanel.main,
      BoxConstraints.tightFor(
        width: mainWidth,
      ).copyWith(maxHeight: stacked ? availableHeight * .60 : availableHeight),
    );
    final y = (anchor.dy + 5).clamp(edge, edge + availableHeight - main.height);
    positionChild(_MenuPanel.main, Offset(x, y));
    if (!hasChild(_MenuPanel.submenu)) return;
    final above = math.max(0.0, y - edge - gap);
    final below = math.max(0.0, size.height - edge - y - main.height - gap);
    final up = above > below;
    final sub = layoutChild(
      _MenuPanel.submenu,
      BoxConstraints.tightFor(
        width: subWidth,
      ).copyWith(maxHeight: stacked ? (up ? above : below) : availableHeight),
    );
    positionChild(
      _MenuPanel.submenu,
      stacked
          ? Offset(
              (x + mainWidth - subWidth).clamp(
                edge,
                edge + availableWidth - subWidth,
              ),
              up ? y - gap - sub.height : y + main.height + gap,
            )
          : Offset(
              rightFits ? x + mainWidth + gap : x - gap - subWidth,
              (y + main.height - (group == _MenuGroup.paragraph ? 78 : 42))
                  .clamp(edge, edge + availableHeight - sub.height),
            ),
    );
  }

  @override
  bool shouldRelayout(_EditorMenuLayout old) =>
      old.anchor != anchor || old.group != group;
}
