import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';
import 'merge_session.dart';
import 'src/strings.dart';
import 'src/merge_cells.dart';
export 'merge_session.dart';

class MergeProbePage extends StatefulWidget {
  const MergeProbePage({super.key, this.session, this.path = 'notes.md'});
  final MergeSession? session;
  final String path;
  @override
  State<MergeProbePage> createState() => _MergePageState();
}

class _MergePageState extends State<MergeProbePage> {
  late MergeSession session;
  late List<GlobalKey> anchors;
  late List<int> conflicts;
  int active = 0;

  void _load() {
    session =
        widget.session ??
        MergeSession.fromTexts(
          base: '# Notes\n\nDraft\n\n## Checklist\n\nReview\n',
          ours: '# Notes\n\nFirst draft\n\n## Checklist\n\nTest\n',
          theirs:
              '# Notes\n\nAnother draft\nMore details\n\n## Checklist\n\nPublish\n',
        );
    anchors = [for (final _ in session.blocks) GlobalKey()];
    conflicts = [
      for (int i = 0; i < session.blocks.length; i++)
        if (session.blocks[i].conflict) i,
    ];
    active = 0;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(MergeProbePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) _load();
  }

  void _jump(int to) {
    setState(() => active = to);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final context = anchors[conflicts[to]].currentContext;
      if (context != null) Scrollable.ensureVisible(context, alignment: .15);
    });
  }

  void _showPreview() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => _Preview(text: session.preview)),
  );

  @override
  Widget build(BuildContext context) {
    final strings = MergeStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.path),
        actions: [
          IconButton(
            tooltip: strings.undo,
            icon: const Icon(Icons.undo),
            onPressed: session.canUndo ? () => setState(session.undo) : null,
          ),
          IconButton(
            tooltip: strings.redo,
            icon: const Icon(Icons.redo),
            onPressed: session.canRedo ? () => setState(session.redo) : null,
          ),
          IconButton(
            tooltip: strings.preview,
            icon: const Icon(Icons.article_outlined),
            onPressed: _showPreview,
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (_, constraints) {
          final wide = constraints.maxWidth >= 760;
          final visible = !wide && conflicts.isNotEmpty
              ? [conflicts[active]]
              : List.generate(session.blocks.length, (i) => i);
          return Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: strings.previous,
                    onPressed: active > 0 ? () => _jump(active - 1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Text(
                      strings.progress(
                        context,
                        conflicts.isEmpty ? 0 : active + 1,
                        conflicts.length,
                        session.unresolved,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  IconButton(
                    tooltip: strings.next,
                    onPressed: active + 1 < conflicts.length
                        ? () => _jump(active + 1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      children: [
                        for (final index in visible) _block(index, wide),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _block(int index, bool wide) {
    final strings = MergeStrings.of(context);
    final block = session.blocks[index];
    final ours = MergeSide(
      key: ValueKey('ours-$index'),
      label: strings.ours,
      text: block.ours,
      base: block.base,
    );
    final theirs = MergeSide(
      key: ValueKey('theirs-$index'),
      label: strings.theirs,
      text: block.theirs,
      base: block.base,
    );
    final result = MergeResultInput(
      key: ValueKey('result-$index'),
      value: block.result,
      onEdit: (value) => setState(() => session.edit(index, value)),
    );
    final choices = <Resolution, String>{
      Resolution.ours: strings.ours,
      Resolution.theirs: strings.theirs,
      if (block.ours != null && block.theirs != null) ...{
        Resolution.oursFirst: strings.oursFirst,
        Resolution.theirsFirst: strings.theirsFirst,
      },
      Resolution.manual: strings.manual,
      Resolution.unresolved: strings.reset,
    };
    return Container(
      key: anchors[index],
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (wide)
            MergeConnections(
              enabled: block.conflict,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: ours),
                  const SizedBox(width: 12),
                  Expanded(child: result),
                  const SizedBox(width: 12),
                  Expanded(child: theirs),
                ],
              ),
            )
          else ...[
            if (block.conflict)
              ExpansionTile(
                title: Text(strings.base),
                children: [SelectableText(block.base ?? strings.missing)],
              ),
            ours,
            theirs,
            result,
          ],
          if (block.conflict)
            Wrap(
              children: [
                for (final choice in choices.entries)
                  TextButton(
                    key: ValueKey('block-$index-' + choice.key.name),
                    onPressed: () =>
                        setState(() => session.resolve(index, choice.key)),
                    child: Text(choice.value),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _Preview extends StatefulWidget {
  const _Preview({required this.text});
  final String? text;
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final controller = CodeLineEditingController.fromText(widget.text);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(MergeStrings.of(context).preview)),
    body: widget.text == null
        ? Center(child: Text(MergeStrings.of(context).missing))
        : CodeEditor(
            controller: controller,
            readOnly: true,
            wordWrap: false,
            indicatorBuilder: (_, editing, chunk, notifier) =>
                DefaultCodeLineNumber(controller: editing, notifier: notifier),
          ),
  );
}
