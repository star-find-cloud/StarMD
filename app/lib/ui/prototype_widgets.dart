import 'package:flutter/material.dart';

const ink = Color(0xff171717);
const muted = Color(0xff525252);
const line = Color(0xffdddddd);
const navSurface = Color(0xfff5f5f5);

/// Present the same choices with the platform's modal placement.
Future<T?> showActionPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final theme = Theme.of(context);
  if (theme.platform != TargetPlatform.android &&
      theme.platform != TargetPlatform.iOS) {
    return showDialog<T>(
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
    this.color = Colors.white,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: line),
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
                    color: selected == i ? ink : Colors.transparent,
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
                          color: selected == i ? Colors.white : ink,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: selected == i ? Colors.white : ink,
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

class PrototypeNavigation extends StatelessWidget {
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
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(top: BorderSide(color: line)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Row(
              children: [
                for (var i = 0; i < 4; i++)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: selected == i,
                      child: InkWell(
                        onTap: () => onSelect(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 48,
                                height: 32,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: selected == i
                                      ? ink
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Icon(
                                  [
                                    Icons.description_outlined,
                                    Icons.account_tree_outlined,
                                    Icons.auto_awesome_outlined,
                                    Icons.person_outline,
                                  ][i],
                                  size: 22,
                                  color: selected == i ? Colors.white : muted,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                labels[i],
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.2,
                                  fontWeight: selected == i
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                  color: selected == i ? ink : muted,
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
          ),
        ),
      ),
    ),
  );
}
