import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';

const ink = Color(0xff171717);
const muted = Color(0xff525252);
const line = Color(0xffdddddd);
const navSurface = Color(0xfff5f5f5);

extension StarPalette on BuildContext {
  Color get foreground => Theme.of(this).brightness == Brightness.dark
      ? Theme.of(this).colorScheme.onSurface
      : ink;
  Color get secondaryText => Theme.of(this).brightness == Brightness.dark
      ? Theme.of(this).colorScheme.onSurfaceVariant
      : muted;
  Color get ruleColor => Theme.of(this).brightness == Brightness.dark
      ? Theme.of(this).dividerColor
      : line;
  Color get panelColor => Theme.of(this).brightness == Brightness.dark
      ? Theme.of(this).colorScheme.surfaceContainerLow
      : navSurface;
  Color get surfaceColor => Theme.of(this).colorScheme.surface;
  Color get documentFindAccent => Theme.of(this).brightness == Brightness.dark
      ? const Color(0xff91ded5)
      : const Color(0xff086761);
  Color get documentFindMatch => Theme.of(this).brightness == Brightness.dark
      ? const Color(0xff5d4b22)
      : const Color(0xffffeb9d);
  Color get documentFindCurrent => Theme.of(this).brightness == Brightness.dark
      ? const Color(0xff854c23)
      : const Color(0xffffb347);
}

/// Neutral white floating surfaces remain readable over the dark workspace.
ThemeData workspaceFloatingTheme(BuildContext context) {
  final host = Theme.of(context);
  final light = ThemeData(
    platform: host.platform,
    fontFamily: host.textTheme.bodyLarge?.fontFamily,
    colorScheme: ColorScheme.fromSeed(seedColor: ink).copyWith(
      primary: ink,
      onPrimary: Colors.white,
      surface: Colors.white,
      onSurface: ink,
      surfaceTint: Colors.transparent,
    ),
  );
  return light.copyWith(
    dialogTheme: const DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
    ),
  );
}

/// Colors for the repository changes page in the current application theme.
class GitDiffPalette {
  const GitDiffPalette._(this._dark);
  static const panel = GitDiffPalette._(false);

  factory GitDiffPalette.of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const GitDiffPalette._(true)
      : panel;

  final bool _dark;

  Color get ink => _color(0xff171717, 0xffededed);
  Color get secondary => _color(0xff525252, 0xffcccccc);
  Color get muted => _color(0xff6b6b6b, 0xffb0b0b0);
  Color get rule => _color(0xffdddddd, 0xff424242);
  Color get hairline => _color(0xffededed, 0xff363636);
  Color get paper => _color(0xffffffff, 0xff212121);
  Color get page => _color(0xfff7f7f7, 0xff151515);
  Color get soft => _color(0xfff3f3f3, 0xff303030);
  Color get quiet => _color(0xffe9e9e9, 0xff363636);
  Color get track => _color(0xffbdbdbd, 0xff757575);
  Color get accent => _dark ? Colors.white : Colors.black;
  Color get onAccent => _dark ? Colors.black : Colors.white;
  Color get remoteSwitch => _color(0xff414141, 0xff555555);
  Color get onRemoteSwitch => Colors.white;
  Color get red => _color(0xffb63547, 0xffff9fa9);
  Color get redFill => _color(0xfffff0f1, 0xff3f262f);
  Color get redMark => _color(0xffffc9cf, 0xff773843);
  Color get redBar => _color(0xffeb6572, 0xfff27682);
  Color get green => _color(0xff08734d, 0xff81e3b4);
  Color get greenFill => _color(0xffe6f9f0, 0xff18392f);
  Color get greenMark => _color(0xffacebce, 0xff226748);
  Color get greenBar => _color(0xff32b47e, 0xff46ce98);
  Color get artEdge => _color(0xff999999, 0xffaaaaaa);
  Color get artFront => _color(0xffe4e4e4, 0xff484848);
  Color get artBack => _color(0xffcccccc, 0xff383838);
  Color get artSpark => _color(0xff858585, 0xffbcbcbc);
  Color get shadow => const Color(0x0a000000);

  Color _color(int light, int dark) => Color(_dark ? dark : light);
}

// White modal surfaces need their own foreground, field and button colors.
ThemeData panelTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.light) return theme;
  return ThemeData(
    platform: theme.platform,
    fontFamily: theme.textTheme.bodyMedium?.fontFamily,
    colorScheme: const ColorScheme.light(
      primary: Colors.black,
      surface: Colors.white,
      surfaceTint: Colors.transparent,
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
    ),
  );
}

