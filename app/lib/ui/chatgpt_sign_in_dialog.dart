import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../models/model_registry.dart';

class ChatGptSignInDialog extends StatefulWidget {
  const ChatGptSignInDialog({super.key, required this.registry, this.config});
  final ModelRegistry registry;
  final ModelConfig? config;
  @override
  State<ChatGptSignInDialog> createState() => _SignInState();
}

class _SignInState extends State<ChatGptSignInDialog> {
  late bool remember =
      widget.config != null &&
      widget.registry.hasSavedCredential(widget.config!);
  bool busy = false, canCancel = true;
  AppErrorCode? error;
  static final browser = MethodChannel(
    Platform.isAndroid ? 'starmd/chatgpt' : 'starmd/credentials',
  );

  Future<void> run({bool restore = false}) async {
    setState(() {
      busy = true;
      canCancel = !restore;
      error = null;
    });
    try {
      if (restore) {
        await widget.registry.restoreChatGpt(widget.config!);
      } else {
        await widget.registry.signInChatGpt(
          expected: widget.config,
          remember: remember,
          onAuthorized: () {
            if (mounted) setState(() => canCancel = false);
          },
          openBrowser: (uri) => browser.invokeMethod<void>(
            'openChatGptAuthorization',
            uri.toString(),
          ),
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        setState(() {
          busy = false;
          error = e is AppError ? e.code : AppErrorCode.chatGptSignInFailed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get('chatGptSubscription')),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.get('chatGptBrowserNote')),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: remember,
                  title: Text(s.get('rememberCredential')),
                  onChanged: busy
                      ? null
                      : (v) => setState(() => remember = v == true),
                ),
                if (busy) const LinearProgressIndicator(),
                if (error != null) Text(s.error(error!)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy && !canCancel
                ? null
                : () {
                    if (busy) widget.registry.cancelSignIn();
                    Navigator.pop(context);
                  },
            child: Text(s.get('cancel')),
          ),
          if (widget.config != null &&
              widget.registry.canLoadSavedCredential(widget.config!))
            TextButton(
              onPressed: busy ? null : () => run(restore: true),
              child: Text(s.get('loadCredential')),
            ),
          if (!busy)
            FilledButton(
              onPressed: () => run(),
              child: Text(
                s.get(error == null ? 'chatGptOpenBrowser' : 'chatGptRetry'),
              ),
            ),
        ],
      ),
    );
  }
}
