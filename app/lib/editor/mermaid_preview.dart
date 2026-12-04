import 'package:flark_flutter/flark_flutter_legacy.dart' show FencePreview;
import 'package:flutter/widgets.dart';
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
