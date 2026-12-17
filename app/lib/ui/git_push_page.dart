import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../credentials/git_accounts.dart';
import '../git/remote_repository_service.dart';
import '../git/repository_service.dart';
import '../l10n/strings.dart';
import 'git_diff_art.dart';
import 'prototype_widgets.dart';
import 'git_remote_settings.dart';

part 'git_push_preview.dart';

class GitPushPage extends StatefulWidget {
  const GitPushPage({
    super.key,
    required this.workspace,
    required this.session,
    required this.onTheme,
  });

  final String workspace;
  final GitRemoteSession session;
  final Future<void> Function(bool dark) onTheme;

  @override
  State<GitPushPage> createState() => _GitPushPageState();
}

class _GitPushPageState extends State<GitPushPage> {
  PushPlan? _plan;
  GitBinding? _binding;
  PushPreview? _preview;
  PushOutcome? _result;
  AppErrorCode? _error;
  bool _loading = true;
  bool _sending = false;

  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  GitDiffPalette get colors => GitDiffPalette.of(context);
  double get gutter => MediaQuery.sizeOf(context).width <= 365 ? 12 : 18;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _failed(Object error, StackTrace stack) {
    if (!mounted) return;
    DiagnosticScope.recordAction(context, error, stack);
    setState(() {
      _error = error is AppError ? error.code : AppErrorCode.gitFailed;
      _preview = null;
      _loading = _sending = false;
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _plan = null;
      _binding = null;
      _error = null;
      _preview = null;
    });
    final session = widget.session;
    try {
      final plan = await session.remote.preparePush();
      if (!mounted) return;
      setState(() => _plan = plan);
      final link = _binding = session.binding(plan.remote, plan.url);
      final access = await session.access(plan.url, link);
      if (!mounted) return;
      if (access == null) {
        await _settings(requiredForAccess: true);
        return;
      }
      final preview = await session.remote.previewPush(plan, access);
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _loading = false;
      });
    } catch (error, stack) {
      await _handleFailure(error, stack);
    }
  }

  Future<void> _settings({bool requiredForAccess = false}) async {
    try {
      final saved = await widget.session.configure(context, resume: true);
      if (!mounted) return;
      if (saved) {
        await _load();
      } else if (requiredForAccess) {
        _back();
      }
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  Future<void> _handleFailure(Object error, StackTrace stack) async {
    _failed(error, stack);
    final session = widget.session;
    final link = _binding;
    if (!mounted ||
        error is! AppError ||
        !session.canRecover(error.code, link)) {
      return;
    }
    try {
      final retry = await session.recover(context, link!, error.code);
      // Even after correcting an account the user must review and confirm
      // again. Never replay an attempted push.
      if (mounted && retry) await _load();
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    final preview = _preview!;
    setState(() => _sending = true);
    try {
      final session = widget.session;
      final access = await session.access(preview.plan.url, _binding);
      if (!mounted) return;
      if (access == null) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      final result = await session.remote.push(
        preview.plan,
        access,
        reviewed: preview,
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _binding = null;
        _sending = false;
      });
    } catch (error, stack) {
      await _handleFailure(error, stack);
    }
  }

  Future<void> _toggleTheme() async {
    try {
      await widget.onTheme(Theme.of(context).brightness != Brightness.dark);
    } on AppError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(s.error(error.code))));
      }
    }
  }

  void _back() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final preview = _preview;
    final count = preview?.commits.length ?? 0;
    final ready = count > 0 && _result == null;
    final formatted = MaterialLocalizations.of(context).formatDecimal(count);
    final target = plan == null
        ? ''
        : '${plan.remote}: ${_branch(plan.targetRef)}';
    return PopScope(
      canPop: !_sending,
      child: Scaffold(
        backgroundColor: colors.page,
        body: SafeArea(
          child: Column(
            children: [
              _panel(_header(plan)),
              Divider(height: 1, thickness: 1, color: colors.rule),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: ready
                        ? _PushPreviewList(
                            commits: preview!.commits,
                            strings: s,
                            gutter: gutter,
                          )
                        : _status(count, formatted, target),
                  ),
                ),
              ),
              if (!_loading && preview != null)
                _panel(_footer(ready, count, formatted)),
            ],
          ),
        ),
      ),
    );
  }

  String _branch(String ref) => ref.substring('refs/heads/'.length);

  Widget _panel(Widget content) => Material(
    color: colors.paper,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: content,
      ),
    ),
  );

  Widget _header(PushPlan? plan) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 6, 0),
          child: SizedBox(
            height: 60,
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('push-back'),
                  tooltip: s.get('pushBack'),
                  onPressed: _sending ? null : _back,
                  icon: const Icon(Icons.arrow_back, size: 22),
                ),
                Text(
                  s.get('pushTitle'),
                  style: TextStyle(
                    color: colors.ink,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.workspace,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: colors.muted),
                  ),
                ),
                Semantics(
                  toggled: dark,
                  child: IconButton(
                    key: const ValueKey('push-theme'),
                    tooltip: s.get('darkTheme'),
                    onPressed: _toggleTheme,
                    icon: Icon(
                      dark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      size: 22,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (plan != null)
          Container(
            margin: EdgeInsets.fromLTRB(gutter, 0, gutter, 15),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
            decoration: BoxDecoration(
              color: colors.soft,
              borderRadius: BorderRadius.circular(11),
            ),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .25,
            ),
            child: SingleChildScrollView(
              child: DefaultTextStyle(
                style: Theme.of(context).textTheme.titleSmall!.copyWith(
                  color: colors.ink,
                  fontSize: gutter == 12 ? 14 : 15,
                  fontWeight: FontWeight.w600,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: gutter == 12 ? 6 : 10,
                  children: [
                    const GitBranchIcon(),
                    Flexible(child: Text(_branch(plan.sourceRef))),
                    Icon(
                      Icons.arrow_forward,
                      color: colors.secondary,
                      size: 20,
                      semanticLabel: s.get('pushTo'),
                    ),
                    Flexible(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${plan.remote}: ',
                              style: TextStyle(
                                color: colors.secondary,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                            TextSpan(text: _branch(plan.targetRef)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _status(int count, String formatted, String target) {
    if (_loading) return CircularProgressIndicator(color: colors.accent);
    final error = _error;
    final success = _result == PushOutcome.pushed;
    return SingleChildScrollView(
      padding: EdgeInsets.all(gutter),
      child: Column(
        spacing: 12,
        children: [
          if (_preview != null) ...[
            Icon(Icons.check_circle_outline, color: colors.green, size: 48),
            Text(
              s.get(success ? 'pushCompleted' : 'pushUpToDate'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (success)
              Text(
                s.pushResult(count, formatted, target),
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.secondary),
              ),
          ] else ...[
            if (error != null)
              Text(
                s.error(error),
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.red),
              ),
            FilledButton.icon(
              onPressed: _settings,
              icon: const Icon(Icons.settings_outlined),
              label: Text(s.get('gitRemoteSettings')),
            ),
            if (error != null)
              TextButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: Text(s.get('pushRetry')),
              ),
          ],
        ],
      ),
    );
  }

  Widget _footer(bool ready, int count, String formatted) => Container(
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: colors.rule)),
    ),
    padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 9,
      children: [
        if (ready)
          Text(
            s.get('pushNote'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: colors.secondary),
          ),
        FilledButton.icon(
          key: ValueKey(ready ? 'push-send' : 'push-return'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 48),
            backgroundColor: colors.accent,
            foregroundColor: colors.onAccent,
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          onPressed: _sending
              ? null
              : ready
              ? _send
              : _back,
          icon: Icon(ready ? Icons.file_upload_outlined : Icons.arrow_back),
          label: Text(
            _sending
                ? s.get('pushSending')
                : ready
                ? s.pushAction(count, formatted)
                : s.get('pushBack'),
          ),
        ),
      ],
    ),
  );
}
