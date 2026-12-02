part of '../main.dart';

typedef _BranchProject = ({
  String id,
  String label,
  String path,
  BranchCatalog? catalog,
});
// A null branch selects the update action for this specific project.
typedef _BranchAction = ({_BranchProject project, RepositoryBranch? branch});

class _BranchPicker extends StatefulWidget {
  const _BranchPicker({
    required this.projects,
    required this.initialId,
    required this.strings,
    required this.anchor,
  });
  final List<_BranchProject> projects;
  final String initialId;
  final Strings strings;
  final Rect anchor;

  @override
  State<_BranchPicker> createState() => _BranchPickerState();
}

class _BranchPickerState extends State<_BranchPicker> {
  late _BranchProject selected = widget.projects.firstWhere(
    (p) => p.id == widget.initialId,
  );
  final search = TextEditingController();
  final collapsed = <String>{};
  Strings get s => widget.strings;

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(query);
    bool matchesBranch(RepositoryBranch b) =>
        matches(b.name) ||
        matches(b.remoteBranch ?? '') ||
        matches(b.upstream ?? '');
    final projects = widget.projects.where(
      (p) =>
          matches(p.label) ||
          matches(p.catalog?.branch ?? '') ||
          (p.catalog?.branches.any(matchesBranch) ?? false),
    );
    final branches =
        selected.catalog?.branches
            .where((b) => matches(selected.label) || matchesBranch(b))
            .toList() ??
        [];
    final locals = branches.where((b) => b.remote == null);
    final remotes = <String, List<RepositoryBranch>>{};
    for (final b in branches) {
      if (b.remote case final String name) (remotes[name] ??= []).add(b);
    }
    final remoteNames = remotes.keys.toList()..sort();
    bool open(String id) => query.isNotEmpty || !collapsed.contains(id);
    Widget heading(String id, String text, {bool nested = false}) => row(
      text,
      key: ValueKey('branch-group:$id'),
      indent: nested ? 18 : 0,
      icon: open(id) ? Icons.expand_more : Icons.chevron_right,
      bold: !nested,
      onTap: query.isNotEmpty
          ? null
          : () => setState(() {
              if (!collapsed.remove(id)) collapsed.add(id);
            }),
    );
    void pick(RepositoryBranch? branch) =>
        Navigator.pop(context, (project: selected, branch: branch));
    Widget branchRow(RepositoryBranch b) {
      final tracking = b.remoteBranch;
      final title = tracking == null
          ? b.name
          : tracking.substring(b.remote!.length + 1);
      final upstream = b.upstream?.replaceFirst(
        RegExp(r'^refs/(remotes|heads)/'),
        '',
      );
      final detail = tracking == null
          ? upstream
          : s
                .get(b.createLocal ? 'branchCreateLocal' : 'branchUseLocal')
                .replaceAll('{name}', b.name);
      return row(
        title,
        key: ValueKey(
          'branch-ref:${tracking == null ? "heads/${b.name}" : "remotes/$tracking"}',
        ),
        detail: detail,
        indent: tracking == null ? 18 : 34,
        icon: b.current ? Icons.check : Icons.account_tree_outlined,
        onTap: b.current && selected.id == widget.initialId
            ? null
            : () => pick(b),
      );
    }

    final size = MediaQuery.sizeOf(context);
    final available = size.height - MediaQuery.viewInsetsOf(context).bottom;
    final left = widget.anchor.left.clamp(
      8.0,
      (size.width - 490).clamp(8.0, double.infinity),
    );
    final top = widget.anchor.bottom.clamp(
      8.0,
      (available - 400).clamp(8.0, double.infinity),
    );
    return Dialog(
      alignment: Alignment.topLeft,
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: line),
      ),
      insetPadding: EdgeInsets.fromLTRB(left, top, 8, 8),
      constraints: const BoxConstraints(maxWidth: 480, maxHeight: 520),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: search,
              autofocus: Platform.isWindows,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: s.get('branchSearch'),
                icon: const Icon(Icons.search, size: 19),
                border: InputBorder.none,
              ),
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(8),
              children: [
                for (final p in projects)
                  row(
                    widget.projects.any(
                          (other) => other.id != p.id && other.label == p.label,
                        )
                        ? p.path
                        : p.label,
                    key: ValueKey('branch-project:${p.id}'),
                    detail: p.catalog?.branch ?? s.get('branchUnavailable'),
                    icon: Icons.folder_outlined,
                    selected: p.id == selected.id,
                    onTap: p.catalog == null
                        ? null
                        : () => setState(() {
                            selected = p;
                            search.clear();
                            collapsed.clear();
                          }),
                  ),
                const Divider(height: 16),
                if (query.isEmpty || matches(s.get('updateBranch')))
                  row(
                    s.get('updateBranch'),
                    detail: selected.label,
                    icon: Icons.sync,
                    onTap: selected.catalog == null ? null : () => pick(null),
                  ),
                if (selected.catalog == null)
                  row(s.get('branchUnavailable'), icon: Icons.info_outline)
                else ...[
                  if (query.isEmpty || locals.isNotEmpty) ...[
                    heading(
                      'local',
                      s
                          .get('branchLocalGroup')
                          .replaceAll('{project}', selected.label),
                    ),
                    if (open('local')) ...locals.map(branchRow),
                  ],
                  if (query.isEmpty || remotes.isNotEmpty) ...[
                    heading(
                      'remote',
                      s
                          .get('branchRemoteGroup')
                          .replaceAll('{project}', selected.label),
                    ),
                    if (open('remote'))
                      for (final name in remoteNames) ...[
                        heading('remote/$name', name, nested: true),
                        if (open('remote/$name'))
                          ...remotes[name]!.map(branchRow),
                      ],
                  ],
                  if (branches.isEmpty &&
                      projects.isEmpty &&
                      !matches(s.get('updateBranch')))
                    row(s.get('branchNoMatch'), icon: Icons.search_off),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget row(
    String title, {
    Key? key,
    required IconData icon,
    String? detail,
    double indent = 0,
    bool selected = false,
    bool bold = false,
    VoidCallback? onTap,
  }) => Material(
    color: selected ? navSurface : Colors.transparent,
    borderRadius: BorderRadius.circular(6),
    child: InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: EdgeInsets.fromLTRB(8 + indent, 8, 8, 8),
        child: Row(
          children: [
            Icon(icon, size: 17, color: muted),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontWeight: bold || selected
                      ? FontWeight.w600
                      : FontWeight.normal,
                ),
              ),
            ),
            if (detail != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    detail,
                    textAlign: TextAlign.end,
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
