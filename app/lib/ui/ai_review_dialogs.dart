import 'package:flutter/material.dart';

import '../ai/ai_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';

class AiPatchReviewDialog extends StatefulWidget {
  const AiPatchReviewDialog({
    super.key,
    required this.proposal,
    required this.apply,
  });
  final AiEditProposal proposal;
  final Future<void> Function() apply;
  @override
  State<AiPatchReviewDialog> createState() => _AiPatchReviewDialogState();
}

class _AiPatchReviewDialogState extends State<AiPatchReviewDialog> {
  bool busy = false;
  AppErrorCode? error;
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
                Text(proposal.snapshot.path),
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
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setState(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await widget.apply();
                      if (context.mounted) Navigator.pop(context, true);
                    } catch (e) {
                      if (mounted) {
                        setState(
                          () => error = e is AppError
                              ? e.code
                              : AppErrorCode.aiContextChanged,
                        );
                      }
                    } finally {
                      if (mounted) setState(() => busy = false);
                    }
                  },
            child: Text(s.get('aiApplyDraft')),
          ),
        ],
      ),
    );
  }
}
