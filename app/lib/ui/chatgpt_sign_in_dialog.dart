import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../models/model_registry.dart';

class ChatGptSignInDialog extends StatefulWidget {
  const ChatGptSignInDialog({
    super.key,
    required this.registry,
    this.config,
    this.remember = false,
  });
  final ModelRegistry registry;
  final ModelConfig? config;
  final bool remember;
  @override
  State<ChatGptSignInDialog> createState() => _SignInState();
}

class _SignInState extends State<ChatGptSignInDialog> {
  late bool remember;
  bool busy = false, canCancel = true;
  AppErrorCode? error;
  static const browser = MethodChannel('starmd/credentials');

  @override
  void initState() {
    super.initState();
    remember = widget.remember;
    if (widget.config == null) run();
  }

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
    } catch (e) {
      if (mounted) {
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
        title: Text(s.get('chatGptSubscription')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(s.get('chatGptBrowserNote')),
            if (widget.config != null)
              CheckboxListTile(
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
          if (widget.config != null)
            TextButton(
              onPressed: busy ? null : () => run(restore: true),
              child: Text(s.get('loadCredential')),
            ),
          if (!busy)
            FilledButton(
              onPressed: () => run(),
              child: Text(
                s.get(error == null ? 'modelAuthorize' : 'chatGptRetry'),
              ),
            ),
        ],
      ),
    );
  }
}
