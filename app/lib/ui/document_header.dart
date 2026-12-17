part of '../main.dart';

class _DocumentHeader extends StatefulWidget {
  const _DocumentHeader({
    super.key,
    required this.strings,
    required this.initialQuery,
    required this.onSearch,
    required this.onImport,
    this.dismissDrawer,
  });

  final Strings strings;
  final String initialQuery;
  final ValueChanged<String> onSearch;
  final VoidCallback? onImport;
  final bool Function()? dismissDrawer;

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

  void openSearch({bool selectQuery = false}) {
    setState(() => searching = true);
    inputFocus.requestFocus();
    if (selectQuery) {
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
    }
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
                              ?.copyWith(
                                fontSize: 25,
                                fontWeight: FontWeight.bold,
                                letterSpacing: -.6,
                              ),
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
                              const SingleActivator(
                                LogicalKeyboardKey.escape,
                              ): () {
                                if (widget.dismissDrawer?.call() != true) {
                                  closeSearch();
                                }
                              },
                            },
                            child: TextField(
                              controller: controller,
                              focusNode: inputFocus,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => inputFocus.unfocus(),
                              onChanged: widget.onSearch,
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.search, size: 21),
                                hintText: s.get('search'),
                                hintStyle: TextStyle(
                                  color:
                                      Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? context.secondaryText
                                      : const Color(0xff777777),
                                ),
                                isDense: true,
                                filled: true,
                                fillColor: context.panelColor,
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
          style: IconButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.onPrimary,
            disabledForegroundColor: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: .38),
            fixedSize: const Size.square(44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(11),
            ),
          ),
          tooltip: s.get(searching ? 'confirmSearch' : 'importTitle'),
          icon: Icon(searching ? Icons.check : Icons.add),
          onPressed: searching ? inputFocus.unfocus : widget.onImport,
        ),
      ],
    );
  }
}

class _BranchIcon extends StatelessWidget {
  const _BranchIcon();
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(21),
    painter: _BranchPainter(context.secondaryText),
  );
}

class _BranchPainter extends CustomPainter {
  const _BranchPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    for (final center in const [Offset(6, 5), Offset(6, 19), Offset(18, 5)]) {
      canvas.drawCircle(center, 2, pen);
    }
    canvas.drawLine(const Offset(6, 7), const Offset(6, 17), pen);
    canvas.drawPath(
      Path()
        ..moveTo(18, 7)
        ..lineTo(18, 9)
        ..quadraticBezierTo(18, 13, 13, 13)
        ..lineTo(6, 13),
      pen,
    );
  }

  @override
  bool shouldRepaint(_BranchPainter oldDelegate) => oldDelegate.color != color;
}
