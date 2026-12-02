import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/html_preview_strings.dart';
import '../l10n/strings.dart';

/// Displays an immutable snapshot in the local Windows Debug WebView2 host.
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
  Process? _host;
  bool _failed = false;

  Strings get _strings =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');

  @override
  void initState() {
    super.initState();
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
    _host?.kill();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_strings.htmlPreviewTitle)),
    body: Center(
      child: _failed
          ? Text(_strings.htmlPreviewUnavailable)
          : const CircularProgressIndicator(),
    ),
  );
}