Future<T?> showPanelDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Future<void>? cancelled,
}) {
  Widget panel(BuildContext ctx) => Theme(
    data: panelTheme(ctx),
    child: Builder(builder: builder),
  );
  if (cancelled == null) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: panel,
    );
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    builder: panel,
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
  );
  // A late cancellation must never pop a subsequently opened dialog.
  cancelled.then((_) {
    if (route.isActive) navigator.removeRoute(route);
  });
  return navigator.push(route);
}

/// Present the same choices with the platform's modal placement.
Future<T?> showActionPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final theme = panelTheme(context);
  if (theme.platform != TargetPlatform.android &&
      theme.platform != TargetPlatform.iOS) {
    return showPanelDialog<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    );
  }
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black54,
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 240),
    transitionBuilder: (_, animation, _, child) => SlideTransition(
      position: Tween(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
    pageBuilder: (_, _, _) => SafeArea(
      child: Theme(
        data: theme.copyWith(
          dialogTheme: theme.dialogTheme.copyWith(
            alignment: Alignment.bottomCenter,
            insetPadding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: double.infinity),
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
          ),
        ),
        child: Builder(builder: builder),
      ),
    ),
  );
}

class PrototypePanel extends StatelessWidget {
  const PrototypePanel({
    super.key,
    required this.child,
    this.radius = 14,
    this.padding = const EdgeInsets.all(12),
    this.color,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color ?? context.surfaceColor,
      border: Border.all(color: context.ruleColor),
      borderRadius: BorderRadius.circular(radius),
    ),
    child: child,
  );
}

