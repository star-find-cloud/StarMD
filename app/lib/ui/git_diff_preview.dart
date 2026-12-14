part of 'git_changes_page.dart';

class _FileCard extends StatelessWidget {
  const _FileCard({
    super.key,
    required this.path,
    required this.staged,
    required this.change,
    required this.strings,
    required this.numbers,
    required this.compact,
    required this.collapsed,
    required this.onToggle,
    required this.onAction,
  });

  final String path;
  final bool staged, numbers, compact, collapsed;
  final RepositoryFileChange change;
  final Strings strings;
  final VoidCallback onToggle;
  final VoidCallback? onAction;

  String get _label => strings.get(switch (change.kind) {
    FileChangeKind.added when change.binary => 'gitBinaryAdded',
    FileChangeKind.added when change.lines.isEmpty => 'gitEmptyAdded',
    FileChangeKind.added => 'gitFileAdded',
    FileChangeKind.deleted when change.binary => 'gitBinaryDeleted',
    FileChangeKind.deleted => 'gitFileDeleted',
    FileChangeKind.modified when change.binary => 'gitBinaryModified',
    FileChangeKind.modified => 'gitFileModified',
    FileChangeKind.renamed => 'gitFileRenamed',
    FileChangeKind.conflicted => 'gitFileConflicted',
    FileChangeKind.modeChanged => 'gitModeChanged',
  });

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final rows = collapsed
        ? const <RepositoryChangeLine>[]
        : compact
        ? change.lines
              .where((row) => row.kind != ChangeLineKind.context)
              .toList()
        : change.lines;
    final narrow = MediaQuery.sizeOf(context).width <= 365;
    final digits = numbers
        ? rows.fold<int>(1, (max, row) => math.max(max, row.number))
        : 0;
    final width = math.max(
      39.0,
      MediaQuery.textScalerOf(context).scale(13) *
              digits.toString().length *
              .65 +
          12,
    );
    return DecoratedSliver(
      decoration: BoxDecoration(
        color: colors.paper,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.rule),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 5,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      sliver: SliverPadding(
        padding: const EdgeInsets.all(1),
        sliver: SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(child: _identity(colors, narrow)),
            if (rows.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Divider(thickness: 1, height: 1, color: colors.hairline),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(vertical: compact ? 0 : 8),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (_, i) => _DiffRow(rows[i], numbers ? width : 0),
                ),
              ),
            ],
            SliverToBoxAdapter(child: _footer(context, colors)),
          ],
        ),
      ),
    );
  }

  Widget _identity(GitDiffPalette colors, bool narrow) {
    final name = p.posix.basename(path);
    final folder = p.posix.dirname(path);
    final gap = narrow ? 7.0 : 11.0;
    return Semantics(
      expanded: !collapsed,
      button: true,
      child: InkWell(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        onTap: onToggle,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            narrow ? 10 : 15,
            17,
            narrow ? 10 : 13,
            16,
          ),
          child: Row(
            children: [
              Container(
                width: narrow ? 33 : 40,
                height: narrow ? 39 : 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.soft,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: name.toLowerCase().endsWith('.md')
                    ? const GitMarkdownIcon()
                    : Icon(
                        Icons.insert_drive_file_outlined,
                        color: colors.ink,
                        size: 25,
                      ),
              ),
              SizedBox(width: gap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: narrow ? 5 : 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          name,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: narrow ? 15 : 16,
                            height: 1.5,
                            letterSpacing: 0,
                            color: colors.ink,
                          ),
                        ),
                        Container(
                          decoration: BoxDecoration(
                            color: colors.soft,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          padding: EdgeInsets.symmetric(
                            vertical: 2,
                            horizontal: narrow ? 5 : 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!narrow) ...[
                                Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: colors.secondary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                              ],
                              Flexible(
                                child: Text(
                                  _label,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 11,
                                    height: 17 / 11,
                                    color: colors.secondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (folder != '.') ...[
                      const SizedBox(height: 4),
                      Text(
                        folder.replaceAll('/', ' / '),
                        style: TextStyle(
                          fontSize: narrow ? 11 : 12,
                          height: 1.5,
                          color: colors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(width: gap),
              Icon(
                collapsed
                    ? Icons.keyboard_arrow_right
                    : Icons.keyboard_arrow_down,
                size: 18,
                color: colors.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _footer(BuildContext context, GitDiffPalette colors) {
    final format = MaterialLocalizations.of(context).formatDecimal;
    Widget statistic(bool added, int value) {
      final count = format(value);
      return Text(
        '${added ? '+' : '−'}$count',
        semanticsLabel: strings.gitLineCount(added, value, count),
        style: TextStyle(
          fontSize: 14,
          fontFamily: 'Consolas',
          fontWeight: FontWeight.w600,
          color: added ? colors.green : colors.red,
        ),
      );
    }

    final label = strings.get(staged ? 'unstage' : 'gitStage');
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.hairline)),
      ),
      padding: const EdgeInsets.fromLTRB(17, 10, 14, 10),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Wrap(
                    spacing: 12,
                    children: [
                      statistic(true, change.additions),
                      statistic(false, change.deletions),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(child: _Meter(change.additions, change.deletions)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              minimumSize: const Size(91, 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: staged ? colors.soft : colors.accent,
              foregroundColor: staged ? colors.ink : colors.onAccent,
              disabledBackgroundColor: colors.soft,
              disabledForegroundColor: colors.muted,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(staged ? Icons.undo : Icons.add, size: 17),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter(this.added, this.deleted);
  final int added, deleted;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final colors = GitDiffPalette.of(context);
      final total = added + deleted;
      final count = math.min(total, ((box.maxWidth + 3) / 9).floor());
      if (count == 0) return const SizedBox.shrink();
      final green = added == 0
          ? 0
          : deleted == 0
          ? count
          : (added * count / total).round().clamp(1, math.max(1, count - 1));
      return Row(
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Container(
              width: 6,
              height: 12,
              decoration: BoxDecoration(
                color: i < green ? colors.greenBar : colors.redBar,
                borderRadius: BorderRadius.circular(1.5),
              ),
            ),
          ],
        ],
      );
    },
  );
}

class _DiffRow extends StatelessWidget {
  const _DiffRow(this.line, this.numberWidth);
  final RepositoryChangeLine line;
  final double numberWidth;

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final (sign, tone, fill, mark, bar) = switch (line.kind) {
      ChangeLineKind.context => (
        '',
        colors.muted,
        colors.paper,
        colors.hairline,
        colors.paper,
      ),
      ChangeLineKind.addition => (
        '+',
        colors.green,
        colors.greenFill,
        colors.greenMark,
        colors.greenBar,
      ),
      ChangeLineKind.deletion => (
        '−',
        colors.red,
        colors.redFill,
        colors.redMark,
        colors.redBar,
      ),
    };
    return Container(
      decoration: BoxDecoration(
        color: fill,
        border: Border(left: BorderSide(width: 3, color: bar)),
      ),
      padding: const EdgeInsets.only(right: 12),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (numberWidth > 0)
              SelectionContainer.disabled(
                child: Container(
                  width: numberWidth - 3,
                  height: double.infinity,
                  alignment: Alignment.topCenter,
                  padding: const EdgeInsets.only(top: 7, right: 2),
                  decoration: BoxDecoration(
                    border: Border(right: BorderSide(color: mark)),
                  ),
                  child: Text(
                    '${line.number}',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 13,
                      height: 24 / 13,
                      color: tone,
                    ),
                  ),
                ),
              ),
            SelectionContainer.disabled(
              child: SizedBox(
                width: numberWidth > 0 ? 31 : 36,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Text(
                    sign,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 17,
                      height: 24 / 17,
                      fontWeight: FontWeight.w600,
                      color: tone,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Text.rich(
                  TextSpan(children: _spans(mark)),
                  style: TextStyle(
                    fontSize: 15,
                    height: 24 / 15,
                    letterSpacing: 0,
                    color: sign.isEmpty ? colors.secondary : colors.ink,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<TextSpan> _spans(Color mark) {
    final spans = <TextSpan>[];
    var offset = 0;
    for (final range in line.highlights) {
      if (range.start > offset) {
        spans.add(TextSpan(text: line.text.substring(offset, range.start)));
      }
      spans.add(
        TextSpan(
          text: line.text.substring(range.start, range.end),
          style: TextStyle(backgroundColor: mark),
        ),
      );
      offset = range.end;
    }
    if (offset < line.text.length) {
      spans.add(TextSpan(text: line.text.substring(offset)));
    }
    return spans;
  }
}
