part of 'git_push_page.dart';

class _PushPreviewList extends StatefulWidget {
  const _PushPreviewList({
    required this.commits,
    required this.strings,
    required this.gutter,
  });
  final List<PushCommit> commits;
  final Strings strings;
  final double gutter;

  @override
  State<_PushPreviewList> createState() => _PushPreviewListState();
}

class _PushPreviewListState extends State<_PushPreviewList> {
  final _scroll = ScrollController();
  final _open = <(String, String)>{};
  late final _anchors = {for (final c in widget.commits) c.oid: GlobalKey()};
  late final _files = [
    for (final c in widget.commits)
      for (final path in c.files.keys) (c.oid, path),
  ];
  Strings get s => widget.strings;
  GitDiffPalette get colors => GitDiffPalette.of(context);
  MaterialLocalizations get locale => MaterialLocalizations.of(context);

  @override
  void initState() {
    super.initState();
    if (_files.isNotEmpty) _open.add(_files.first);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _locate(PushCommit commit) {
    setState(
      () => _open.addAll(commit.files.keys.map((path) => (commit.oid, path))),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _anchors[commit.oid]?.currentContext;
      if (anchor != null) {
        Scrollable.ensureVisible(
          anchor,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 250),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final allOpen = _open.length == _files.length;
    final commits = widget.commits;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(widget.gutter, 0, widget.gutter, 22),
          sliver: SliverMainAxisGroup(
            slivers: [
              _heading(
                'pushCommits',
                _chip(
                  locale.formatDecimal(commits.length),
                  colors.hairline,
                  colors.ink,
                ),
              ),
              _card(
                SliverList.builder(
                  itemCount: commits.length,
                  itemBuilder: (_, i) => _entry(commits[i], i),
                ),
              ),
              _heading(
                'pushChanges',
                _files.isEmpty
                    ? null
                    : TextButton(
                        onPressed: () => setState(() {
                          if (allOpen) {
                            _open.clear();
                          } else {
                            _open.addAll(_files);
                          }
                        }),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.secondary,
                          textStyle: const TextStyle(fontSize: 13),
                        ),
                        child: Text(
                          s.get(allOpen ? 'pushCollapse' : 'pushExpand'),
                        ),
                      ),
              ),
              for (final commit in commits) ...[
                if (commit != commits.first)
                  const SliverToBoxAdapter(child: SizedBox(height: 14)),
                _group(commit),
              ],
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton.icon(
                    onPressed: () => _scroll.jumpTo(0),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.secondary,
                    ),
                    icon: const Icon(Icons.arrow_upward, size: 16),
                    label: Text(s.get('pushTop')),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heading(String title, Widget? action) => SliverToBoxAdapter(
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Row(
        spacing: 8,
        children: [
          Flexible(
            fit: title == 'pushChanges' ? FlexFit.tight : FlexFit.loose,
            child: Text(
              s.get(title),
              style: TextStyle(
                color: colors.ink,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ?action,
        ],
      ),
    ),
  );

  Widget _chip(String text, Color fill, Color tone, {bool hash = false}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: tone,
            fontFamily: hash ? 'Consolas' : null,
            fontSize: hash ? 13 : 12,
            height: 1.5,
            fontWeight: hash ? FontWeight.w400 : FontWeight.w600,
          ),
        ),
      );

  Widget _card(Widget sliver) => DecoratedSliver(
    decoration: BoxDecoration(
      color: colors.paper,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: colors.rule),
      boxShadow: [
        BoxShadow(
          color: colors.shadow,
          offset: const Offset(0, 2),
          blurRadius: 5,
        ),
      ],
    ),
    sliver: SliverPadding(padding: const EdgeInsets.all(1), sliver: sliver),
  );

  Widget _hash(PushCommit commit) => _chip(
    commit.oid.substring(0, 7),
    colors.soft,
    colors.secondary,
    hash: true,
  );

  String _metadata(PushCommit commit) {
    final date = commit.time.toLocal();
    final now = DateTime.now();
    final day = DateUtils.isSameDay(date, now)
        ? s.get('pushToday')
        : DateUtils.isSameDay(date, DateTime(now.year, now.month, now.day - 1))
        ? s.get('pushYesterday')
        : locale.formatShortDate(date);
    final time = locale.formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return s.pushMetadata(
      day,
      time,
      commit.files.length,
      locale.formatDecimal(commit.files.length),
    );
  }

  Widget _entry(PushCommit commit, int index) {
    final first = index == 0;
    final last = index == widget.commits.length - 1;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('push-commit-${commit.oid}'),
        onTap: () => _locate(commit),
        borderRadius: BorderRadius.circular(15),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: IntrinsicHeight(
            child: Row(
              spacing: widget.gutter == 12 ? 6 : 10,
              children: [
                Column(
                  children: [
                    Expanded(
                      child: VerticalDivider(
                        width: 2,
                        thickness: 2,
                        color: first ? colors.paper : colors.rule,
                      ),
                    ),
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: first ? colors.accent : colors.paper,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: first ? colors.accent : colors.secondary,
                          width: 2,
                        ),
                      ),
                    ),
                    Expanded(
                      child: VerticalDivider(
                        width: 2,
                        thickness: 2,
                        color: last ? colors.paper : colors.rule,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 3,
                      children: [
                        Text(
                          commit.title,
                          style: TextStyle(
                            color: colors.ink,
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            height: 1.5,
                          ),
                        ),
                        Text(
                          _metadata(commit),
                          style: TextStyle(
                            color: colors.muted,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                _hash(commit),
                Icon(Icons.chevron_right, size: 16, color: colors.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _group(PushCommit commit) {
    final lastPath = commit.files.keys.lastOrNull;
    return _card(
      SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            key: _anchors[commit.oid],
            child: Padding(
              key: ValueKey('push-group-${commit.oid}'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.commit, color: colors.ink, size: 18),
                  Expanded(
                    child: Text(
                      commit.title,
                      style: TextStyle(
                        color: colors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _hash(commit),
                ],
              ),
            ),
          ),
          if (commit.files.isEmpty) _message('pushNoFiles'),
          for (final entry in commit.files.entries)
            ..._file(commit.oid, entry.key, entry.value, entry.key == lastPath),
        ],
      ),
    );
  }

  Widget _message(String key) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Text(
        s.get(key),
        style: TextStyle(color: colors.secondary, fontSize: 13),
      ),
    ),
  );

  Iterable<Widget> _file(
    String oid,
    String path,
    RepositoryFileChange file,
    bool last,
  ) sync* {
    final id = (oid, path);
    final open = _open.contains(id);
    final (label, fill, tone) = switch (file.kind) {
      FileChangeKind.added => ('gitFileAdded', colors.greenFill, colors.green),
      FileChangeKind.deleted => ('gitFileDeleted', colors.redFill, colors.red),
      FileChangeKind.modified => (
        'gitFileModified',
        colors.soft,
        colors.secondary,
      ),
      FileChangeKind.renamed => (
        'gitFileRenamed',
        colors.soft,
        colors.secondary,
      ),
      FileChangeKind.modeChanged => (
        'pushModeChanged',
        colors.soft,
        colors.secondary,
      ),
      FileChangeKind.conflicted => (
        'gitFileConflicted',
        colors.soft,
        colors.secondary,
      ),
    };
    yield SliverToBoxAdapter(
      child: Material(
        type: MaterialType.transparency,
        child: Semantics(
          expanded: open,
          button: true,
          child: InkWell(
            key: ValueKey('push-file-$oid-$path'),
            onTap: () => setState(() {
              if (!_open.remove(id)) _open.add(id);
            }),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: colors.hairline)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                spacing: 8,
                children: [
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    color: colors.muted,
                    size: 16,
                  ),
                  _chip(s.get(label), fill, tone),
                  Expanded(
                    child: Text(path, style: TextStyle(color: colors.ink)),
                  ),
                  if (file.additions > 0 || file.deletions > 0)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .32,
                      ),
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        children: [
                          if (file.additions > 0) _stat(true, file.additions),
                          if (file.deletions > 0) _stat(false, file.deletions),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!open) return;
    if (file.lines.isEmpty) {
      yield _message(
        file.binary
            ? switch (file.kind) {
                FileChangeKind.added => 'gitBinaryAdded',
                FileChangeKind.deleted => 'gitBinaryDeleted',
                _ => 'gitBinaryModified',
              }
            : file.kind == FileChangeKind.added
            ? 'gitEmptyAdded'
            : 'pushNoLines',
      );
    } else {
      yield _PushLines(key: ValueKey(id), lines: file.lines, last: last);
    }
  }

  Widget _stat(bool added, int value) {
    final formatted = locale.formatDecimal(value);
    return Text(
      '${added ? "+" : "−"}$formatted',
      semanticsLabel: s.gitLineCount(added, value, formatted),
      style: TextStyle(
        fontFamily: 'Consolas',
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: added ? colors.green : colors.red,
      ),
    );
  }
}

class _PushLines extends StatefulWidget {
  const _PushLines({super.key, required this.lines, required this.last});
  final List<RepositoryChangeLine> lines;
  final bool last;

  @override
  State<_PushLines> createState() => _PushLinesState();
}

class _PushLinesState extends State<_PushLines> {
  // The patch contains every insertion and deletion, including across hunks.
  // Context rows carry the new line number. Gaps advance both sides equally.
  late final List<int?> _oldNumbers;
  int _largest = 0;

  @override
  void initState() {
    super.initState();
    _oldNumbers = _oldLines().toList(growable: false);
  }

  Iterable<int?> _oldLines() sync* {
    var offset = 0;
    for (final row in widget.lines) {
      final largest = row.kind == ChangeLineKind.context && offset > 0
          ? row.number + offset
          : row.number;
      _largest = math.max(_largest, largest);
      switch (row.kind) {
        case ChangeLineKind.context:
          yield row.number + offset;
        case ChangeLineKind.addition:
          offset--;
          yield null;
        case ChangeLineKind.deletion:
          offset++;
          yield row.number;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final width = math.max(
      28.0,
      MediaQuery.textScalerOf(context).scale(12) *
              _largest.toString().length *
              .65 +
          6,
    );
    return SliverList.builder(
      itemCount: widget.lines.length,
      itemBuilder: (_, i) {
        final line = widget.lines[i];
        final (sign, tone, fill) = switch (line.kind) {
          ChangeLineKind.context => ('', colors.secondary, colors.page),
          ChangeLineKind.addition => ('+', colors.green, colors.greenFill),
          ChangeLineKind.deletion => ('−', colors.red, colors.redFill),
        };
        Widget column(String text, double width) => SizedBox(
          width: width,
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 12,
              height: 1.75,
              color: tone,
            ),
          ),
        );
        return Container(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: widget.last && i == widget.lines.length - 1
                ? const BorderRadius.vertical(bottom: Radius.circular(15))
                : null,
          ),
          padding: const EdgeInsets.fromLTRB(0, 4, 10, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              column(_oldNumbers[i]?.toString() ?? '', width),
              column(
                line.kind == ChangeLineKind.deletion ? '' : '${line.number}',
                width,
              ),
              column(sign, 21),
              Expanded(
                child: Text(
                  line.text,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 13,
                    height: 1.65,
                    color: tone,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
