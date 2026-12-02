import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/model_config.dart';
import 'prototype_widgets.dart';

/// Anchors the provider filter and the configured models to the composer.
class ChatModelPicker extends StatefulWidget {
  const ChatModelPicker({
    super.key,
    required this.models,
    required this.selected,
    required this.connectionLabel,
    required this.onSelect,
    required this.configure,
  });

  final List<ModelConfig> models;
  final ModelConfig? selected;
  final String? connectionLabel;
  final ValueChanged<String> onSelect;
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
        : widget.selected?.provider;
    return MenuAnchor(
      style: const MenuStyle(
        alignment: AlignmentDirectional.topEnd,
        backgroundColor: WidgetStatePropertyAll(Colors.white),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
      ),
      menuChildren: [
        SizedBox(
          width: (viewport.width - 24).clamp(120, 340).toDouble(),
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
                              onSelected: (_) => setState(() => _provider = p),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                ],
                Flexible(
                  child: SingleChildScrollView(
                    key: ValueKey(provider),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final model in widget.models.where(
                          (m) => m.provider == provider,
                        ))
                          MenuItemButton(
                            key: ValueKey('chatModel:${model.id}'),
                            trailingIcon: model.id == widget.selected?.id
                                ? const Icon(Icons.check, size: 18)
                                : null,
                            onPressed: () => widget.onSelect(model.id),
                            child: Text(
                              [
                                model.name,
                                model.model,
                                if (model.id == widget.selected?.id &&
                                    widget.connectionLabel != null)
                                  widget.connectionLabel!,
                              ].join('\n'),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        MenuItemButton(
                          onPressed: widget.configure,
                          child: Text(s.get('models')),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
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
          message: widget.selected?.name ?? s.get('chatChooseModel'),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  widget.selected?.name ?? s.get('chatChooseModel'),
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
