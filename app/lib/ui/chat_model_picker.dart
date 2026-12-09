import 'package:flutter/material.dart';

import 'dart:math' as math;

import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../models/model_catalog.dart';
import 'prototype_widgets.dart';

/// Anchors the provider filter and the configured models to the composer.
class ChatModelPicker extends StatefulWidget {
  const ChatModelPicker({
    super.key,
    required this.models,
    required this.selected,
    required this.onSelect,
    required this.effort,
    required this.metadata,
    required this.onEffort,
    required this.onCustom,
    required this.configure,
  });

  final List<ModelConfig> models;
  final ModelConfig? selected;
  final ValueChanged<ModelConfig> onSelect;
  final String? effort;
  final CatalogModel? metadata;
  final ValueChanged<String?> onEffort;
  final VoidCallback onCustom;
  final VoidCallback configure;

  @override
  State<ChatModelPicker> createState() => _ChatModelPickerState();
}

class _ChatModelPickerState extends State<ChatModelPicker> {
  ModelProvider? _provider;

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final viewport = MediaQuery.sizeOf(context);
    final providers = widget.models.map((model) => model.provider).toSet();
    final provider = providers.contains(_provider)
        ? _provider
        : widget.selected?.provider ?? providers.firstOrNull;
    final metadata = widget.metadata;
    final subscription = widget.selected?.chatGptSubscription == true;
    final catalogLevelsOnly =
        subscription && metadata?.levels.isNotEmpty == true;
    final effort =
        subscription &&
            (metadata?.thinking == false ||
                (catalogLevelsOnly &&
                    !metadata!.levels.contains(widget.effort)))
        ? null
        : widget.effort;
    final label = [
      widget.selected?.model ?? s.get('chatChooseModel'),
      if (effort != null) s.effortLabel(effort),
    ].join(' · ');
    final visibleModels = widget.models
        .where((m) => m.provider == provider)
        .toList();
    return MenuAnchor(
      style: const MenuStyle(
        alignment: AlignmentDirectional.topEnd,
        backgroundColor: WidgetStatePropertyAll(Colors.white),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
      ),
      menuChildren: [
        Theme(
          data: panelTheme(context),
          child: SizedBox(
            width: (viewport.width - 24).clamp(120, 340).toDouble(),
            height: math.min(
              viewport.height * .55,
              MediaQuery.textScalerOf(context)
                  .scale(190 + 48.0 * visibleModels.length),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: viewport.height * .55),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Text(
                      s.get('chatChooseModel'),
                      style: const TextStyle(color: muted),
                    ),
                  ),
                  if (providers.isNotEmpty) ...[
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          for (final p in providers)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: ChoiceChip(
                                label: Text(
                                  p.label.isEmpty
                                      ? s.get('chatCustomProvider')
                                      : p.label,
                                ),
                                selected: p == provider,
                                selectedColor: navSurface,
                                showCheckmark: false,
                                onSelected: (_) =>
                                    setState(() => _provider = p),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  Expanded(
                    child: CustomScrollView(
                      primary: false,
                      key: ValueKey(provider),
                      slivers: [
                        SliverList.list(
                          children: [
                            if (metadata != null &&
                                provider == widget.selected?.provider &&
                                metadata.thinking != false)
                              SubmenuButton(
                                menuStyle: const MenuStyle(
                                  backgroundColor: WidgetStatePropertyAll(
                                    Colors.white,
                                  ),
                                  surfaceTintColor: WidgetStatePropertyAll(
                                    Colors.transparent,
                                  ),
                                ),
                                menuChildren: [
                                  MenuItemButton(
                                    trailingIcon: effort == null
                                        ? const Icon(Icons.check, size: 16)
                                        : null,
                                    onPressed: () => widget.onEffort(null),
                                    child: Text(
                                      [
                                        s.get('effortDefault'),
                                        if (metadata.defaultLevel
                                            case final value?)
                                          s.effortLabel(value),
                                      ].join(' · '),
                                    ),
                                  ),
                                  for (final level in {
                                    ...metadata.levels,
                                    ?effort,
                                  })
                                    MenuItemButton(
                                      onPressed: () => widget.onEffort(level),
                                      trailingIcon: effort == level
                                          ? const Icon(Icons.check, size: 16)
                                          : null,
                                      child: Text(s.effortLabel(level)),
                                    ),
                                  if (!catalogLevelsOnly)
                                    MenuItemButton(
                                      onPressed: widget.onCustom,
                                      child: Text(s.get('effortCustom')),
                                    ),
                                ],
                                child: Text(s.get('effortTitle')),
                              ),
                          ],
                        ),
                        SliverList.builder(
                          itemCount: visibleModels.length,
                          itemBuilder: (_, index) {
                            final model = visibleModels[index];
                            return MenuItemButton(
                              key: ValueKey('chatModel:${model.fingerprint}'),
                              trailingIcon:
                                  model.fingerprint ==
                                      widget.selected?.fingerprint
                                  ? const Icon(Icons.check, size: 18)
                                  : null,
                              onPressed: () => widget.onSelect(model),
                              child: Text(
                                model.model,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          },
                        ),
                        SliverList.list(
                          children: [
                            MenuItemButton(
                              onPressed: widget.configure,
                              child: Text(s.get('models')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
      builder: (_, controller, _) => TextButton(
        key: const ValueKey('chatModel'),
        onPressed: () {
          if (controller.isOpen) {
            controller.close();
          } else {
            setState(() => _provider = widget.selected?.provider);
            controller.open();
          }
        },
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        ),
        child: Tooltip(
          message: label,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.expand_more, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}
