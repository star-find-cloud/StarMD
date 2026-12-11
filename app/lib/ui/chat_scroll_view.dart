import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Exposes the message viewport to Android system scroll capture (API 31+).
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
  final _boundary = GlobalKey();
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
      _owner = null;
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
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
      if (generation == _generation) _origin = null;
      return null;
    }
    final box = _visibleBoundary;
    if (box == null) return null;
    final ratio = View.of(context).devicePixelRatio;
    final position = widget.controller.position;
    final width = (box.size.width * ratio).floor();
    final height = (box.size.height * ratio).floor();
    switch (call.method) {
      case 'search':
        final offset = box.localToGlobal(Offset.zero) * ratio;
        final left = offset.dx.round();
        final top = offset.dy.round();
        return [left, top, left + width, top + height];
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
    return _TileBoundary(
      key: _boundary,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: scrollView,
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
