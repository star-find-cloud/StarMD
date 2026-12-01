import 'dart:convert';

import 'package:flutter/material.dart';

import '../ai/ai_request_service.dart';
import '../ai/ai_scope.dart';
import '../ai/chat_session.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';

class AiSendReviewDialog extends StatefulWidget {
  const AiSendReviewDialog({
    super.key,
    required this.review,
    required this.cancel,
  });
  final AiRequestReview review;
  final ChatCancellation cancel;
  @override
  State<AiSendReviewDialog> createState() => _AiSendReviewDialogState();
}

class _AiSendReviewDialogState extends State<AiSendReviewDialog> {
  @override
  void initState() {
    super.initState();
    widget.cancel.whenCancelled.then((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final review = widget.review;
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      title: Text(s.get('aiReviewSend')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(review.request.model.name),
              SelectableText(review.request.model.endpoint),
              Text(review.request.model.model),
              const SizedBox(height: 12),
              SelectableText(review.request.prompt),
              Text(s.get('aiReviewVersions')),
              if (review.request.history.isNotEmpty)
                ExpansionTile(
                  title: Text(s.get('aiHistoryScope')),
                  children: [
                    for (final message in review.request.history)
                      SelectableText(message.text),
                  ],
                ),
              for (final doc in review.documents)
                ExpansionTile(
                  title: Text(doc.path),
                  subtitle: Text(
                    '${s.get(doc.dirty ? 'aiUnsavedSource' : 'aiSavedSource')} · ${s.get(doc.selectedRange ? 'aiSelection' : 'aiWholeFile')} · r${doc.revision}',
                  ),
                  children: [SelectableText(doc.content)],
                ),
              if (review.git != null)
                ExpansionTile(
                  title: Text(s.get('aiGitContext')),
                  children: [
                    SelectableText(
                      const JsonEncoder.withIndent('  ').convert(review.git),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(s.get('cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(s.get('aiConfirmSend')),
        ),
      ],
    );
  }
}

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
                      '@@ UTF-16 [${edit.start}, ${edit.end}) @@\n${edit.before.split('\n').map((l) => '- $l').join('\n')}\n${edit.after.split('\n').map((l) => '+ $l').join('\n')}',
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
