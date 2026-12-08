import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../wiki/wiki_check.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_store.dart';

typedef WikiSourceView = ({
  WikiRelation row,
  String? saved,
  String? draft,
  bool? matchesBuild,
});

/// Each pane owns its viewport. Offsets are calculated against the displayed copy.
class WikiSourcePane extends StatefulWidget {
  const WikiSourcePane(this.source, {super.key});
  final WikiSourceView source;
  @override
  State<WikiSourcePane> createState() => _WikiSourcePaneState();
}

class _WikiSourcePaneState extends State<WikiSourcePane> {
  final anchor = GlobalKey();
  final scroll = ScrollController();
  bool showDraft = true;
  void locate() {
    final target = anchor.currentContext;
    if (target != null) Scrollable.ensureVisible(target, alignment: .25);
  }

  void scheduleLocate() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) locate();
  });
  @override
  void initState() {
    super.initState();
    scheduleLocate();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final src = widget.source, row = src.row;
    final draft = showDraft && src.draft != null;
    final text = (draft ? src.draft : src.saved) ?? '';
    final location = locateWikiEvidence(row, text);
    final hit = location.paragraph;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(row.path, style: Theme.of(context).textTheme.titleMedium),
        Text((jsonDecode(row.headingPath) as List).join(' › ')),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (src.draft == null)
              Text(s.get('wikiDisk'))
            else
              ChoiceChip(
                label: Text(s.get('wikiDraft')),
                selected: draft,
                onSelected: (v) {
                  setState(() => showDraft = v);
                  scheduleLocate();
                },
              ),
            if (src.draft != null)
              ChoiceChip(
                label: Text(s.get('wikiDisk')),
                selected: !draft,
                onSelected: (v) {
                  setState(() => showDraft = !v);
                  scheduleLocate();
                },
              ),
            TextButton(
              onPressed: hit == null ? null : locate,
              child: Text(s.get('wikiReturnAnchor')),
            ),
          ],
        ),
        if (!draft && src.matchesBuild != null)
          Text(
            s.get(src.matchesBuild! ? 'wikiBuiltSource' : 'wikiSourceChanged'),
          ),
        if (hit == null)
          Text(
            s.get(
              location.status == WikiLocation.ambiguous
                  ? 'wikiAmbiguous'
                  : 'wikiMissing',
            ),
          ),
        const Divider(),
        Expanded(
          child: Scrollbar(
            controller: scroll,
            child: SingleChildScrollView(
              controller: scroll,
              primary: false,
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hit == null)
                      Text(text)
                    else ...[
                      if (hit.start > 0) Text(text.substring(0, hit.start)),
                      ColoredBox(
                        key: anchor,
                        color: Colors.amber.shade100,
                        child: Text(text.substring(hit.start, hit.end)),
                      ),
                      if (hit.end < text.length) Text(text.substring(hit.end)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

typedef WikiVerdict = ({
  WikiFinding status,
  String? winner,
  Map<String, String> notes,
});

class WikiSourcePage extends StatelessWidget {
  const WikiSourcePage({
    super.key,
    required this.sources,
    this.group,
    this.resolve,
  });
  final List<WikiSourceView> sources;
  final WikiClaimGroup? group;
  final Future<WikiVerdict?> Function(WikiFinding, String?)? resolve;
  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    Future<void> choose(WikiFinding status, [String? id]) async {
      final result = await resolve!(status, id);
      if (result != null && context.mounted) Navigator.pop(context, result);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          s.get(sources.length == 1 ? 'wikiOpenSource' : 'wikiCompare'),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (group != null)
              Text('${group!.rows.first.concept} · ${group!.rows.first.facet}'),
            if (resolve != null)
              Wrap(
                children: [
                  for (final src in sources)
                    TextButton(
                      onPressed: () => choose(WikiFinding.accepted, src.row.id),
                      child: Text('${s.get('wikiSelect')} · ${src.row.path}'),
                    ),
                  TextButton(
                    onPressed: () => choose(WikiFinding.conditional),
                    child: Text(s.get('wikiConditional')),
                  ),
                  TextButton(
                    onPressed: () => choose(WikiFinding.disputed),
                    child: Text(s.get('wikiDispute')),
                  ),
                ],
              ),
            Expanded(
              child: Row(
                children: [
                  for (final (i, src) in sources.indexed) ...[
                    if (i > 0) const VerticalDivider(),
                    Expanded(
                      child: WikiSourcePane(src, key: ValueKey(src.row.id)),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
