part of 'merge_page.dart';

class _MergeSide extends StatelessWidget {
  const _MergeSide({
    required this.label,
    required this.text,
    required this.base,
    required this.firstLine,
    required this.strings,
  });
  final String label;
  final String? text, base;
  final int firstLine;
  final Strings strings;
  @override
  Widget build(BuildContext context) {
    final content = text;
    final spans = content == null || content.isEmpty
        ? <TextSpan>[]
        : [
            for (final diff in dmp.diff(base ?? '', content, checklines: false))
              if (diff.operation != dmp.DIFF_DELETE)
                TextSpan(
                  text: diff.text,
                  style: diff.operation == dmp.DIFF_INSERT
                      ? const TextStyle(
                          color: ink,
                          backgroundColor: Color(0xffffedba),
                        )
                      : null,
                ),
          ];
    final count = logicalLines(content ?? '').split('\n').length;
    return Container(
      width: double.infinity,
      color: context.panelColor,
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Text(
                  List.generate(count, (i) => '${firstLine + i}').join('\n'),
                  style: const TextStyle(color: Colors.grey, height: 1.5),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: content == null || content.isEmpty
                    ? Text(
                        strings.get(
                          content == null ? 'mergeMissing' : 'mergeEmpty',
                        ),
                      )
                    : SelectableText.rich(
                        TextSpan(children: spans),
                        style: const TextStyle(height: 1.5),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MergeInput extends StatefulWidget {
  const _MergeInput({
    super.key,
    required this.value,
    required this.label,
    required this.missing,
    required this.empty,
    required this.firstLine,
    required this.enabled,
    required this.onChanged,
  });
  final String? value;
  final String label, missing, empty;
  final int firstLine;
  final bool enabled;
  final ValueChanged<String> onChanged;
  @override
  State<_MergeInput> createState() => _MergeInputState();
}

class _MergeInputState extends State<_MergeInput> {
  late DocumentSession session;
  late SourceTextController controller;
  void bind() {
    session = DocumentSession(
      'result.md',
      widget.value ?? '',
      Uint8List(0),
      false,
    );
    controller = SourceTextController(session);
  }

  @override
  void initState() {
    super.initState();
    bind();
  }

  @override
  void didUpdateWidget(_MergeInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (session.text != (widget.value ?? '')) {
      controller.dispose();
      session.dispose();
      bind();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(top: 18, right: 6),
          child: Text(
            List.generate(
              logicalLines(widget.value ?? '').split('\n').length,
              (i) => '${widget.firstLine + i}',
            ).join('\n'),
            style: const TextStyle(color: Colors.grey, height: 1.5),
          ),
        ),
      ),
      Expanded(
        child: TextField(
          controller: controller,
          enabled: widget.enabled,
          maxLines: null,
          decoration: InputDecoration(
            labelText: widget.label,
            helperText: widget.value == null
                ? widget.missing
                : widget.value!.isEmpty
                ? widget.empty
                : null,
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) => widget.onChanged(session.text),
        ),
      ),
    ],
  );
}

class _FullResult extends StatefulWidget {
  const _FullResult({
    required this.value,
    required this.readOnly,
    required this.strings,
    this.markdown = false,
  });
  final String? value;
  final bool readOnly;
  final bool markdown;
  final Strings strings;
  @override
  State<_FullResult> createState() => _FullResultState();
}

class _FullResultState extends State<_FullResult> {
  late final session = DocumentSession(
    'result.md',
    widget.value ?? '',
    Uint8List(0),
    false,
  );
  late final controller = SourceTextController(session);
  @override
  void dispose() {
    controller.dispose();
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.strings.get(
        widget.markdown
            ? 'mergeMarkdownPreview'
            : widget.readOnly
            ? 'mergePreview'
            : 'mergeEditFull',
      ),
    ),
    content: SizedBox(
      width: 700,
      height: 400,
      child: widget.readOnly
          ? SingleChildScrollView(
              child: widget.markdown && widget.value != null
                  ? MarkdownBody(data: widget.value!, selectable: true)
                  : SelectableText(
                      widget.value ?? widget.strings.get('mergeMissing'),
                    ),
            )
          : TextField(
              controller: controller,
              expands: true,
              maxLines: null,
              minLines: null,
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.strings.get('cancel')),
      ),
      if (!widget.readOnly)
        FilledButton(
          onPressed: () => Navigator.pop(context, session.text),
          child: Text(widget.strings.get('confirm')),
        ),
    ],
  );
}

/// Connect actual rendered cell bottoms; a shorter cell's spacer is layout only.
class _MergeConnections extends SingleChildRenderObjectWidget {
  const _MergeConnections({required super.child, required this.enabled});
  final bool enabled;
  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _ConnectionBox(enabled);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant _ConnectionBox renderObject,
  ) {
    renderObject.enabled = enabled;
    renderObject.markNeedsPaint();
  }
}

class _ConnectionBox extends RenderProxyBox {
  _ConnectionBox(this.enabled);
  bool enabled;
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!enabled) return;
    final cells = (child as RenderFlex).getChildrenAsList();
    final paint = Paint()
      ..color = const Color(0xff888888)
      ..strokeWidth = 1.5;
    for (final i in [0, 2]) {
      final a = cells[i], b = cells[i + 2];
      final apos = (a.parentData! as FlexParentData).offset;
      final bpos = (b.parentData! as FlexParentData).offset;
      context.canvas.drawLine(
        offset + apos + a.size.bottomRight(Offset.zero),
        offset + bpos + b.size.bottomLeft(Offset.zero),
        paint,
      );
    }
  }
}
