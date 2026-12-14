import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'prototype_widgets.dart';

class GitEmptyTray extends StatelessWidget {
  const GitEmptyTray({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(130, 90),
    painter: _TrayPainter(GitDiffPalette.of(context)),
  );
}

class GitMarkdownIcon extends StatelessWidget {
  const GitMarkdownIcon({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(26, 28),
    painter: _MarkdownPainter(GitDiffPalette.of(context).ink),
  );
}

class GitBranchIcon extends StatelessWidget {
  const GitBranchIcon({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(15, 15),
    painter: _BranchPainter(GitDiffPalette.of(context).accent),
  );
}

Paint _stroke(Color color, double width) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

class _MarkdownPainter extends CustomPainter {
  const _MarkdownPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Path()
      ..moveTo(5.5, 1.8)
      ..lineTo(15.3, 1.8)
      ..lineTo(22.5, 8.9)
      ..lineTo(22.5, 23.9)
      ..arcToPoint(const Offset(20.2, 26.2), radius: const Radius.circular(2.3))
      ..lineTo(5.5, 26.2)
      ..arcToPoint(const Offset(3.2, 23.9), radius: const Radius.circular(2.3))
      ..lineTo(3.2, 4.1)
      ..arcToPoint(const Offset(5.5, 1.8), radius: const Radius.circular(2.3))
      ..close();
    final detail = Path()
      ..moveTo(15, 2)
      ..lineTo(15, 7)
      ..arcToPoint(
        const Offset(17, 9),
        radius: const Radius.circular(2),
        clockwise: false,
      )
      ..lineTo(22, 9)
      ..moveTo(7, 20)
      ..lineTo(7, 14)
      ..lineTo(10, 18)
      ..lineTo(13, 14)
      ..lineTo(13, 20)
      ..moveTo(17.5, 14)
      ..lineTo(17.5, 20)
      ..moveTo(15.5, 18)
      ..lineTo(17.5, 20)
      ..lineTo(19.5, 18);
    final paint = _stroke(color, 1.5);
    canvas
      ..drawPath(outline, paint)
      ..drawPath(detail, paint);
  }

  @override
  bool shouldRepaint(_MarkdownPainter oldDelegate) =>
      color != oldDelegate.color;
}

class _BranchPainter extends CustomPainter {
  const _BranchPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final branch = Path()
      ..moveTo(6, 3)
      ..lineTo(6, 15)
      ..moveTo(7, 16)
      ..quadraticBezierTo(18, 16, 18, 7);
    final paint = _stroke(color, 2);
    canvas
      ..save()
      ..scale(15 / 24)
      ..drawPath(branch, paint)
      ..drawCircle(const Offset(6, 18), 3, paint)
      ..drawCircle(const Offset(18, 5), 3, paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_BranchPainter oldDelegate) => color != oldDelegate.color;
}

class _TrayPainter extends CustomPainter {
  const _TrayPainter(this.palette);

  final GitDiffPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = _stroke(palette.artEdge, 1.5);
    final fill = Paint();
    canvas.drawOval(
      const Rect.fromLTWH(23, 75.5, 84, 9),
      fill..color = palette.quiet,
    );

    final trail = Path()
      ..moveTo(16, 52)
      ..cubicTo(3, 38, 23, 28, 38, 34)
      ..moveTo(94, 28)
      ..cubicTo(117, 17, 130, 36, 111, 50);
    for (final metric in trail.computeMetrics()) {
      for (var offset = 0.0; offset < metric.length; offset += 7) {
        canvas.drawPath(metric.extractPath(offset, offset + 2), edge);
      }
    }

    final trayBack = Path()
      ..moveTo(30, 57)
      ..lineTo(42, 37)
      ..quadraticBezierTo(43, 35, 46, 35)
      ..lineTo(84, 35)
      ..quadraticBezierTo(87, 35, 88, 37)
      ..lineTo(100, 57)
      ..lineTo(100, 71)
      ..lineTo(30, 71)
      ..close();
    canvas
      ..drawPath(trayBack, fill..color = palette.artBack)
      ..drawPath(trayBack, edge);

    final paper = RRect.fromRectAndRadius(
      const Rect.fromLTWH(44, 14, 40, 50),
      const Radius.circular(5),
    );
    final writing = _stroke(palette.artBack, 2.5);
    canvas
      ..save()
      ..translate(63, 41)
      ..rotate(-math.pi / 18)
      ..translate(-63, -41)
      ..drawRRect(paper, fill..color = palette.paper)
      ..drawRRect(paper, edge)
      ..drawLine(const Offset(53, 26), const Offset(67, 26), writing)
      ..drawLine(const Offset(53, 33), const Offset(75, 33), writing)
      ..drawLine(const Offset(53, 40), const Offset(72, 40), writing)
      ..restore();

    final trayFront = Path()
      ..moveTo(30, 55)
      ..lineTo(49, 55)
      ..cubicTo(53, 55, 53, 64, 58, 64)
      ..lineTo(72, 64)
      ..cubicTo(77, 64, 77, 55, 81, 55)
      ..lineTo(100, 55)
      ..lineTo(100, 71)
      ..arcToPoint(const Offset(94, 77), radius: const Radius.circular(6))
      ..lineTo(36, 77)
      ..arcToPoint(const Offset(30, 71), radius: const Radius.circular(6))
      ..close();
    final highlight = Path()
      ..moveTo(35, 59)
      ..lineTo(35, 69)
      ..arcToPoint(
        const Offset(39, 73),
        radius: const Radius.circular(4),
        clockwise: false,
      )
      ..lineTo(89, 73);
    canvas
      ..drawPath(trayFront, fill..color = palette.artFront)
      ..drawPath(trayFront, edge)
      ..drawPath(highlight, _stroke(palette.paper.withValues(alpha: .6), 1.5));

    final sparkles = Path()
      ..moveTo(95, 7)
      ..quadraticBezierTo(96, 14, 102, 15)
      ..quadraticBezierTo(96, 16, 95, 23)
      ..quadraticBezierTo(94, 16, 88, 15)
      ..quadraticBezierTo(94, 14, 95, 7)
      ..close()
      ..moveTo(26, 21)
      ..lineTo(26, 29)
      ..moveTo(22, 25)
      ..lineTo(30, 25)
      ..moveTo(109, 59)
      ..lineTo(109, 65)
      ..moveTo(106, 62)
      ..lineTo(112, 62);
    canvas
      ..drawPath(sparkles, fill..color = palette.artSpark)
      ..drawPath(sparkles, _stroke(palette.artSpark, 1.5));
  }

  @override
  bool shouldRepaint(_TrayPainter oldDelegate) =>
      palette != oldDelegate.palette;
}
