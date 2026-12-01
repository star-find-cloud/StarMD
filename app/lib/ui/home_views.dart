part of '../main.dart';

extension _HomeViews on _HomeState {
  void back() => rebuild(() {
    navigationRevision++;
    selected = null;
    detail = null;
  });
  Widget page(Widget child, {double width = 860, double bottom = 24}) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 12, 16, bottom),
        child: child,
      ),
    ),
  );
  Future<void> unavailable() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(s.get('unavailable')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.get('confirm')),
          ),
        ],
      ),
    );
  }

  Widget buildHome() {
    final session = selected == null ? null : sessions[selected];
    final nested = selected != null || detail != null;
    final title =
        session?.path.split('/').last ??
        (detail == null
            ? ['StarMD', 'Git', 'AI', s.get('me')][tab]
            : s.get(detail!));
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: Scaffold(
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      if (nested)
                        SizedBox(
                          width: 44,
                          child: IconButton(
                            tooltip: MaterialLocalizations.of(context)
                                .backButtonTooltip,
                            onPressed: back,
                            icon: const Icon(Icons.arrow_back, size: 22),
                          ),
                        )
                      else if (tab == 0) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.asset(
                            'assets/branding/red-panda-icon.png',
                            width: 28,
                            height: 28,
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                          ),
                        ),
                      ),
                      if (session != null) fileMenu(session.path),
                      if (!nested && tab < 2)
                        PopupMenuButton<String>(
                          tooltip: s.get('more'),
                          icon: const Icon(Icons.more_horiz, size: 20),
                          onSelected: (key) {
                            if (key == 'workspace') {
                              run(chooseWorkspace);
                            } else if (key == 'search') {
                              rebuild(() => searchVisible = !searchVisible);
                            } else {
                              run(refresh);
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'workspace',
                              child: Text(s.get('workspace')),
                            ),
                            if (tab == 0)
                              PopupMenuItem(
                                value: 'search',
                                child: Text(s.get('search')),
                              ),
                            PopupMenuItem(
                              value: 'refresh',
                              child: Text(s.get('refresh')),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        body: Column(
          children: [
            if (busy) const LinearProgressIndicator(minHeight: 2),
            if (remoteCancellation != null)
              TextButton(
                onPressed: cancellingRemote ? null : cancelRemote,
                child: Text(
                  s.get(cancellingRemote ? 'cancellingRemote' : 'cancelRemote'),
                ),
              ),
            Expanded(
              child: session != null
                  ? editor(session)
                  : switch (detail) {
                      'models' => modelsPage(),
                      'changes' => changesPage(),
                      'history' => historyPage(),
                      _ => switch (tab) {
                        0 => documents(),
                        1 => gitPage(),
                        2 => aiPage(),
                        _ => settings(),
                      },
                    },
            ),
          ],
        ),
        bottomNavigationBar: nested
            ? null
            : PrototypeNavigation(
                labels: ['MD', 'Git', 'AI', s.get('me')],
                selected: tab,
                onSelect: (index) => rebuild(() {
                  navigationRevision++;
                  tab = index;
                  selected = null;
                  detail = null;
                }),
              ),
      ),
    );
  }

  Future<void> importDocument() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: line),
        ),
        backgroundColor: Colors.white,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.get('importTitle'),
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: s.get('cancel'),
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                for (final item in [
                  ('localImport', Icons.folder_outlined),
                  ('gitImport', Icons.account_tree_outlined),
                  ('new', Icons.note_add_outlined),
                  ('newDirectory', Icons.create_new_folder_outlined),
                ])
                  row(
                    item.$2,
                    s.get(item.$1),
                    onTap: () => Navigator.pop(context, item.$1),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'gitImport') {
      await run(importGit);
      return;
    }
    await run(() async {
      final directory = await chooseTargetDirectory();
      if (directory == null || !mounted) return;
      final prefix = directory.isEmpty ? '' : '$directory/';
      if (choice == 'newDirectory') {
        final values = await form(['directoryName']);
        if (values == null) return;
        await activeStore.createDirectory('$prefix${values.first}');
      } else if (choice == 'new') {
        final values = await form(['filename'], initial: [prefix]);
        if (values == null) return;
        await activeStore.import(values.first, []);
      } else {
        final picked = await pickDocument();
        if (picked == null) return;
        await activeStore.import(
          '$prefix${picked['name'] as String}',
          picked['bytes'] as Uint8List,
        );
      }
      if (prefix.isNotEmpty) expanded.add(prefix);
      await refresh();
    });
  }

  Widget documents() => page(
    Column(
      children: [
        workspaceHeading(),
        recoveryNotice(),
        LayoutBuilder(
          builder: (context, constraints) {
            final title = Text(
              s.get('documents'),
              style: const TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.w700,
                letterSpacing: -.6,
              ),
            );
            final controls = [
              PrototypeSegments(
                labels: [s.get('cards'), s.get('list')],
                icons: MediaQuery.textScalerOf(context).scale(13) > 20
                    ? null
                    : const [Icons.grid_view_outlined, Icons.list],
                selected: cards ? 0 : 1,
                onSelect: (index) => rebuild(() => cards = index == 0),
              ),
              SizedBox(
                width: 44,
                height: 44,
                child: IconButton.filled(
                  tooltip: s.get('importTitle'),
                  padding: EdgeInsets.zero,
                  onPressed: busy ? null : importDocument,
                  icon: const Icon(Icons.add, size: 24),
                ),
              ),
            ];
            if (MediaQuery.textScalerOf(context).scale(25) > 35) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: controls),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: title),
                controls[0],
                const SizedBox(width: 8),
                controls[1],
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        if (searchVisible)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextField(
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: s.get('search'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onChanged: (value) => rebuild(() => search = value),
            ),
          ),
        Expanded(
          child: paths.isEmpty && directories.isEmpty
              ? Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Text(
                      s.get('empty'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: muted),
                    ),
                  ),
                )
              : search.isNotEmpty &&
                    !paths.any(
                      (p) => p.toLowerCase().contains(search.toLowerCase()),
                    ) &&
                    !directories.any(
                      (p) => p.toLowerCase().contains(search.toLowerCase()),
                    )
              ? Text(s.get('noSearchResults'))
              : SingleChildScrollView(
                  child: tree(
                    '',
                    [...paths, ...directories.map((d) => '$d/')]
                        .where(
                          (path) =>
                              path.toLowerCase().contains(search.toLowerCase()),
                        )
                        .toList()
                      ..sort(),
                  ),
                ),
        ),
      ],
    ),
  );

  Widget tree(String prefix, List<String> files) => LayoutBuilder(
    builder: (context, constraints) {
      final folders = <String>{};
      final items = <Widget>[];
      final twoColumns = cards && MediaQuery.sizeOf(context).width >= 680;
      final cardWidth = twoColumns
          ? (constraints.maxWidth - 10) / 2
          : constraints.maxWidth;
      for (final path in files) {
        final rest = path.substring(prefix.length);
        if (rest.isEmpty) continue;
        if (rest.contains('/')) {
          final name = rest.split('/').first;
          final folder = '$prefix$name/';
          if (!folders.add(folder)) continue;
          final open = expanded.contains(folder) || search.isNotEmpty;
          items.add(
            SizedBox(
              width: constraints.maxWidth,
              child: Column(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => rebuild(() {
                      if (!expanded.add(folder)) expanded.remove(folder);
                    }),
                    child: PrototypePanel(
                      radius: 12,
                      color: open ? navSurface : Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 32),
                        child: Row(
                          children: [
                            Icon(
                              open
                                  ? Icons.folder_open_outlined
                                  : Icons.folder_outlined,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Icon(
                              open ? Icons.expand_more : Icons.chevron_right,
                              size: 18,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (open)
                    Container(
                      margin: const EdgeInsets.fromLTRB(13, 8, 0, 2),
                      padding: const EdgeInsets.only(left: 10),
                      decoration: const BoxDecoration(
                        border: Border(left: BorderSide(color: line)),
                      ),
                      child: tree(
                        folder,
                        files.where((p) => p.startsWith(folder)).toList(),
                      ),
                    ),
                ],
              ),
            ),
          );
        } else {
          items.add(
            SizedBox(
              width: cardWidth,
              child: InkWell(
                borderRadius: BorderRadius.circular(cards ? 16 : 0),
                onTap: busy ? null : () => run(() => open(path)),
                child: Container(
                  constraints: BoxConstraints(minHeight: cards ? 105 : 54),
                  padding: cards
                      ? const EdgeInsets.all(14)
                      : const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                  decoration: BoxDecoration(
                    border: cards
                        ? Border.all(color: line)
                        : const Border(bottom: BorderSide(color: line)),
                    borderRadius: cards ? BorderRadius.circular(16) : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.description_outlined, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              rest,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                height: 1.4,
                              ),
                            ),
                          ),
                          fileMenu(path),
                          const Icon(Icons.chevron_right, size: 18),
                        ],
                      ),
                      if (cards) ...[
                        const SizedBox(height: 7),
                        Text(
                          sessions[path]?.text.split('\n').take(3).join('\n') ??
                              previews[path] ??
                              '',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.5,
                            color: muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        }
      }
      return Wrap(spacing: 10, runSpacing: 10, children: items);
    },
  );

  Widget gitPage() => page(
    ListView(
      children: [
        workspaceHeading(),
        for (final item in [
          ('init', Icons.create_new_folder_outlined),
          ('pull', Icons.download_outlined),
          ('add', Icons.playlist_add),
          ('commit', Icons.commit),
          ('push', Icons.upload_outlined),
          ('merge', Icons.merge),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: busy || (repository == null && item.$1 != 'init')
                  ? null
                  : () {
                      switch (item.$1) {
                        case 'init':
                          if (repository == null) {
                            run(() => command(RepositoryCommand.init));
                          } else {
                            rebuild(() => detail = 'changes');
                          }
                        case 'pull':
                          run(pullGit);
                        case 'push':
                          run(pushGit);
                        case 'merge':
                          run(mergeGit);
                        case 'add':
                          rebuild(() => detail = 'changes');
                        case 'commit':
                          run(() => command(RepositoryCommand.commit));
                        default:
                          unavailable();
                      }
                    },
              child: PrototypePanel(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: navSurface,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(item.$2, size: 22),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.get(item.$1),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              s.get('${item.$1}Description'),
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                color: muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Icon(Icons.chevron_right, size: 18),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (repository != null) ...[
          row(
            Icons.account_tree_outlined,
            repository!.branch,
            onTap: () => rebuild(() => detail = 'changes'),
          ),
          row(
            Icons.history,
            s.get('history'),
            onTap: () => rebuild(() => detail = 'history'),
          ),
        ],
        if (repository == null) Text(s.get('noRepo')),
      ],
    ),
  );

  Widget changesPage() => page(
    ListView(
      children: [
        workspaceHeading(),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: busy ? null : () => run(refresh),
            icon: const Icon(Icons.refresh),
            label: Text(s.get('refresh')),
          ),
        ),
        if (repository == null) Text(s.get('noRepo')),
        for (final staged in [false, true]) ...[
          Text(
            s.get(staged ? 'staged' : 'unstaged'),
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
          if (((staged ? repository?.staged : repository?.unstaged) ??
                  <String>[])
              .isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                s.get(staged ? 'noStagedChanges' : 'noWorktreeChanges'),
              ),
            ),
          for (final path
              in (staged ? repository?.staged : repository?.unstaged) ??
                  <String>[])
            ListTile(
              key: ValueKey('${staged ? 'staged' : 'unstaged'}:$path'),
              contentPadding: EdgeInsets.zero,
              title: Text(path),
              trailing: TextButton(
                onPressed: busy
                    ? null
                    : () => run(
                        () => command(
                          staged
                              ? RepositoryCommand.unstage
                              : RepositoryCommand.stage,
                          path: path,
                        ),
                      ),
                child: Text(s.get(staged ? 'unstage' : 'add')),
              ),
            ),
          SelectableText(
            (staged ? repository?.stagedDiff : repository?.worktreeDiff) ?? '',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
          const SizedBox(height: 16),
        ],
      ],
    ),
  );
  Widget historyPage() => page(
    ListView(
      children: [
        workspaceHeading(),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: busy ? null : () => run(refresh),
            icon: const Icon(Icons.refresh),
            label: Text(s.get('refresh')),
          ),
        ),
        if (repository?.history.isEmpty ?? true) Text(s.get('noHistory')),
        for (final entry in repository?.history ?? <String>[])
          row(Icons.commit, entry),
      ],
    ),
  );
  Widget row(
    IconData icon,
    String text, {
    VoidCallback? onTap,
    Widget? trailing,
  }) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 54),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: line)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 16))),
          trailing ?? const Icon(Icons.chevron_right, size: 18),
        ],
      ),
    ),
  );

  Widget settings() => page(
    ListView(
      children: [
        row(
          Icons.language,
          s.get('language'),
          trailing: DropdownButton<String>(
            key: const ValueKey('language'),
            value: languageChoice,
            underline: const SizedBox(),
            borderRadius: BorderRadius.circular(8),
            items: [
              for (final key in ['system', 'zh', 'en'])
                DropdownMenuItem(
                  value: key,
                  child: Text(s.get(key), style: const TextStyle(fontSize: 14)),
                ),
            ],
            onChanged: (value) {
              rebuild(() => languageChoice = value!);
              widget.onLocale(value == 'system' ? null : Locale(value!));
            },
          ),
        ),
        row(
          Icons.auto_awesome_outlined,
          s.get('models'),
          onTap: () => rebuild(() => detail = 'models'),
        ),
        row(Icons.science_outlined, s.get('experiments'), onTap: unavailable),
      ],
    ),
  );
  Widget modelsPage() => page(
    Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: unavailable, child: Text(s.get('manualAdd'))),
            FilledButton.icon(
              onPressed: unavailable,
              icon: const Icon(Icons.add, size: 18),
              label: Text(s.get('connect')),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            s.get('modelsEmpty'),
            style: const TextStyle(color: muted),
          ),
        ),
        Text(
          s.get('unavailable'),
          style: const TextStyle(fontSize: 13, color: muted),
        ),
      ],
    ),
  );

  Widget aiPage() => page(
    LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight > 220
                      ? constraints.maxHeight - 220
                      : 0,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: navSurface,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(Icons.auto_awesome_outlined, size: 22),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      s.get('chatWelcome'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      s.get('chatHint'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14, color: muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
          modelWarning(),
          const SizedBox(height: 8),
          PrototypePanel(
            radius: 20,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Column(
              children: [
                TextField(
                  controller: chatController,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(
                    hintText: s.get('chatPlaceholder'),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.all(8),
                  ),
                  style: const TextStyle(fontSize: 16),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.only(left: 8),
                        decoration: BoxDecoration(
                          color: navSurface,
                          border: Border.all(color: line),
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.description_outlined, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: DropdownButton<String>(
                                isExpanded: true,
                                value: chatDocument,
                                hint: Text(
                                  s.get('chooseDocument'),
                                  style: const TextStyle(fontSize: 13),
                                ),
                                underline: const SizedBox(),
                                items: [
                                  for (final path in paths)
                                    DropdownMenuItem(
                                      value: path,
                                      child: Text(
                                        path,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                ],
                                onChanged: (value) =>
                                    rebuild(() => chatDocument = value),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: s.get('send'),
                      onPressed: null,
                      style: IconButton.styleFrom(
                        disabledBackgroundColor: navSurface,
                        minimumSize: const Size(44, 44),
                        fixedSize: const Size(44, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.arrow_upward, size: 22),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
    width: 680,
    bottom: 12,
  );

  Widget modelWarning() {
    const icon = Icon(
      Icons.warning_amber_rounded,
      size: 18,
      color: Color(0xff705017),
    );
    final label = Text(
      s.get('modelUnavailable'),
      style: const TextStyle(fontSize: 13, color: Color(0xff705017)),
    );
    final button = TextButton(
      onPressed: () => rebuild(() => detail = 'models'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        s.get('configure'),
        style: const TextStyle(
          fontSize: 13,
          color: Color(0xff705017),
          decoration: TextDecoration.underline,
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: const Color(0xfffff4d5),
        border: Border.all(color: const Color(0xfff0dda4)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: MediaQuery.textScalerOf(context).scale(13) > 20
          ? Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [icon, label, button],
            )
          : Row(
              children: [
                icon,
                const SizedBox(width: 8),
                Expanded(child: label),
                button,
              ],
            ),
    );
  }

  Widget editor(DocumentSession session) => page(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: liveControllers[session.path] == null
              ? TextField(
                  key: ValueKey(session.path),
                  controller: controllers[session.path],
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  enableSuggestions: true,
                  autocorrect: false,
                  style: const TextStyle(fontSize: 16, height: 1.65),
                  decoration: const InputDecoration(border: InputBorder.none),
                )
              : LiveDocumentEditor(
                  key: ObjectKey(liveControllers[session.path]),
                  controller: liveControllers[session.path]!,
                ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              s.get(session.dirty ? 'dirty' : 'saved'),
              style: const TextStyle(fontSize: 13, color: muted),
            ),
            if (session.dirty)
              Text(
                draftBackup.failure == null
                    ? s.get(
                        draftBackup.pending
                            ? 'draftBackingUp'
                            : 'draftBackedUp',
                      )
                    : s.error(draftBackup.failure!),
                style: const TextStyle(fontSize: 13, color: muted),
              ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => run(() => compareDocument(session)),
              child: Text(s.get('compareDisk')),
            ),
            if (session.dirty)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() => saveDraftCopy(session)),
                child: Text(s.get('saveDraftCopy')),
              ),
            FilledButton(
              onPressed: busy ? null : () => run(() => saveDocument(session)),
              child: Text(s.get('save')),
            ),
          ],
        ),
      ],
    ),
  );
}
