import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

typedef _Viewport = ({Rect bounds, int offset, int maxOffset});

/// Exposes the message viewport to Android's scroll capture and OEM scroll probes.
class ChatScrollView extends StatefulWidget {
  const ChatScrollView({
    super.key,
    required this.controller,
    required this.slivers,
  });

  final ScrollController controller;
  final List<Widget> slivers;

  @override
  State<ChatScrollView> createState() => ChatScrollViewState();
}

class ChatScrollViewState extends State<ChatScrollView> {
  static const _channel = MethodChannel('starmd/chat_scroll_capture');
  static ChatScrollViewState? _owner;
  // The native target outlives a conversation switch, including when the new
  // state takes ownership before the previous one is disposed.
  static _Viewport? _published;
  final _boundary = GlobalKey();
  bool _syncScheduled = false;
  double? _origin;
  int _generation = 0;
  bool get capturing => _origin != null;
  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    if (_android) {
      _owner = this;
      _channel.setMethodCallHandler(_handle);
    }
  }

  @override
  void dispose() {
    ++_generation;
    if (_owner == this) {
      _publish(null);
      _owner = null;
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  // Some screenshot services inspect native views without asking Flutter to
  // start a capture. All coordinates and scroll distances are physical pixels.
  void _publish(_Viewport? viewport) {
    final previous = _published;
    if (viewport == previous) return;
    _published = viewport;
    if (viewport != null &&
        previous?.bounds == viewport.bounds &&
        previous?.maxOffset == viewport.maxOffset) {
      _channel.invokeMethod<void>('offset', viewport.offset);
      return;
    }
    _channel.invokeMethod<void>(
      'viewport',
      viewport == null
          ? null
          : {
              'bounds': [
                viewport.bounds.left.toInt(),
                viewport.bounds.top.toInt(),
                viewport.bounds.right.toInt(),
                viewport.bounds.bottom.toInt(),
              ],
              'offset': viewport.offset,
              'maxOffset': viewport.maxOffset,
            },
    );
  }

  // A screenshot service can check for progress while a swipe is still in
  // flight. Coalesce pointer updates to one position per rendered frame.
  void _scheduleSync() {
    if (_syncScheduled || capturing) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      _syncViewport();
    });
  }

  void _syncViewport() {
    if (_owner != this || capturing) return;
    final box = _visibleBoundary;
    if (box == null) return _publish(null);
    final ratio = View.of(context).devicePixelRatio;
    final offset = box.localToGlobal(Offset.zero) * ratio;
    final position = widget.controller.position;
    final range = position.maxScrollExtent - position.minScrollExtent;
    final maxOffset = (range * ratio).round();
    if (maxOffset == 0) return _publish(null);
    _publish((
      bounds: Rect.fromLTWH(
        offset.dx.roundToDouble(),
        offset.dy.roundToDouble(),
        (box.size.width * ratio).floorToDouble(),
        (box.size.height * ratio).floorToDouble(),
      ),
      offset: (position.extentBefore.clamp(0.0, range) * ratio).round(),
      maxOffset: maxOffset,
    ));
  }

  _TileRenderBox? get _visibleBoundary {
    if (!mounted ||
        !widget.controller.hasClients ||
        ModalRoute.of(context)?.isCurrent == false ||
        Scaffold.maybeOf(context)?.isDrawerOpen == true ||
        !TickerMode.valuesOf(context).enabled) {
      return null;
    }
    final position = widget.controller.position;
    if (!position.hasContentDimensions ||
        position.maxScrollExtent <= position.minScrollExtent) {
      return null;
    }
    final box = _boundary.currentContext?.findRenderObject() as _TileRenderBox?;
    return box != null && box.hasSize && !box.size.isEmpty ? box : null;
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method == 'end') {
      final generation = ++_generation;
      final origin = _origin;
      if (origin != null && widget.controller.hasClients) {
        final position = widget.controller.position;
        position.jumpTo(
          origin.clamp(position.minScrollExtent, position.maxScrollExtent),
        );
        await WidgetsBinding.instance.endOfFrame;
      }
      if (generation == _generation) {
        _origin = null;
        _syncViewport();
      }
      return null;
    }
    final box = _visibleBoundary;
    if (box == null) return null;
    final ratio = View.of(context).devicePixelRatio;
    final position = widget.controller.position;
    final width = (box.size.width * ratio).floor();
    final height = (box.size.height * ratio).floor();
    switch (call.method) {
      case 'scrollBy':
      case 'scrollTo':
        if (capturing) return false;
        final base = call.method == 'scrollTo'
            ? position.minScrollExtent
            : position.pixels;
        position.jumpTo(
          (base + (call.arguments as int) / ratio).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        return true;
      case 'start':
        ++_generation;
        _origin = position.pixels.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        position.jumpTo(_origin!);
        return true;
      case 'tile':
        final origin = _origin;
        if (origin == null) return null;
        final generation = ++_generation;
        final request = (call.arguments as List).cast<int>();
        final left = math.max(0, request[0]);
        final right = math.min(width, request[2]);
        if (left >= right || request[1] >= request[3]) return null;
        position.jumpTo(
          (origin + request[1] / ratio).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || generation != _generation || _visibleBoundary != box) {
          return null;
        }
        final delta = ((position.pixels - origin) * ratio).round();
        final top = math.max(delta, request[1]);
        final bottom = math.min(delta + height, request[3]);
        if (bottom <= top) return null;
        final bounds = Rect.fromLTRB(
          left / ratio,
          (top - delta) / ratio,
          right / ratio,
          (bottom - delta) / ratio,
        );
        final image = await box.renderTile(bounds, ratio);
        try {
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (bytes == null ||
              !mounted ||
              generation != _generation ||
              _visibleBoundary != box) {
            return null;
          }
          return {
            'area': [left, top, right, bottom],
            'width': image.width,
            'height': image.height,
            'rgba': bytes.buffer.asUint8List(
              bytes.offsetInBytes,
              bytes.lengthInBytes,
            ),
          };
        } finally {
          image.dispose();
        }
      default:
        throw MissingPluginException();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scrollView = CustomScrollView(
      controller: widget.controller,
      slivers: widget.slivers,
    );
    if (!_android) return scrollView;
    _scheduleSync();
    return _TileBoundary(
      key: _boundary,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            if (notification.depth == 0) _syncViewport();
            return false;
          },
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (notification) {
              if (notification.depth == 0) _scheduleSync();
              return false;
            },
            child: scrollView,
          ),
        ),
      ),
    );
  }
}

class _TileBoundary extends RepaintBoundary {
  const _TileBoundary({required super.key, required super.child});

  @override
  RenderRepaintBoundary createRenderObject(BuildContext context) =>
      _TileRenderBox();
}

class _TileRenderBox extends RenderRepaintBoundary {
  Future<ui.Image> renderTile(Rect bounds, double ratio) =>
      (layer! as OffsetLayer).toImage(bounds, pixelRatio: ratio);
}
