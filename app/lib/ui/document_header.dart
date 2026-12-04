part of '../main.dart';

class _DocumentHeader extends StatefulWidget {
  const _DocumentHeader({
    super.key,
    required this.strings,
    required this.initialQuery,
    required this.onSearch,
    required this.onImport,
  });

  final Strings strings;
  final String initialQuery;
  final ValueChanged<String> onSearch;
  final VoidCallback? onImport;

  @override
  State<_DocumentHeader> createState() => _DocumentHeaderState();
}

class _DocumentHeaderState extends State<_DocumentHeader> {
  late bool searching = widget.initialQuery.isNotEmpty;
  late final controller = TextEditingController(text: widget.initialQuery);
  final inputFocus = FocusNode();
  final searchButtonFocus = FocusNode();

  @override
  void didUpdateWidget(_DocumentHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller.text != widget.initialQuery) {
      controller.text = widget.initialQuery;
      searching = controller.text.isNotEmpty;
    }
  }

  @override
  void dispose() {
    controller.dispose();
    inputFocus.dispose();
    searchButtonFocus.dispose();
    super.dispose();
  }

  void openSearch() {
    setState(() => searching = true);
    inputFocus.requestFocus();
  }

  void closeSearch() {
    setState(() => searching = false);
    controller.clear();
    widget.onSearch('');
    searchButtonFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              alignment: Alignment.centerRight,
              children: [
                if (!searching)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.get('documents'),
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        focusNode: searchButtonFocus,
                        tooltip: s.get('search'),
                        icon: const Icon(Icons.search),
                        onPressed: openSearch,
                      ),
                    ],
                  ),
                AnimatedSize(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.centerRight,
                  child: searching
                      ? SizedBox(
                          width: constraints.maxWidth,
                          child: CallbackShortcuts(
                            bindings: {
                              const SingleActivator(LogicalKeyboardKey.escape):
                                  closeSearch,
                            },
                            child: TextField(
                              controller: controller,
                              focusNode: inputFocus,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => inputFocus.unfocus(),
                              onChanged: widget.onSearch,
                              decoration: InputDecoration(
                                labelText: s.get('search'),
                                isDense: true,
                                filled: true,
                                fillColor: navSurface,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                suffixIcon: IconButton(
                                  tooltip: s.get('closeSearch'),
                                  icon: const Icon(Icons.close),
                                  onPressed: closeSearch,
                                ),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox(width: 0, height: 48),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton.filled(
          tooltip: s.get(searching ? 'confirmSearch' : 'importTitle'),
          icon: Icon(searching ? Icons.check : Icons.add),
          onPressed: searching ? inputFocus.unfocus : widget.onImport,
        ),
      ],
    );
  }
}
