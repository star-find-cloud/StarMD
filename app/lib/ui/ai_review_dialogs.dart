import 'dart:async';

import 'package:flutter/material.dart';

import '../ai/ai_scope.dart';
import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';

class AiPatchReviewDialog extends StatefulWidget {
  const AiPatchReviewDialog({
    super.key,
    required this.proposal,
    required this.apply,
    required this.reject,
  });
  final AiEditProposal proposal;
  final Future<void> Function() apply;
  final VoidCallback reject;
  @override
  State<AiPatchReviewDialog> createState() => _AiPatchReviewDialogState();
}

class _AiPatchReviewDialogState extends State<AiPatchReviewDialog> {
  bool busy = false;
  AppErrorCode? error;

  Future<void> decide(
    FutureOr<void> Function() action, {
    required bool apply,
  }) async {
    if (busy || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      if (mounted) Navigator.pop(context, apply);
    } catch (e, stack) {
      if (!mounted) return;
      DiagnosticScope.recordAction(context, e, stack);
      setState(() {
        error = e is AppError ? e.code : AppErrorCode.aiContextChanged;
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final proposal = widget.proposal;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get('aiReviewPatch')),
        content: SizedBox(
          width: 720,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText(proposal.snapshot.path),
                Text(s.get('aiApplyNote')),
                for (final edit in proposal.edits)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: SelectableText(
                      '${edit.before.split('\n').map((l) => '- $l').join('\n')}\n${edit.after.split('\n').map((l) => '+ $l').join('\n')}',
                    ),
                  ),
                ExpansionTile(
                  title: Text(s.get('aiResultPreview')),
                  children: [SelectableText(proposal.result)],
                ),
                if (error != null) Text(s.error(error!)),
                if (busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context, false),
            child: Text(s.get('aiReviewClose')),
          ),
          OutlinedButton(
            onPressed: busy ? null : () => decide(widget.reject, apply: false),
            child: Text(s.get('aiRejectPatch')),
          ),
          FilledButton(
            onPressed: busy ? null : () => decide(widget.apply, apply: true),
            child: Text(s.get('aiApplyDraft')),
          ),
        ],
      ),
    );
  }
}
