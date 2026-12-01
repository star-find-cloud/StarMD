import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'strings.dart';

const _type = TextStyle(fontFamily: 'monospace', fontSize: 14, height: 1.4);

class MergeResultInput extends StatefulWidget {
  const MergeResultInput({
    super.key,
    required this.value,
    required this.onEdit,
  });
  final String? value;
  final ValueChanged<String> onEdit;
  @override
  State<MergeResultInput> createState() => _ResultState();
}

class _ResultState extends State<MergeResultInput> {
  late final controller = TextEditingController(text: widget.value);
  @override
  void didUpdateWidget(MergeResultInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = widget.value ?? '';
    if (controller.text != text) {
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(
          offset: controller.selection.extentOffset.clamp(0, text.length),
        ),
      );
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    onChanged: widget.onEdit,
    style: _type,
    maxLines: null,
    decoration: InputDecoration(
      labelText: MergeStrings.of(context).result,
      hintText: widget.value == null ? MergeStrings.of(context).missing : null,
      border: const OutlineInputBorder(),
    ),
  );
}

class MergeSide extends StatelessWidget {
  const MergeSide({
    super.key,
    required this.label,
    required this.text,
    required this.base,
  });
  final String label;
  final String? text, base;
  @override
  Widget build(BuildContext context) {
    final content = text;
    final spans = <TextSpan>[];
    if (content == null || content.isEmpty) {
      spans.add(
        TextSpan(
          text: content == null
              ? MergeStrings.of(context).missing
              : MergeStrings.of(context).empty,
        ),
      );
    } else {
      final before = (base ?? '').characters.toList();
      final after = content.characters.toList();
      final length = math.min(before.length, after.length);
      int start = 0, suffix = 0;
      while (start < length && before[start] == after[start]) {
        start++;
      }
      while (suffix < length - start &&
          before[before.length - 1 - suffix] ==
              after[after.length - 1 - suffix]) {
        suffix++;
      }
      spans.addAll([
        TextSpan(text: after.take(start).join()),
        TextSpan(
          text: after.sublist(start, after.length - suffix).join(),
          style: const TextStyle(backgroundColor: Color(0xffffe7ad)),
        ),
        TextSpan(text: after.skip(after.length - suffix).join()),
      ]);
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      color: const Color(0xfff1f3f6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          SelectableText.rich(TextSpan(style: _type, children: spans)),
        ],
      ),
    );
  }
}

/// Connect actual rendered cell bottoms; a shorter cell's spacer is layout only.
class MergeConnections extends SingleChildRenderObjectWidget {
  const MergeConnections({
    super.key,
    required super.child,
    required this.enabled,
  });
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
      ..color = const Color(0xffb88729)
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
