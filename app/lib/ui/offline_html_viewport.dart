import 'dart:math' as math;

/// A desktop page's CSS viewport, independent of the visible scale.
class OfflineHtmlViewport {
  const OfflineHtmlViewport(this.width, this.height);

  final double width;
  final double height;

  /// Browser measurements use CSS pixels. An authored desktop viewport or a
  /// wider page-level layout counts, not the document's total scroll width.
  static OfflineHtmlViewport? desktop(Map<Object?, Object?> metrics) {
    double dimension(String key) => switch (metrics[key]) {
      final num n when n.isFinite && n > 0 => n.toDouble(),
      _ => 0,
    };
    final viewport = dimension('viewport');
    final authored = dimension('declaredWidth');
    final layout = dimension('layoutWidth');
    final width = math.max(
      authored >= 600 ? authored : 0.0,
      layout > viewport + 1 ? layout : 0.0,
    );
    if (viewport == 0 || width == 0) return null;
    final height = dimension('declaredHeight');
    return OfflineHtmlViewport(width, height > 0 ? height : width * 9 / 16);
  }

  double inlineHeight(double availableWidth) =>
      height * math.min(1.0, availableWidth / width);
}
