import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../files/offline_html_session.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'offline_html_viewport.dart';

/// Native browsers receive an isolated URL and request bytes through a
/// read-only app-side channel. The page author gets no channel or handler.
class OfflineHtmlPage extends StatelessWidget {
  const OfflineHtmlPage({
    super.key,
    required this.references,
    required this.path,
    required this.current,
    this.blockedDependencies = false,
    this.approvedBytes,
  });

  final WorkspaceReferences references;
  final String path;
  final bool Function() current;
  final bool blockedDependencies;
  final Uint8List? approvedBytes;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(path)),
    body: SafeArea(
      child: OfflineHtmlSurface(
        references: references,
        path: path,
        current: current,
        blockedDependencies: blockedDependencies,
        approvedBytes: approvedBytes,
      ),
    ),
  );
}

/// Same runtime for a standalone route and for a clipped editor slot.
class OfflineHtmlSurface extends StatefulWidget {
  const OfflineHtmlSurface({
    super.key,
    required this.references,
    required this.path,
    required this.current,
    required this.blockedDependencies,
    this.approvedBytes,
    this.globalClip,
    this.visible = true,
    this.onDesktopViewport,
    this.desktopViewport,
  });

  final WorkspaceReferences references;
  final String path;
  final bool Function() current;
  final bool blockedDependencies;
  final Uint8List? approvedBytes;

  /// Logical pixels, null only for a standalone route.
  final Rect? globalClip;
  final bool visible;
  final ValueChanged<OfflineHtmlViewport>? onDesktopViewport;
  final OfflineHtmlViewport? desktopViewport;

  @override
  State<OfflineHtmlSurface> createState() => _OfflineHtmlSurfaceState();
}

class _OfflineHtmlSurfaceState extends State<OfflineHtmlSurface> {
  static const _platform = MethodChannel('starmd/offline-html');
  final _surface = GlobalKey();
  final _notices = <OfflineHtmlNotice>[];
  late final OfflineHtmlSession _session;
  late final MethodChannel _channel;
  late final String _id;
  (Rect, Rect?)? _bounds;
  bool _started = false;
  bool _ready = false;
  bool _failed = false;

