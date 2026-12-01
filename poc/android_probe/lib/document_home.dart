import 'package:flutter/material.dart';
import 'package:livemd_flutter/livemd_flutter.dart';
import 'package:starmd_editor_probe/editor_probe.dart';

import 'document_catalog.dart';
import 'probe_strings.dart';

enum _DocumentView { cards, list }

class DocumentHome extends StatefulWidget {
  const DocumentHome({super.key});

  @override
  State<DocumentHome> createState() => _DocumentHomeState();
}

class _DocumentHomeState extends State<DocumentHome> {
  final _drafts = <String, LiveMarkdownController>{};
  late AssetBundle _bundle;
  late Future<List<BundledDocument>> _documents;
  _DocumentView _view = _DocumentView.cards;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bundle = DefaultAssetBundle.of(context);
    _documents = loadBundledDocuments(_bundle);
  }

  Future<void> _openDocument(BundledDocument document) async {
    final controller = _drafts.putIfAbsent(
      document.assetPath,
      () => LiveMarkdownController(text: document.source),
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => EditorProbePage(
          fileName: document.fileName,
          controller: controller,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final controller in _drafts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = ProbeStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.auto_awesome_rounded, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'StarMD',
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: FutureBuilder(
              future: _documents,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: strings.documentsLoading,
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(strings.documentsLoadFailed),
                        TextButton(
                          onPressed: () => setState(
                            () => _documents = loadBundledDocuments(_bundle),
                          ),
                          child: Text(strings.retry),
                        ),
                      ],
                    ),
                  );
                }
                final documents = snapshot.requireData;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              strings.documents,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        SegmentedButton<_DocumentView>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: _DocumentView.cards,
                              tooltip: strings.cardView,
                              icon: const Icon(Icons.view_agenda_outlined),
                            ),
                            ButtonSegment(
                              value: _DocumentView.list,
                              tooltip: strings.listView,
                              icon: const Icon(Icons.view_list_rounded),
                            ),
                          ],
                          selected: {_view},
                          onSelectionChanged: (value) =>
                              setState(() => _view = value.single),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (documents.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          strings.documentsEmpty,
                          textAlign: TextAlign.center,
                        ),
                      )
                    else if (_view == _DocumentView.list)
                      for (final document in documents)
                        ListTile(
                          key: ValueKey(document.assetPath),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                          ),
                          leading: Icon(
                            Icons.description_outlined,
                            color: theme.colorScheme.primary,
                          ),
                          title: Text(document.fileName),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _openDocument(document),
                        )
                    else
                      LayoutBuilder(
                        builder: (context, constraints) {
                          const gap = 12.0;
                          final width = constraints.maxWidth >= 640
                              ? (constraints.maxWidth - gap) / 2
                              : constraints.maxWidth;
                          return Wrap(
                            spacing: gap,
                            runSpacing: gap,
                            children: [
                              for (final document in documents)
                                SizedBox(
                                  key: ValueKey(document.assetPath),
                                  width: width,
                                  child: _DocumentCard(
                                    fileName: document.fileName,
                                    source:
                                        _drafts[document.assetPath]?.text ??
                                        document.source,
                                    onTap: () => _openDocument(document),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({
    required this.fileName,
    required this.source,
    required this.onTap,
  });

  final String fileName;
  final String source;
  final VoidCallback onTap;

  String get _excerpt {
    final opening = source.characters.take(480).toString().trim();
    final firstBreak = opening.indexOf('\n');
    if (firstBreak >= 0 && RegExp(r'^#{1,6}\s').hasMatch(opening)) {
      return opening.substring(firstBreak + 1).trimLeft();
    }
    return opening;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final excerpt = _excerpt;
    return Material(
      color: colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.description_outlined,
                    color: colors.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      fileName,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                excerpt.isEmpty
                    ? ProbeStrings.of(context).documentEmpty
                    : excerpt,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
