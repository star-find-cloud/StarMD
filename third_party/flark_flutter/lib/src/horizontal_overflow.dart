part of 'surface.dart';

/// Column widths are shared by the header and every body row.
class _ColumnLayout {
  _ColumnLayout(
    int count,
    double available,
    double padding,
    Map<int, double>? minimums,
  ) {
    final ordinary = math.max(24.0, available / count - 2 * padding);
    for (var i = 0; i < count; i++) {
      lefts.add(total);
      final width = math.max(ordinary, minimums?[i] ?? 0.0);
      widths.add(width);
      total += width + 2 * padding;
    }
  }
  final widths = <double>[], lefts = <double>[];
  double total = 0;
}

/// A table or an oversized inline code row has its own scroll position.
/// Move the geometry itself so hit tests and the caret use the painted origin.
class _HorizontalOverflow {
  _HorizontalOverflow(this.rows, this.track, this.contentWidth) {
    for (final row in rows) {
      row.overflow = this;
    }
  }
  final List<_RowLayout> rows;
  final Rect track;
  final double contentWidth;
  double offset = 0;
  double get maximum => contentWidth - track.width;
  Rect get thumb {
    final width = math.max(
      math.min(32.0, track.width / 2),
      track.width * track.width / contentWidth,
    );
    return Rect.fromLTWH(
      track.left + offset / maximum * (track.width - width),
      track.top,
      width,
      track.height,
    );
  }

  void scrollTo(double target) {
    final next = target.clamp(0.0, maximum);
    if (next == offset) return;
    final delta = Offset(offset - next, 0);
    offset = next;
    for (final row in rows) {
      row.origin += delta;
      row.rect = row.rect.shift(delta);
      row.blockRect = row.blockRect.shift(delta);
      row.images = [
        for (final image in row.images)
          (resource: image.resource, rect: image.rect.shift(delta)),
      ];
    }
  }

  void paint(Canvas canvas, Offset origin, Color color) {
    for (final (rect, alpha) in [(track, .10), (thumb, .58)]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect
              .shift(origin)
              .intersect(
                Rect.fromLTWH(
                  origin.dx + track.left,
                  origin.dy + track.top + 6,
                  track.width,
                  8,
                ),
              ),
          const Radius.circular(4),
        ),
        Paint()..color = color.withValues(alpha: alpha),
      );
    }
  }
}