  bool get _windows =>
      defaultTargetPlatform == TargetPlatform.windows && Platform.isWindows;
  bool get _android =>
      defaultTargetPlatform == TargetPlatform.android && Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    _session = OfflineHtmlSession(
      references: widget.references,
      path: widget.path,
      current: () => mounted && widget.current(),
      androidTransport: _android,
      approvedBytes: widget.approvedBytes,
      onNotice: (notice) {
        if (mounted) setState(() => _notices.add(notice));
      },
    );
    _id = _session.entry.host;
    _channel = MethodChannel('starmd/offline-html/$_id');
    _channel.setMethodCallHandler(_onBrowserMessage);
  }

  Future<Object?> _onBrowserMessage(MethodCall call) async {
    switch (call.method) {
      case 'request':
        final map = (call.arguments as Map).cast<String, Object?>();
        final response = await _session.respond(
          url: map['url'] as String,
          method: map['method'] as String,
          document: map['document'] == true,
        );
        return response.toMessage();
      case 'blocked':
        _session.reportBlocked();
      case 'ready':
        if (mounted) setState(() => _ready = true);
      case 'viewport':
        if (call.arguments case final Map<Object?, Object?> metrics
            when mounted && widget.onDesktopViewport != null) {
          final layout = OfflineHtmlViewport.desktop(metrics);
          if (layout != null) widget.onDesktopViewport!(layout);
        }
      case 'failed':
        if (mounted) _fail();
    }
    return null;
  }

  void _fail() {
    _session.close();
    setState(() => _failed = true);
    if (_windows && _started) unawaited(_closeWindows());
  }

  Future<void> _closeWindows() async {
    try {
      await _platform.invokeMethod<void>('close', {'id': _id});
    } on PlatformException {
      // The native view may already have been disposed with the app window.
    } on MissingPluginException {
      // No native surface was created.
    }
  }

  Future<void> _hideWindows() async {
    if (_bounds == null) return;
    _bounds = null;
    try {
      await _platform.invokeMethod<void>('hide', {'id': _id});
    } on PlatformException {
      if (mounted && !_failed) _fail();
    } on MissingPluginException {
      if (mounted && !_failed) _fail();
    }
  }

  Future<void> _positionWindows() async {
    if (!mounted || _failed) return;
    if (!widget.visible ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        !_session.active) {
      await _hideWindows();
      return;
    }
    final render = _surface.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.hasSize) return;
    final scale = View.of(context).devicePixelRatio;
    final origin = render.localToGlobal(Offset.zero) * scale;
    final rect = origin & (render.size * scale);
    final logicalClip = widget.globalClip;
    final clip = logicalClip == null
        ? null
        : rect
              .intersect(
                Rect.fromLTRB(
                  logicalClip.left * scale,
                  logicalClip.top * scale,
                  logicalClip.right * scale,
                  logicalClip.bottom * scale,
                ),
              )
              .shift(-rect.topLeft);
    if (rect.isEmpty || _bounds == (rect, clip)) return;
    if (clip?.isEmpty == true) {
      await _hideWindows();
      return;
    }
    _bounds = (rect, clip);
    final method = _started ? 'resize' : 'open';
    _started = true;
    try {
      await _platform.invokeMethod<void>(method, {
        'id': _id,
        'url': _session.entry.toString(),
        'left': rect.left.round(),
        'top': rect.top.round(),
        'width': rect.width.round(),
        'height': rect.height.round(),
        if (clip != null)
          'clip': {
            'left': clip.left.ceil(),
            'top': clip.top.ceil(),
            'right': clip.right.floor(),
            'bottom': clip.bottom.floor(),
          },
      });
    } on PlatformException {
      if (mounted && !_failed) _fail();
    } on MissingPluginException {
      if (mounted && !_failed) _fail();
    }
  }

  @override
  void dispose() {
    _session.close();
    _channel.setMethodCallHandler(null);
    if (_windows && _started) unawaited(_closeWindows());
    super.dispose();
  }

  static String _issueLabel(Strings strings, OfflineHtmlIssue issue) =>
      strings.get(switch (issue) {
        OfflineHtmlIssue.blocked => 'offlineHtmlBlocked',
        OfflineHtmlIssue.missing => 'projectReferenceMissing',
        OfflineHtmlIssue.unreadable => 'projectReferenceUnreadable',
        OfflineHtmlIssue.invalidHtml => 'error_htmlDependenciesUnparseable',
      });

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    if (!_windows && !_android) {
      return Center(child: Text(s.get('offlineHtmlUnavailable')));
    }
    final visible =
        widget.visible && (ModalRoute.of(context)?.isCurrent ?? true);
    if (_windows) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_positionWindows());
      });
    }
    return Offstage(
      offstage: !visible,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_notices.isNotEmpty || widget.blockedDependencies)
            SizedBox(
              height: 72,
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                children: [
                  if (widget.blockedDependencies &&
                      !_notices.any(
                        (item) => item.issue == OfflineHtmlIssue.blocked,
                      ))
                    Text(s.get('offlineHtmlBlocked')),
                  for (final item in _notices)
                    Text(
                      [
                        _issueLabel(s, item.issue),
                        if (item.path != null) item.path!,
                      ].join('  '),
                    ),
                ],
              ),
            ),
          Expanded(
            child: _failed || !_session.active
                ? Center(child: Text(s.get('offlineHtmlUnavailable')))
                : LayoutBuilder(
                    builder: (context, constraints) {
                      if (_windows) {
                        return KeyedSubtree(
                          key: _surface,
                          child: Center(
                            child: _ready
                                ? null
                                : const CircularProgressIndicator(),
                          ),
                        );
                      }
                      final available = math.max(1.0, constraints.maxWidth);
                      final width = math.max(
                        available,
                        widget.desktopViewport?.width ?? 0.0,
                      );
                      return ClipRect(
                        child: FittedBox(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            width: width,
                            height: constraints.maxHeight * width / available,
                            child: AndroidView(
                              viewType: 'starmd/offline-html',
                              creationParams: {
                                'id': _id,
                                'url': _session.entry.toString(),
                                'measureViewport':
                                    widget.onDesktopViewport != null,
                              },
                              creationParamsCodec: const StandardMessageCodec(),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
