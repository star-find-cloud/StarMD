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
  Future<void> experimentsInfo() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.get('experiments')),
        content: Text(s.get('experimentsInfo')),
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
    final showChatControls = !nested && tab == 2;
    final title =
        (session == null ? null : displayPath(session.path).split('/').last) ??
        (detail == null
            ? ['StarMD', 'Git', 'AI', s.get('me')][tab]
            : s.get(detail!));
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: Scaffold(
        drawer: showChatControls ? chatHistoryDrawer() : null,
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
                      else if (showChatControls)
                        Builder(
                          builder: (context) => IconButton(
                            tooltip: s.get('chatHistory'),
                            icon: const Icon(Icons.menu),
                            onPressed: () => Scaffold.of(context).openDrawer(),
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
                      if (!nested && tab == 1)
                        IconButton(
                          tooltip: s.get('gitTutorial'),
                          onPressed: () =>
                              rebuild(() => detail = 'gitTutorial'),
                          icon: const Icon(Icons.menu_book_outlined),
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
                      'trash' => trashPage(),
                      'changes' => changesPage(),
                      'history' => historyPage(),
                      'gitTutorial' => gitTutorialPage(),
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

  String historyFolderName(ChatSession chat) {
    final entry = workspaces.entryForRoot(chat.workspace);
    final root = entry == null ? p.basename(chat.workspace) : entryLabel(entry);
    return chat.folder?.isNotEmpty == true ? '$root / ${chat.folder}' : root;
  }

  Future<void> openHistoryChat(ChatSession chat) async {
    if (!chat.available) return;
    final changed =
        chat.workspace != activeChat.workspace ||
        chat.folder != activeChat.folder;
    if (chat.workspace != activeChat.workspace) {
      final entry = workspaces.entryForRoot(chat.workspace);
      if (entry == null) return;
      await requireSavedDocuments();
      if (!mounted) return;
      await selectWorkspace(entry.id);
      if (!mounted) return;
    }
    selectChat(chat);
    if (changed) workspaceNotice(historyFolderName(chat));
  }

  List<Widget> chatHistoryFolders(
    Iterable<ChatSession> chats, {
    bool archived = false,
  }) {
    final query = archived ? '' : historyQuery?.trim().toLowerCase() ?? '';
    final folders = <(String, String), List<ChatSession>>{};
    for (final chat in chats.where((chat) => chat.hasHistory)) {
      if (query.isNotEmpty &&
          !historyFolderName(chat).toLowerCase().contains(query) &&
          !chat.title.toLowerCase().contains(query)) {
        continue;
      }
      (folders[(chat.workspace, chat.folder ?? '')] ??= []).add(chat);
    }
    for (final group in folders.values) {
      if (historyByName == true) {
        group.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      } else {
        group.sort(
          (a, b) => (b.lastMessageAt?.microsecondsSinceEpoch ?? 0).compareTo(
            a.lastMessageAt?.microsecondsSinceEpoch ?? 0,
          ),
        );
      }
    }
    return [
      for (final group in folders.entries)
        ExpansionTile(
          key: ValueKey((group.key, query.isNotEmpty)),
          initiallyExpanded:
              query.isNotEmpty ||
              (!archived &&
                  group.key == (activeChat.workspace, activeChat.folder ?? '')),
          dense: true,
          showTrailingIcon: false,
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 10),
          leading: const Icon(
            Icons.folder_open_outlined,
            color: Color(0xff4382ff),
            size: 20,
          ),
          title: Tooltip(
            message: p.join(group.key.$1, group.key.$2),
            child: Text(historyFolderName(group.value.first)),
          ),
          childrenPadding: EdgeInsets.zero,
          children: [
            for (final chat in group.value)
              if (archived)
                ExpansionTile(
                  title: Text(
                    chat.title.isEmpty ? s.get('chatNew') : chat.title,
                  ),
                  children: [
                    for (final turn in chat.turns)
                      ListTile(
                        title: SelectableText(turn.request.prompt),
                        subtitle: SelectableText(turn.response),
                      ),
                    if (chat.draft.text.isNotEmpty)
                      ListTile(
                        title: Text(s.get('chatDraft')),
                        subtitle: SelectableText(chat.draft.text),
                      ),
                  ],
                )
              else
                ListenableBuilder(
                  key: ObjectKey(chat),
                  listenable: chat,
                  builder: (context, _) => ListTile(
                    dense: true,
                    selected: identical(chat, activeChat),
                    selectedColor: ink,
                    selectedTileColor: const Color(0xffeceef0),
                    contentPadding: const EdgeInsetsDirectional.only(
                      start: 34,
                      end: 10,
                    ),
                    trailing: chat.lastMessageAt == null
                        ? null
                        : Text(
                            s.chatAge(
                              DateTime.now().difference(chat.lastMessageAt!),
                            ),
                            style: const TextStyle(
                              color: Color(0xff727882),
                              fontSize: 11,
                            ),
                          ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    title: Text(
                      chat.title.isEmpty ? s.get('chatNew') : chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: busy
                        ? null
                        : () {
                            Scaffold.of(context).closeDrawer();
                            run(() => openHistoryChat(chat));
                          },
                  ),
                ),
          ],
        ),
    ];
  }

  void showArchivedChats() {
    showDialog<void>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('chatArchived')),
        children: chatHistoryFolders(
          inactiveChats.where((c) => c.archived),
          archived: true,
        ),
      ),
    );
  }

  Future<void> newHistoryWorkspace() async {
    final create = await showDialog<bool>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('chatNewWorkspace')),
        children: [
          for (final (value, label) in [
            (false, 'chatExistingWorkspace'),
            (true, 'newDirectory'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, value),
              child: Text(s.get(label)),
            ),
        ],
      ),
    );
    if (create == null || !mounted) return;
    final id = create ? workspaces.activeId : await pickWorkspace();
    if (id == null || !mounted) return;
    if (id == 'openDirectory') {
      await requireSavedDocuments();
      if (mounted) await openWorkspaceDirectory(authorizeRoot: true);
      return;
    }
    final current = id == workspaces.activeId;
    final store = current ? activeStore : workspaces.store(id);
    final folders = current
        ? directories
        : (await store.scan(excludeDirectory: workspaces.isHidden)).directories;
    if (!mounted) return;
    final entry = workspaces.entryForRoot(store.root.absolute.path)!;
    final folder = await showDialog<String>(
      context: context,
      builder: (_) => ChatFolderDialog(
        directories: folders,
        selected: current ? activeChat.folder : null,
        rootLabel: entryLabel(entry),
        parentPicker: create,
      ),
    );
    if (folder == null || !mounted) return;
    var target = folder;
    if (create) {
      final name = await form(
        ['directoryName'],
        validate: (values) =>
            DocumentStore.validRelativePath(values.first) &&
                !values.first.contains('/')
            ? null
            : s.error(AppErrorCode.invalidPath),
      );
      if (name == null || !mounted) return;
      target = folder.isEmpty ? name.first : '$folder/${name.first}';
      if (workspaces.isHidden(p.join(store.root.path, target))) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      await store.createDirectory(target);
      await refresh();
    } else if (!current) {
      await requireSavedDocuments();
      if (!mounted) return;
      await selectWorkspace(id);
    }
    if (mounted) switchChatFolder(target);
  }

  Widget chatHistoryDrawer() {
    final chats = {
      activeChat,
      ...conversations.values,
      ...inactiveChats,
    }.where((chat) => chat.available);
    Widget action(String label, IconData icon, VoidCallback onPressed) =>
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: ink,
            minimumSize: const Size.fromHeight(44),
            side: const BorderSide(color: line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: Icon(icon, size: 18),
          label: Text(s.get(label)),
          onPressed: busy ? null : onPressed,
        );
    return Drawer(
      backgroundColor: const Color(0xfff8f9fa),
      semanticLabel: s.get('chatHistory'),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
              child: Builder(
                builder: (context) => Column(
                  children: [
                    action('chatNew', Icons.add_comment_outlined, () {
                      Scaffold.of(context).closeDrawer();
                      newChat();
                    }),
                    const SizedBox(height: 6),
                    action(
                      'chatNewWorkspace',
                      Icons.create_new_folder_outlined,
                      () {
                        Scaffold.of(context).closeDrawer();
                        run(newHistoryWorkspace);
                      },
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      s.get('workspace'),
                      style: const TextStyle(color: muted),
                    ),
                  ),
                  IconButton(
                    tooltip: s.get('chatSearch'),
                    icon: const Icon(Icons.search, size: 18),
                    onPressed: () => rebuild(
                      () => historyQuery = historyQuery == null ? '' : null,
                    ),
                  ),
                  PopupMenuButton<bool>(
                    tooltip: s.get('chatSort'),
                    icon: const Icon(Icons.tune, size: 18),
                    initialValue: historyByName == true,
                    onSelected: (value) => rebuild(() => historyByName = value),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: false,
                        child: Text(s.get('chatRecent')),
                      ),
                      PopupMenuItem(
                        value: true,
                        child: Text(s.get('chatName')),
                      ),
                    ],
                  ),
                  if (inactiveChats.any(
                    (chat) => chat.archived && chat.hasHistory,
                  ))
                    IconButton(
                      tooltip: s.get('chatArchived'),
                      icon: const Icon(Icons.archive_outlined, size: 18),
                      onPressed: showArchivedChats,
                    ),
                  Builder(
                    builder: (context) => CloseButton(
                      onPressed: () => Scaffold.of(context).closeDrawer(),
                    ),
                  ),
                ],
              ),
            ),
            if (historyQuery != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: TextFormField(
                  initialValue: historyQuery,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: s.get('chatSearch'),
                    isDense: true,
                  ),
                  onChanged: (value) => rebuild(() => historyQuery = value),
                ),
              ),
            Expanded(
              child: ListenableBuilder(
                listenable: activeChat,
                builder: (_, _) => ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  children: chatHistoryFolders(chats),
                ),
              ),
            ),
          ],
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
    await addDocumentEntry(choice);
  }

  Future<void> addDocumentEntry(String choice) => run(() async {
    if (choice == 'localImport') {
      final workspace = activeStore;
      final picked = await LinkedDocument.pick();
      if (picked == null || !mounted || workspace != activeStore) return;
      if (!picked.isContentUri &&
          p.isWithin(workspace.root.absolute.path, picked.source)) {
        final relative = p
            .split(
              p.relative(picked.source, from: workspace.root.absolute.path),
            )
            .join('/');
        await refresh();
        if (!mounted || workspace != activeStore) return;
        revealParents(relative);
        await open(relative, reread: true);
        return;
      }
      final existing = linkedDocuments.values
          .where(picked.sameSource)
          .firstOrNull;
      if (existing != null) {
        await open(existing.key);
      } else {
        await open(picked.key, register: picked);
      }
      return;
    }
    final directory = await chooseTargetDirectory();
    if (directory == null || !mounted) return;
    await createInDirectory(
      workspaces.activeId,
      directory,
      choice,
      allowPath: true,
    );
  });

  void openBranchPicker(
    BuildContext buttonContext, {
    bool currentProjectOnly = false,
  }) {
    final box = buttonContext.findRenderObject() as RenderBox;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    run(() => chooseBranch(anchor, currentProjectOnly: currentProjectOnly));
  }

  Widget documents() => page(
    Column(
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: repository != null
              ? Builder(
                  builder: (buttonContext) => TextButton.icon(
                    key: const ValueKey('document-branch'),
                    onPressed: busy
                        ? null
                        : () => openBranchPicker(buttonContext),
                    icon: const Icon(Icons.account_tree_outlined, size: 18),
                    label: Text(
                      workspaceTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Text(
                    workspaceLabel,
                    style: const TextStyle(color: muted),
                  ),
                ),
        ),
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
                onSelect: (index) => changeDisplay(useCards: index == 0),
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
        Expanded(child: workspaceTree()),
      ],
    ),
  );

  List<(String, List<WorkspaceEntry>)> get workspaceGroups {
    final entries = workspaces.entries;
    return [
      for (final projects in [true, false])
        (
          projects ? 'documentProjects' : 'documentDirectories',
          entries
              .where((entry) => projectIds.contains(entry.id) == projects)
              .toList(),
        ),
    ];
  }

  Widget workspaceTree() {
    final groups = workspaceGroups
        .where((group) => group.$2.isNotEmpty)
        .toList();
    final foldersFirst = models.value.foldersFirst;
    final orderedGroups = foldersFirst ? groups.reversed : groups;

    Widget heading(String key) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(s.get(key), style: Theme.of(context).textTheme.titleSmall),
    );
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (linkedDocuments.isNotEmpty) ...[
            heading('linkedDocuments'),
            for (final link in linkedDocuments.values)
              fileContextMenu(
                link.key,
                ListTile(
                  trailing: fileMenu(link.key),
                  leading: const Icon(Icons.link),
                  title: Text(link.name),
                  subtitle: Text(
                    link.source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: busy ? null : () => run(() => open(link.key)),
                ),
              ),
          ],
          for (final (group, entries) in orderedGroups) ...[
            if (groups.length > 1 && group == orderedGroups.first.$1)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Tooltip(
                  message: s.get(
                    foldersFirst ? 'showProjectsFirst' : 'showFoldersFirst',
                  ),
                  child: OutlinedButton.icon(
                    key: const ValueKey('document-group-order'),
                    icon: const Icon(Icons.swap_vert, size: 18),
                    label: Text(s.get(group)),
                    onPressed: busy
                        ? null
                        : () => run(
                            () =>
                                models.setDisplay(foldersFirst: !foldersFirst),
                          ),
                  ),
                ),
              )
            else
              heading(group),
            for (final entry in entries) workspaceRoot(entry),
          ],
        ],
      ),
    );
  }

  Widget workspaceRoot(WorkspaceEntry entry) {
    final active = entry.id == workspaces.activeId;
    final open = active && workspaceRootExpanded;
    return Column(
      key: ValueKey(entry.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        directoryActions(
          entry.id,
          '',
          entryLabel(entry),
          ListTile(
            key: ValueKey('workspace-root:${entry.id}'),
            leading: Icon(
              open ? Icons.folder_open_outlined : Icons.folder_outlined,
            ),
            title: Text(entryLabel(entry)),
            trailing: Icon(open ? Icons.expand_more : Icons.chevron_right),
            onTap: busy
                ? null
                : () {
                    if (active) {
                      rebuild(
                        () => workspaceRootExpanded = !workspaceRootExpanded,
                      );
                    } else {
                      run(() async {
                        await requireSavedDocuments();
                        if (mounted) await selectWorkspace(entry.id);
                      });
                    }
                  },
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16),
            child: documentTree(),
          ),
      ],
    );
  }

  Widget documentTree() {
    final entries = [...paths, ...emptyDirectories]..sort();
    if (entries.isEmpty) {
      if (linkedDocuments.isNotEmpty && directories.isEmpty)
        return const SizedBox.shrink();
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            s.get('empty'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted),
          ),
        ),
      );
    }
    final query = search.toLowerCase();
    final matches = query.isEmpty
        ? entries
        : entries.where((path) => path.toLowerCase().contains(query)).toList();
    if (matches.isEmpty) return Text(s.get('noSearchResults'));
    return tree('', matches);
  }

  Widget tree(String prefix, List<String> files) => LayoutBuilder(
    builder: (context, constraints) {
      final folders = <String>{};
      final folderRows = <Widget>[];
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
          folderRows.add(
            SizedBox(
              key: ValueKey(folder),
              width: constraints.maxWidth,
              child: Column(
                children: [
                  directoryActions(
                    workspaces.activeId,
                    folder.substring(0, folder.length - 1),
                    name,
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
              child: fileContextMenu(
                path,
                InkWell(
                  borderRadius: BorderRadius.circular(cards ? 16 : 0),
                  onTap: busy ? null : () => run(() => open(path)),
                  child: Container(
                    constraints: BoxConstraints(minHeight: cards ? 105 : 54),
                    padding: cards
                        ? const EdgeInsets.all(14)
                        : const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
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
                            sessions[path]?.text
                                    .split('\n')
                                    .take(3)
                                    .join('\n') ??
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
            ),
          );
        }
      }
      return SizedBox(
        width: constraints.maxWidth,
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [...folderRows, ...items],
        ),
      );
    },
  );

  Widget gitPage() => page(
    ListView(
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: PopupMenuButton<String>(
            key: const ValueKey('git-workspace-picker'),
            color: Theme.of(context).scaffoldBackgroundColor,
            tooltip: s.get('gitWorkspacePicker'),
            enabled: !busy,
            position: PopupMenuPosition.under,
            onSelected: (id) {
              if (id == workspaces.activeId) return;
              run(() async {
                await draftBackup.flush();
                if (mounted) await selectWorkspace(id);
              });
            },
            itemBuilder: (_) => [
              for (final (group, entries) in workspaceGroups)
                if (entries.isNotEmpty) ...[
                  PopupMenuItem<String>(
                    enabled: false,
                    height: 32,
                    child: Text(
                      s.get(group),
                      style: const TextStyle(color: muted),
                    ),
                  ),
                  for (final entry in entries)
                    CheckedPopupMenuItem<String>(
                      value: entry.id,
                      checked: entry.id == workspaces.activeId,
                      child: Text(entryLabel(entry)),
                    ),
                ],
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.folder_open_outlined, size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      workspaceTitle,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down, size: 18),
                ],
              ),
            ),
          ),
        ),
        if (repository != null)
          Wrap(
            spacing: 8,
            children: [
              Builder(
                builder: (buttonContext) => TextButton.icon(
                  onPressed: busy
                      ? null
                      : () => openBranchPicker(
                          buttonContext,
                          currentProjectOnly: true,
                        ),
                  icon: const Icon(Icons.account_tree_outlined),
                  label: Text(s.get('switchBranch')),
                ),
              ),
              TextButton.icon(
                onPressed: busy ? null : () => run(createGitBranch),
                icon: const Icon(Icons.add),
                label: Text(s.get('newBranch')),
              ),
            ],
          ),
        if (repositoryReadError case final error?) ...[
          Text(s.error(error)),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: busy ? null : () => run(refresh),
              icon: const Icon(Icons.refresh),
              label: Text(s.get('refresh')),
            ),
          ),
        ],
        if (enclosingRepository case final root?)
          row(
            Icons.folder_outlined,
            s.get('openEnclosingRepository'),
            onTap: busy
                ? null
                : () => run(() async {
                    await openEnclosingRepository(root);
                  }),
          ),
        for (final item in [
          if (canInitializeRepository)
            ('init', Icons.create_new_folder_outlined),
          if (repository != null) ...[
            ('pull', Icons.download_outlined),
            ('add', Icons.playlist_add),
            ('commit', Icons.commit),
            ('push', Icons.upload_outlined),
            ('merge', Icons.merge),
          ],
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: busy
                  ? null
                  : () {
                      switch (item.$1) {
                        case 'init':
                          run(() => command(RepositoryCommand.init));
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
      ],
    ),
  );

  Widget gitTutorialPage() => page(
    ListView(
      key: const ValueKey('git-tutorial-content'),
      children: [
        for (final section in [
          'gitTutorialWorkspace',
          'gitTutorialStage',
          'gitTutorialCommit',
          'gitTutorialSync',
        ]) ...[
          Semantics(
            header: true,
            child: Text(
              s.get(section),
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            s.get('${section}Body'),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
        ],
      ],
    ),
    width: 720,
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
        if (repositoryReadError case final error?)
          Text(s.error(error))
        else if (repository == null)
          Text(s.get('noRepo')),
        if (repositoryReadError == null)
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
              (staged ? repository?.stagedDiff : repository?.worktreeDiff) ??
                  '',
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
        if (repositoryReadError case final error?)
          Text(s.error(error))
        else if (repository?.history.isEmpty ?? true)
          Text(s.get('noHistory')),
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
              if (value != null) changeDisplay(language: value);
            },
          ),
        ),
        row(
          Icons.auto_awesome_outlined,
          s.get('models'),
          onTap: () => rebuild(() => detail = 'models'),
        ),
        row(
          Icons.delete_outline,
          s.get('trash'),
          onTap: () => rebuild(() => detail = 'trash'),
        ),
        row(
          Icons.science_outlined,
          s.get('experiments'),
          onTap: experimentsInfo,
        ),
      ],
    ),
  );
  Widget modelsPage() => page(ModelsPage(registry: models));

  Widget aiPage() => page(
    ChatPage(
      key: ObjectKey(activeChat),
      session: activeChat,
      directories: directories,
      workspaceName: workspaceLabel,
      switchFolder: switchChatFolder,
      openWorkspace: Platform.isWindows
          ? () => run(() async {
              await requireSavedDocuments();
              if (!mounted) return;
              await openWorkspaceDirectory(authorizeRoot: true);
            })
          : null,
      models: models,
      enabled: !busy,
      responder: widget.chatResponder ?? aiService,
      reviewPatch: (proposal) => reviewAiPatch(proposal, activeChat.workspace),
      reviewGit: (proposal) =>
          run(() => reviewAiGit(proposal, activeChat.workspace)),
      openGit: () => rebuild(() {
        selected = null;
        detail = null;
        tab = 1;
      }),
      configure: () => rebuild(() => detail = 'models'),
    ),
    width: 680,
    bottom: 12,
  );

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
                  onPreviewHtml:
                      kDebugMode && (Platform.isWindows || Platform.isAndroid)
                      ? (html) => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => HtmlPreviewPage(html: html),
                          ),
                        )
                      : null,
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
            if (!session.path.startsWith(LinkedDocument.keyPrefix) &&
                controllers[session.path]?.selection.isValid == true &&
                controllers[session.path]?.selection.isCollapsed == false)
              TextButton(
                onPressed: busy ? null : () => referenceSelection(session),
                child: Text(s.get('aiReferenceSelection')),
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
