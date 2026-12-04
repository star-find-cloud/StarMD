import 'dart:math' as math;

import 'package:flark_flutter/flark_flutter_legacy.dart' show FencePreview;
import 'package:flutter/material.dart';
import 'package:mermaid_core/mermaid_core.dart' as core;
import 'package:mermaid_flutter/mermaid_flutter.dart';

import '../l10n/strings.dart';

class MermaidPreview {
  MermaidPreview(this.strings);
  final Strings strings;
  static const _renderer = core.Mermaid(measurer: FlutterTextMeasurer());

  FencePreview? build(String language, String source) {
    if (language != 'mermaid') return null;
    if (source.trim().isNotEmpty) {
      try {
        final scene = _renderer.render(source);
        final size = Size(scene.size.width, scene.size.height);
        if (size.isFinite && !size.isEmpty) {
          return (size: size, painter: ScenePainter(scene));
        }
      } catch (_) {
        // An incomplete or unsupported diagram is still editable source.
      }
    }
    final label = strings.get(
      source.trim().isEmpty ? 'mermaidEmpty' : 'mermaidInvalid',
    );
    final painter = _PreviewMessage(label);
    return (size: painter.size, painter: painter);
  }
}

/// The same vector scene as the inline preview, fitted to the initial viewport.
class MermaidViewer extends StatelessWidget {
  const MermaidViewer({super.key, required this.preview});
  final FencePreview preview;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Mermaid')),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, bounds) {
          if (bounds.biggest.isEmpty) return const SizedBox.shrink();
          // Even a very wide diagram can zoom back past its natural text size.
          final naturalScale = math.max(
            preview.size.width / bounds.maxWidth,
            preview.size.height / bounds.maxHeight,
          );
          return InteractiveViewer(
            minScale: 1,
            maxScale: math.max(8.0, naturalScale * 2),
            child: Center(
              child: Semantics(
                button: true,
                label: MaterialLocalizations.of(context).backButtonTooltip,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).maybePop();
                    }
                  },
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox.fromSize(
                      size: preview.size,
                      child: CustomPaint(painter: preview.painter),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _PreviewMessage extends CustomPainter {
  _PreviewMessage(this.label);
  final String label;

  TextPainter _layout() => TextPainter(
    text: TextSpan(
      text: label,
      style: const TextStyle(color: Color(0xff555555), fontSize: 14),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 400);

  Size get size {
    final text = _layout();
    final result = text.size;
    text.dispose();
    return result;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final text = _layout();
    text.paint(canvas, Offset.zero);
    text.dispose();
  }

  @override
  bool shouldRepaint(_PreviewMessage oldDelegate) => label != oldDelegate.label;
}