class PrototypeSegments extends StatelessWidget {
  const PrototypeSegments({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelect,
    this.icons,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;
  final List<IconData>? icons;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(24),
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xff858585)),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++)
            Semantics(
              selected: selected == i,
              button: true,
              child: InkWell(
                onTap: () => onSelect(i),
                child: Container(
                  constraints: const BoxConstraints(
                    minHeight: 44,
                    minWidth: 46,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: selected == i
                        ? context.foreground
                        : Colors.transparent,
                    border: i == 0
                        ? null
                        : const Border(
                            left: BorderSide(color: Color(0xff858585)),
                          ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icons != null) ...[
                        Icon(
                          icons![i],
                          size: 18,
                          color: selected == i
                              ? context.surfaceColor
                              : context.foreground,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: selected == i
                              ? context.surfaceColor
                              : context.foreground,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class PrototypeNavigation extends StatefulWidget {
  const PrototypeNavigation({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelect,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;
  @override
  State<PrototypeNavigation> createState() => _NavigationState();
}

const _motionDuration = Duration(milliseconds: 200);

class _NavigationState extends State<PrototypeNavigation>
    with SingleTickerProviderStateMixin {
  late final motion = AnimationController(
    vsync: this,
    duration: _motionDuration,
    value: 1,
  );
  late double startLeft = widget.selected.toDouble(), startRight = startLeft;
  (double, double) edges(double end) {
    final t = const Cubic(.45, 0, .25, 1).transform(motion.value);
    final midpointLeft = math.min(startLeft, end),
        midpointRight = math.max(startRight, end);
    if (t < .55) {
      return (
        ui.lerpDouble(startLeft, midpointLeft, t / .55)!,
        ui.lerpDouble(startRight, midpointRight, t / .55)!,
      );
    }
    return (
      ui.lerpDouble(midpointLeft, end, (t - .55) / .45)!,
      ui.lerpDouble(midpointRight, end, (t - .55) / .45)!,
    );
  }

  @override
  void didUpdateWidget(PrototypeNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    final (left, right) = edges(oldWidget.selected.toDouble());
    startLeft = left;
    startRight = right;
    if (MediaQuery.disableAnimationsOf(context)) {
      motion.value = 1;
    } else {
      motion.forward(from: 0);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) motion.value = 1;
  }

  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.surfaceColor,
      border: Border(top: BorderSide(color: context.ruleColor)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: LayoutBuilder(
              builder: (context, constraints) => AnimatedBuilder(
                animation: motion,
                builder: (context, _) {
                  final (l, r) = edges(widget.selected.toDouble());
                  final cell = constraints.maxWidth / 4;
                  final width = math.min(cell, 48.0);
                  return Stack(
                    children: [
                      PositionedDirectional(
                        start: (l + .5) * cell - width / 2,
                        top: 9,
                        width: (r - l) * cell + width,
                        height: 32,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: context.foreground,
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (var i = 0; i < 4; i++)
                            Expanded(
                              child: Semantics(
                                button: true,
                                selected: widget.selected == i,
                                child: InkWell(
                                  onTap: () => widget.onSelect(i),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 9,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 48,
                                          height: 32,
                                          alignment: Alignment.center,
                                          child: Icon(
                                            [
                                              Icons.description_outlined,
                                              Icons.account_tree_outlined,
                                              Icons.auto_awesome_outlined,
                                              Icons.person_outline,
                                            ][i],
                                            size: 22,
                                            color:
                                                i >= l - width / (2 * cell) &&
                                                    i <= r + width / (2 * cell)
                                                ? context.surfaceColor
                                                : context.secondaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          widget.labels[i],
                                          style: TextStyle(
                                            fontSize: 12,
                                            height: 1.2,
                                            fontWeight: widget.selected == i
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                            color: widget.selected == i
                                                ? context.foreground
                                                : context.secondaryText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _PaintedPage extends SingleChildRenderObjectWidget {
  const _PaintedPage({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _PaintedPageLayer();
}

class _PaintedPageLayer extends RenderRepaintBoundary {
  // A tap can invalidate paint before the next build. Use the layer that
  // actually appeared on screen, even if another paint is already scheduled.
  ui.Image? lastFrame(double ratio) {
    final painted = layer;
    if (painted is! OffsetLayer || !hasSize || size.isEmpty) return null;
    return painted.toImageSync(Offset.zero & size, pixelRatio: ratio);
  }
}

/// Keeps visited tabs mounted while revealing the destination page.
class RevealPage extends StatefulWidget {
  const RevealPage({
    super.key,
    required this.tab,
    required this.detail,
    required this.pages,
    required this.detailPage,
  });
  final int tab;
  final String? detail;
  final List<Widget Function()> pages;
  final Widget? detailPage;
  @override
  State<RevealPage> createState() => _RevealPageState();
}

class _RevealPageState extends State<RevealPage>
    with SingleTickerProviderStateMixin {
  final boundaryKey = GlobalKey();
  late final visited = <int>{widget.tab};
  late final motion =
      AnimationController(vsync: this, duration: _motionDuration, value: 1)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && outgoing != null) {
            setState(clearFrame);
          }
        });
  ui.Image? outgoing;
  bool forward = true;

  void clearFrame() {
    outgoing?.dispose();
    outgoing = null;
  }

  @override
  void didUpdateWidget(RevealPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab == widget.tab && oldWidget.detail == widget.detail) {
      return;
    }
    visited.add(widget.tab);
    forward = oldWidget.tab != widget.tab
        ? widget.tab > oldWidget.tab
        : widget.detail != null;
    if (MediaQuery.disableAnimationsOf(context)) return;
    final boundary =
        boundaryKey.currentContext?.findRenderObject() as _PaintedPageLayer?;
    final frame = boundary?.lastFrame(
      math.min(2, MediaQuery.devicePixelRatioOf(context)),
    );
    if (frame == null) return;
    clearFrame();
    outgoing = frame;
    motion.forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) motion.value = 1;
  }

  @override
  void dispose() {
    motion.dispose();
    clearFrame();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.detailPage == null ? widget.tab : widget.pages.length;
    final content = Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < widget.pages.length; i++)
            if (visited.contains(i))
              Offstage(
                key: ValueKey(i),
                offstage: i != active,
                child: TickerMode(
                  enabled: i == active,
                  child: ExcludeFocus(
                    excluding: i != active,
                    child: widget.pages[i](),
                  ),
                ),
              ),
          ?widget.detailPage,
        ],
      ),
    );
    return _PaintedPage(
      key: boundaryKey,
      child: AnimatedBuilder(
        animation: motion,
        child: content,
        builder: (context, child) {
          final progress = const Cubic(.22, 1, .36, 1).transform(motion.value);
          return Stack(
            fit: StackFit.expand,
            children: [
              if (outgoing != null)
                ExcludeSemantics(
                  child: RawImage(image: outgoing, fit: BoxFit.fill),
                ),
              ClipRRect(
                key: const ValueKey('page-reveal'),
                clipper: _RevealClip(progress, forward),
                child: child,
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RevealClip extends CustomClipper<RRect> {
  const _RevealClip(this.progress, this.forward);
  final double progress;
  final bool forward;
  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(
    Rect.fromLTWH(
      forward ? 0 : size.width * (1 - progress),
      0,
      size.width * progress,
      size.height,
    ),
    Radius.circular(18 * (1 - progress)),
  );
  @override
  bool shouldReclip(_RevealClip old) =>
      progress != old.progress || forward != old.forward;
}
