import 'package:flutter/material.dart';

import 'prototype_widgets.dart';

/// Windows application destinations, in the same order as the bottom bar.
class DesktopWorkspaceNavigation extends StatelessWidget {
  const DesktopWorkspaceNavigation({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelect,
  });

  /// Localized labels for MD, Git, AI, and account, in that order.
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;

  static const _icons = [
    Icons.description_outlined,
    Icons.account_tree_outlined,
    Icons.auto_awesome_outlined,
    Icons.person_outline,
  ];

  @override
  Widget build(BuildContext context) => SizedBox(
    key: const ValueKey('desktop-navigation'),
    width: 62,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: context.panelColor,
        border: BorderDirectional(end: BorderSide(color: context.ruleColor)),
      ),
      child: SafeArea(
        left: false,
        right: false,
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: constraints.hasBoundedHeight
                    ? constraints.maxHeight
                    : 0,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var index = 0; index < 3; index++) ...[
                          _destination(context, index),
                          const SizedBox(height: 9),
                        ],
                      ],
                    ),
                    _destination(context, 3),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _destination(BuildContext context, int index) {
    final active = index == selected;
    final color = active ? context.surfaceColor : context.secondaryText;
    return Semantics(
      selected: active,
      button: true,
      label: labels[index],
      child: Tooltip(
        message: labels[index],
        excludeFromSemantics: true,
        child: Material(
          color: active ? context.foreground : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('desktop-tab:$index'),
            onTap: () => onSelect(index),
            child: SizedBox(
              width: 44,
              height: 53,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(_icons[index], size: 21, color: color),
                    const SizedBox(height: 2),
                    Flexible(
                      child: ExcludeSemantics(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            labels[index],
                            maxLines: 1,
                            style: TextStyle(
                              color: color,
                              fontSize: 11,
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.normal,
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
      ),
    );
  }
}
