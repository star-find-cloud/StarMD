import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';

import '../l10n/html_preview_strings.dart';
import '../l10n/strings.dart';

/// Displays an immutable snapshot in the platform's Debug preview host.
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({
    super.key,
    required this.html,
    this.startHost = Process.start,
  });

  final String html;
  final Future<Process> Function(String executable, List<String> arguments)
  startHost;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  // loadDataWithBaseURL receives only this memory snapshot. It has no file base.
  static const _inlinePolicy =
      '<!doctype html><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta http-equiv="Content-Security-Policy" content="'
      "default-src 'none'; base-uri 'none'; form-action 'none'; "
      "script-src 'unsafe-inline'; style-src 'unsafe-inline'\">";
  AndroidInAppWebViewWidget? _androidView;
  Process? _host;
  bool _failed = false;

  Strings get _strings =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');

  @override
  void initState() {
    super.initState();
    if (kDebugMode && Platform.isAndroid) {
      _androidView = AndroidInAppWebViewWidget(
        AndroidInAppWebViewWidgetCreationParams(
          initialData: InAppWebViewInitialData(
            data: _inlinePolicy + widget.html,
            baseUrl: WebUri('about:blank'),
          ),
          initialSettings: InAppWebViewSettings(
            javaScriptEnabled: true,
            allowFileAccess: false,
            allowContentAccess: false,
            allowFileAccessFromFileURLs: false,
            allowUniversalAccessFromFileURLs: false,
            blockNetworkLoads: true,
            domStorageEnabled: false,
            databaseEnabled: false,
            geolocationEnabled: false,
            javaScriptCanOpenWindowsAutomatically: false,
            supportMultipleWindows: true,
            useShouldOverrideUrlLoading: true,
            safeBrowsingEnabled: true,
          ),
          shouldOverrideUrlLoading: (_, _) async =>
              NavigationActionPolicy.CANCEL,
          onCreateWindow: (_, _) async => false,
          onPermissionRequest: (_, _) async =>
              PermissionResponse(action: PermissionResponseAction.DENY),
          onReceivedError: (_, request, _) {
            if (mounted && request.isForMainFrame == true) {
              setState(() => _failed = true);
            }
          },
        ),
      );
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _open();
    });
  }

  Future<void> _open() async {
    if (kDebugMode && Platform.isWindows) {
      try {
        final executable = File(Platform.resolvedExecutable).parent.uri
            .resolve('StarMD.HtmlPreview.exe');
        final host = await widget.startHost(executable.toFilePath(), [
          pid.toString(),
          _strings.htmlPreviewTitle,
        ]);
        if (!mounted) {
          host.kill();
          return;
        }
        _host = host;
        host.stdout.drain<void>();
        host.stderr.drain<void>();
        host.stdin.add(utf8.encode(widget.html));
        await host.stdin.close();
        final code = await host.exitCode;
        _host = null;
        if (!mounted) return;
        if (code == 0 && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
          return;
        }
      } on IOException {
        _host?.kill();
        _host = null;
      }
    }
    if (mounted) setState(() => _failed = true);
  }

  @override
  void dispose() {
    _androidView?.dispose();
    _host?.kill();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_strings.htmlPreviewTitle)),
    body: kDebugMode && Platform.isAndroid && !_failed
        ? _androidView!.build(context)
        : Center(
            child: _failed
                ? Text(
                    Platform.isAndroid
                        ? _strings.androidHtmlPreviewUnavailable
                        : _strings.htmlPreviewUnavailable,
                  )
                : const CircularProgressIndicator(),
          ),
  );
}
