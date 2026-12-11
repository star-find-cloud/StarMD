part of '../main.dart';

const _treeIndent = 22.0;

extension _HomeViews on _HomeState {
  // Match the file row inset, including the card border.
  double get treeIconInset => cards ? 13 : 8;
  void back() => rebuild(() {
    navigationRevision++;
    selected = null;
    detail = null;
  });
  Widget page(
    Widget child, {
    double width = 860,
    double bottom = 24,
    double side = 16,
    Alignment alignment = Alignment.center,
  }) => Align(
    alignment: alignment,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Padding(
        padding: EdgeInsets.fromLTRB(side, 12, side, bottom),
        child: child,
      ),
    ),
  );
  Future<void> experimentsInfo() async {
    await showPanelDialog<void>(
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

    final controller = liveControllers[selected];
    final overlay = Theme.of(context).platform == TargetPlatform.android;
    final showChatControls = !nested && tab == 2;
    final title =
        (session == null ? null : displayPath(session.path).split('/').last) ??
        (detail == null ? 'StarMD' : s.get(detail!));
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final scaffold = homeScaffold.currentState;
        if (scaffold != null && scaffold.isDrawerOpen) {
          scaffold.closeDrawer();
          return;
        }
        back();
      },
      child: Scaffold(
        key: homeScaffold,
        drawer: showChatControls
            ? chatHistoryDrawer()
            : overlay && controller != null && !controller.engine.sourceMode
            ? Drawer(
                backgroundColor: context.panelColor,
                surfaceTintColor: Colors.transparent,
                child: SafeArea(
                  child: Builder(
                    builder: (ctx) => outline(
                      controller,
                      () => Scaffold.of(ctx).closeDrawer(),
                    ),
                  ),
                ),
              )
            : null,
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(nested ? 56 : 64),
          child: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: Container(
                  height: nested ? 56 : 64,
                  padding: EdgeInsets.symmetric(horizontal: nested ? 16 : 20),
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
                      else ...[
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
                      if (session != null &&
                          (automaticWrites.contains(session) ||
                              manualWrites.contains(session)))
                        SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(
                            key: const ValueKey('document-saving'),
                            strokeWidth: 2,
                            semanticsLabel: s.get('savingDocument'),
                          ),
                        )
                      else if (session != null && session.dirty)
                        Icon(
                          Icons.circle,
                          key: const ValueKey('document-dirty'),
                          size: 8,
                          semanticLabel: s.get('dirty'),
                        ),
                      if (session != null &&
                          externalStates.containsKey(session))
                        externalIndicator(session),
                      if (showChatControls)
                        Builder(
                          builder: (context) => IconButton(
                            tooltip: s.get('chatHistory'),
                            icon: const Icon(Icons.menu),
                            onPressed: () => Scaffold.of(context).openDrawer(),
                          ),
                        ),
                      if (controller != null)
                        ListenableBuilder(
                          listenable: controller.input,
                          builder: (ctx, _) => controller.engine.sourceMode
                              ? const SizedBox.shrink()
                              : IconButton(
                                  tooltip: s.get(
                                    !overlay && outlineOpen
                                        ? 'closeOutline'
                                        : 'outline',
                                  ),
                                  icon: const Icon(Icons.toc),
                                  onPressed: () {
                                    if (overlay) {
                                      Scaffold.of(ctx).openDrawer();
                                    } else {
                                      rebuild(() => outlineOpen = !outlineOpen);
                                    }
                                  },
                                ),
                        ),
                      if (session != null) fileMenu(session.path),
                      if (!nested && tab < 2)
                        PopupMenuButton<String>(
                          tooltip: s.get('more'),
                          icon: const Icon(Icons.more_horiz, size: 20),
                          onSelected: (key) {
                            if (key == 'emptyFolders') {
                              rebuild(
                                () => showEmptyFolders = !showEmptyFolders,
                              );
                            } else if (key == 'workspace') {
                              run(chooseWorkspace);
                            } else {
                              run(refresh);
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'workspace',
                              child: Text(s.get('workspace')),
                            ),
                            PopupMenuItem(
                              value: 'refresh',
                              child: Text(s.get('refresh')),
                            ),
                            if (tab == 0)
                              PopupMenuItem(
                                value: 'emptyFolders',
                                child: Text(
                                  s.get(
                                    showEmptyFolders
                                        ? 'hideEmptyFolders'
                                        : 'showEmptyFolders',
                                  ),
                                ),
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
              child: RevealPage(
                tab: tab,
                detail: selected ?? detail,
                pages: [documents, gitPage, aiPage, settings],
                detailPage: session != null
                    ? editor(session)
                    : switch (detail) {
                        'preferences' => preferencesPage(),
                        'models' => modelsPage(),
                        'trash' => trashPage(),
                        'changes' => changesPage(),
                        'history' => historyPage(),
                        'gitTutorial' => gitTutorialPage(),
                        _ => null,
                      },
              ),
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
    for (final chat in chats.where(
      (chat) => chat.hasHistory || archived && chat.draft.text.isNotEmpty,
    )) {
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
                  leading: deleteChatButton(
                    chat,
                    afterDelete: () => Navigator.pop(context),
                  ),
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
                    selectedColor: context.foreground,
                    selectedTileColor: context.panelColor,
                    contentPadding: const EdgeInsetsDirectional.only(
                      start: 34,
                      end: 10,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (chat.lastMessageAt != null)
                          Text(
                            s.chatAge(
                              DateTime.now().difference(chat.lastMessageAt!),
                            ),
                            style: const TextStyle(
                              color: Color(0xff727882),
                              fontSize: 11,
                            ),
                          ),
                        deleteChatButton(chat),
                      ],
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
    showPanelDialog<void>(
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
    final create = await showActionPanel<bool>(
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
      await openWorkspaceDirectory(authorizeRoot: true);
      return;
    }
    final current = id == workspaces.activeId;
    final store = current ? activeStore : workspaces.store(id);
    final folders = current
        ? directories
        : (await store.scan(excludeDirectory: workspaces.isHidden)).directories;
    if (!mounted) return;
    final entry = workspaces.entryForRoot(store.root.absolute.path)!;
    final folder = await showActionPanel<String>(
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
            backgroundColor: context.surfaceColor,
            foregroundColor: context.foreground,
            minimumSize: const Size.fromHeight(44),
            side: BorderSide(color: context.ruleColor),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: Icon(icon, size: 18),
          label: Text(s.get(label)),
          onPressed: busy ? null : onPressed,
        );
    return Drawer(
      backgroundColor: context.panelColor,
      surfaceTintColor: Colors.transparent,
      semanticLabel: s.get('chatHistory'),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (historyFailure case final failure?)
              ListTile(
                title: Text(s.get(failure)),
                trailing: failure == 'chatHistorySaveFailed'
                    ? IconButton(
                        tooltip: s.get('retrySave'),
                        icon: const Icon(Icons.refresh),
                        onPressed: saveHistoryInBackground,
                      )
                    : null,
              ),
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
                      style: TextStyle(color: context.secondaryText),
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
                  if (chats.any(
                    (c) => !c.hasHistory && c.draft.text.isNotEmpty,
                  ))
                    Builder(
                      builder: (drawer) => IconButton(
                        tooltip: s.get('chatDrafts'),
                        icon: const Icon(Icons.edit_note),
                        onPressed: () {
                          Scaffold.of(drawer).closeDrawer();
                          showChatDrafts();
                        },
                      ),
                    ),
                  if (inactiveChats.any(
                    (chat) =>
                        chat.archived &&
                        (chat.hasHistory || chat.draft.text.isNotEmpty),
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
    final choice = await showActionPanel<String>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: context.ruleColor),
        ),
        backgroundColor: Colors.white,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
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
                    Icon(item.$2, size: 22),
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

  Future<void> openDocumentReference(LinkedDocument picked) async {
    final workspace = activeStore;
    if (Platform.isWindows && !picked.isContentUri) {
      final parent = File(picked.source).parent;
      final store = DocumentStore(parent, workspace.queue);
      final file = await store.resolve(picked.name);
      if (!await file.exists()) {
        throw const AppError(AppErrorCode.linkAccessLost);
      }
      if (!mounted || workspace != activeStore) return;
      if (p.equals(parent.path, workspace.root.absolute.path)) {
        await refresh();
      } else {
        if (!mounted || !await activateDirectory(parent.path)) return;
      }
      if (mounted) await open(picked.name, reread: true);
      return;
    }
    if (!picked.isContentUri &&
        p.isWithin(workspace.root.absolute.path, picked.source)) {
      final relative = p
          .split(p.relative(picked.source, from: workspace.root.absolute.path))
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
  }

  Future<void> addDocumentEntry(String choice) => run(() async {
    if (choice == 'localImport') {
      final workspace = activeStore;
      final picked = await LinkedDocument.pick();
      if (picked == null || !mounted || workspace != activeStore) return;
      await openDocumentReference(picked);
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

  Widget documents() => page(
    Column(
      children: [
        _DocumentHeader(
          key: ValueKey(workspaces.activeId),
          strings: s,
          initialQuery: search,
          onSearch: (value) => rebuild(() => search = value),
          onImport: busy ? null : importDocument,
        ),
        const SizedBox(height: 4),
        Expanded(
          child: ListView(
            children: [
              documentWorkspaceBar(),
              recoveryNotice(),
              const SizedBox(height: 18),
              workspaceTree(),
            ],
          ),
        ),
      ],
    ),
    side: 20,
  );

  Widget documentWorkspaceBar({bool git = false}) {
    final snapshot = repository;
    final title = snapshot == null
        ? workspaceLabel
        : '$workspaceLabel / ${snapshot.branch}';
    final status = snapshot == null ? null : remoteCheckLabel;
    return Material(
      color: context.panelColor,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: git
            ? const ValueKey('git-workspace-picker')
            : snapshot == null
            ? null
            : const ValueKey('document-branch'),
        onTap: busy
            ? null
            : () => run(
                git
                    ? pickGitWorkspace
                    : snapshot == null
                    ? chooseWorkspace
                    : chooseBranch,
              ),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              if (snapshot == null)
                Icon(
                  Icons.folder_outlined,
                  size: 21,
                  color: context.secondaryText,
                )
              else
                const _BranchIcon(),
              const SizedBox(width: 9),
              Expanded(
                flex: 3,
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (status != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: Tooltip(
                    message: status,
                    child: Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        color: context.secondaryText,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(Icons.expand_more, size: 18, color: context.secondaryText),
            ],
          ),
        ),
      ),
    );
  }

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.end,
          children: [
            Semantics(
              header: true,
              child: Text(
                s.get('documentFiles'),
                style: TextStyle(
                  color: context.secondaryText,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Tooltip(
              message: s.get(
                foldersFirst ? 'showProjectsFirst' : 'showFoldersFirst',
              ),
              child: TextButton.icon(
                key: const ValueKey('document-group-order'),
                style: TextButton.styleFrom(
                  foregroundColor: context.secondaryText,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                icon: const Icon(Icons.swap_vert, size: 16),
                label: Text(
                  s.get(foldersFirst ? 'foldersFirst' : 'projectsFirst'),
                ),
                onPressed: busy
                    ? null
                    : () => run(
                        () => models.setDisplay(foldersFirst: !foldersFirst),
                      ),
              ),
            ),
          ],
        ),
        if (!Platform.isWindows && linkedDocuments.isNotEmpty) ...[
          heading('linkedDocuments'),
          for (final link in linkedDocuments.values.where(
            (link) => link.name.toLowerCase().contains(search.toLowerCase()),
          ))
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
          if (group == 'documentProjects')
            Container(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_outlined,
                    size: 21,
                    color: context.secondaryText,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      s.get(group),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    MaterialLocalizations.of(context)
                        .formatDecimal(entries.length),
                    style: TextStyle(
                      color: context.secondaryText,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          for (final entry in entries)
            workspaceRoot(entry, project: group == 'documentProjects'),
        ],
      ],
    );
  }

  Widget workspaceRoot(WorkspaceEntry entry, {required bool project}) {
    final rootIndent = project ? _treeIndent : 0.0;
    final active = entry.id == workspaces.activeId;
    final open = active && (workspaceRootExpanded || search.isNotEmpty);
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
            contentPadding: EdgeInsetsDirectional.only(
              start: rootIndent,
              end: 4,
            ),
            minTileHeight: project ? 52 : 48,
            minLeadingWidth: 24,
            horizontalTitleGap: 10,
            shape: Border(top: BorderSide(color: context.ruleColor)),
            leading: Icon(
              open ? Icons.folder_open_outlined : Icons.folder_outlined,
              size: 21,
              color: context.secondaryText,
            ),
            title: Text(
              entryLabel(entry),
              style: TextStyle(
                fontSize: 14,
                fontWeight: project ? FontWeight.w600 : FontWeight.w700,
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (project && active && repository != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .26,
                    ),
                    child: Text(
                      repository!.branch,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.secondaryText,
                        fontSize: 13,
                      ),
                    ),
                  ),
                Icon(
                  open ? Icons.expand_more : Icons.chevron_right,
                  size: 18,
                  color: context.secondaryText,
                ),
              ],
            ),
            onTap: busy
                ? null
                : () {
                    if (active) {
                      rebuild(
                        () => workspaceRootExpanded = !workspaceRootExpanded,
                      );
                    } else {
                      run(() => selectWorkspace(entry.id));
                    }
                  },
          ),
        ),
        if (open)
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: rootIndent + _treeIndent - treeIconInset,
            ),
            child: documentTree(),
          ),
      ],
    );
  }

  Widget documentTree() {
    final entries = [
      ...paths,
      if (showEmptyFolders)
        for (final dir in directories) '$dir/',
    ]..sort();
    if (entries.isEmpty) {
      if (!Platform.isWindows &&
          linkedDocuments.isNotEmpty &&
          directories.isEmpty) {
        return const SizedBox.shrink();
      }
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            s.get('empty'),
            textAlign: TextAlign.center,
            style: TextStyle(color: context.secondaryText),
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
      final twoColumns = cards && constraints.maxWidth >= 620;
      // Reduce the step gradually for deep trees to leave room for row actions.
      final childIndent = ((constraints.maxWidth - 180) / 3).clamp(
        0.0,
        _treeIndent,
      );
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
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: context.ruleColor),
                          ),
                        ),
                        padding: EdgeInsetsDirectional.fromSTEB(
                          treeIconInset,
                          10,
                          4,
                          10,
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
                    Padding(
                      padding: EdgeInsetsDirectional.fromSTEB(
                        childIndent / 2,
                        8,
                        0,
                        2,
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: BorderDirectional(
                            start: BorderSide(color: context.ruleColor),
                          ),
                        ),
                        child: Padding(
                          padding: EdgeInsetsDirectional.only(
                            start: childIndent / 2,
                          ),
                          child: tree(
                            folder,
                            files.where((p) => p.startsWith(folder)).toList(),
                          ),
                        ),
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
                  borderRadius: BorderRadius.circular(cards ? 12 : 0),
                  onTap: busy ? null : () => run(() => open(path)),
                  child: Container(
                    constraints: BoxConstraints(minHeight: cards ? 72 : 54),
                    padding: cards
                        ? const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          )
                        : const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                    decoration: BoxDecoration(
                      border: cards
                          ? Border.all(color: context.ruleColor)
                          : Border(
                              bottom: BorderSide(color: context.ruleColor),
                            ),
                      borderRadius: cards ? BorderRadius.circular(12) : null,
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
                            if (repository?.unstaged.contains(path) == true)
                              Text(
                                s.get('documentModified'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.secondaryText,
                                ),
                              ),
                            fileMenu(path),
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
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.5,
                              color: context.secondaryText,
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

  Future<void> openWiki([WikiProposal? proposal]) async {
    final workspace = WikiWorkspace(activeStore, workspaces.managed);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WikiPage(
          workspace: workspace,
          proposal: proposal,
          onProposalApplied: activeChat.proposalStateChanged,
          bootstrap: wikiBuild,
          draft: (path) =>
              sessions[path]?.dirty == true ? sessions[path]!.text : null,
        ),
      ),
    );
    if (mounted) await refresh();
  }

  Future<void> pickGitWorkspace() async {
    final id = await pickWorkspace(browse: false);
    if (!mounted || id == null || id == workspaces.activeId) return;
    await selectWorkspace(id);
  }

  Widget gitPage() => page(
    SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Tooltip(
            message: s.get('gitWorkspacePicker'),
            child: documentWorkspaceBar(git: true),
          ),
          if (repository != null)
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () => run(() => chooseBranch(currentProjectOnly: true)),
                  icon: const _BranchIcon(),
                  label: Text(s.get('switchBranch')),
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
              const Icon(Icons.folder_outlined, size: 22),
              s.get('openEnclosingRepository'),
              onTap: busy
                  ? null
                  : () => run(() async {
                      await openEnclosingRepository(root);
                    }),
            ),
          if (canInitializeRepository)
            gitAction(
              'init',
              Icons.create_new_folder_outlined,
              () => run(() => command(RepositoryCommand.init)),
            ),
          if (repository case final snapshot?) ...[
            sectionLabel('workingTree'),
            gitAction(
              'add',
              Icons.playlist_add,
              () => rebuild(() => detail = 'changes'),
              subtitle:
                  '${s.get("unstaged")} · ${snapshot.unstaged.length}    ${s.get("staged")} · ${snapshot.staged.length}',
            ),
            gitAction(
              'commit',
              Icons.commit,
              () => run(() => command(RepositoryCommand.commit)),
            ),
            gitAction('merge', Icons.merge, () => run(mergeGit)),
            sectionLabel('remoteSync'),
            gitAction('pull', Icons.download_outlined, () => run(pullGit)),
            gitAction('push', Icons.upload_outlined, () => run(pushGit)),
          ],
          if (repository != null) ...[
            row(
              const _BranchIcon(),
              repository!.branch,
              onTap: () => rebuild(() => detail = 'changes'),
            ),
            row(
              const Icon(Icons.history, size: 22),
              s.get('history'),
              onTap: () => rebuild(() => detail = 'history'),
            ),
          ],
        ],
      ),
    ),
    side: 20,
    alignment: Alignment.topCenter,
  );

  Widget sectionLabel(String key) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
    child: Semantics(
      header: true,
      child: Text(s.get(key), style: Theme.of(context).textTheme.titleSmall),
    ),
  );

  Widget gitAction(
    String key,
    IconData icon,
    VoidCallback action, {
    String? subtitle,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
    leading: Icon(icon),
    title: Text(
      s.get(key),
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
    subtitle: Text(subtitle ?? s.get('${key}Description')),
    trailing: const Icon(Icons.chevron_right, size: 18),
    onTap: busy ? null : action,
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
          row(const Icon(Icons.commit, size: 22), entry),
      ],
    ),
  );
  Widget row(
    Widget icon,
    String text, {
    VoidCallback? onTap,
    Widget? trailing,
  }) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 54),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.ruleColor)),
      ),
      child: Row(
        children: [
          icon,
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
          const Icon(Icons.tune, size: 22),
          s.get('preferences'),
          onTap: () => rebuild(() => detail = 'preferences'),
        ),
        row(
          const Icon(Icons.language, size: 22),
          s.get('language'),
          trailing: DropdownButton<String>(
            key: const ValueKey('language'),
            dropdownColor: Colors.white,
            selectedItemBuilder: (_) => [
              for (final key in ['system', 'zh', 'en'])
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(s.get(key), style: const TextStyle(fontSize: 14)),
                ),
            ],
            value: languageChoice,
            underline: const SizedBox(),
            borderRadius: BorderRadius.circular(8),
            items: [
              for (final key in ['system', 'zh', 'en'])
                DropdownMenuItem(
                  value: key,
                  child: Text(
                    s.get(key),
                    style: const TextStyle(fontSize: 14, color: ink),
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) changeDisplay(language: value);
            },
          ),
        ),
        row(
          const Icon(Icons.auto_awesome_outlined, size: 22),
          s.get('models'),
          onTap: () => rebuild(() => detail = 'models'),
        ),
        row(
          const Icon(Icons.delete_outline, size: 22),
          s.get('trash'),
          onTap: () => rebuild(() => detail = 'trash'),
        ),
        if (defaultTargetPlatform == TargetPlatform.android &&
            widget.diagnostics != null)
          row(
            const Icon(Icons.file_download_outlined, size: 22),
            s.get('diagnosticExport'),
            onTap: exportingDiagnostics ? null : saveDiagnosticLog,
            trailing: exportingDiagnostics
                ? SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: s.get('diagnosticExportPending'),
                    ),
                  )
                : null,
          ),
        row(
          const Icon(Icons.science_outlined, size: 22),
          s.get('experiments'),
          onTap: experimentsInfo,
        ),
        if (appBuildName case final version?)
          row(
            const Icon(Icons.info_outline, size: 22),
            s.get('about'),
            trailing: Text(
              appBuildNumber == null ? version : '$version+$appBuildNumber',
            ),
          ),
      ],
    ),
  );

  Future<void> saveDiagnosticLog() async {
    final diagnostics = widget.diagnostics;
    if (diagnostics == null || exportingDiagnostics) return;
    rebuild(() => exportingDiagnostics = true);
    try {
      final saved = await exportDiagnosticLog(await diagnostics.snapshot());
      if (mounted && saved) showMessage(s.get('diagnosticExportSaved'));
    } catch (error, stack) {
      diagnostics.record(DiagnosticStage.export, error, stack);
      if (mounted) showMessage(s.get('diagnosticExportFailed'));
    } finally {
      if (mounted) rebuild(() => exportingDiagnostics = false);
    }
  }

  Widget preferencesPage() => page(
    ListView(
      children: [
        row(
          const Icon(Icons.dark_mode_outlined, size: 22),
          s.get('darkTheme'),
          onTap: busy
              ? null
              : () => run(() => models.setDisplay(dark: !models.value.dark)),
          trailing: Switch(
            key: const ValueKey('dark-theme'),
            value: models.value.dark,
            onChanged: busy
                ? null
                : (value) => run(() => models.setDisplay(dark: value)),
          ),
        ),
        sectionLabel('documentLayout'),
        for (final useCards in [true, false])
          ListTile(
            leading: Icon(useCards ? Icons.grid_view_outlined : Icons.list),
            title: Text(s.get(useCards ? 'cards' : 'list')),
            selected: cards == useCards,
            trailing: cards == useCards ? const Icon(Icons.check) : null,
            onTap: () => changeDisplay(useCards: useCards),
          ),
        if (supportsAutoSave) ...[
          sectionLabel('editorSettings'),
          SwitchListTile(
            key: const ValueKey('auto-save'),
            secondary: const Icon(Icons.save_outlined),
            title: Text(s.get('autoSave')),
            subtitle: Text(s.get('autoSaveDescription')),
            value: models.value.autoSave,
            onChanged: busy
                ? null
                : (value) => run(() => models.setDisplay(autoSave: value)),
          ),
        ],
      ],
    ),
  );

  String get remoteCheckLabel {
    final check =
        lastPull[(activeStore.root.absolute.path, repository?.branch)];
    if (check == null) return s.get('noRemoteCheck');
    final local = MaterialLocalizations.of(context);
    return s
        .get('lastPull')
        .replaceAll('{result}', s.get(check.resultKey))
        .replaceAll('{date}', local.formatCompactDate(check.time))
        .replaceAll(
          '{time}',
          local.formatTimeOfDay(TimeOfDay.fromDateTime(check.time)),
        );
  }

  Widget modelsPage() => page(ModelsPage(registry: models));

  Widget aiPage() => page(
    ChatPage(
      key: ObjectKey(activeChat),
      session: activeChat,
      directories: directories,
      workspaceName: workspaceLabel,
      contextLabel:
          p.equals(activeChat.workspace, activeStore.root.absolute.path)
          ? [
              workspaceTitle,
              if (repository != null)
                remoteCheckLabel
              else
                s.get(canInitializeRepository ? 'noRepo' : 'branchUnavailable'),
            ].join(' · ')
          : null,
      switchFolder: switchChatFolder,
      focusDraft: focusChatDraft,
      openWorkspace: Platform.isWindows
          ? () => run(() async {
              if (!mounted) return;
              await openWorkspaceDirectory(authorizeRoot: true);
            })
          : null,
      models: models,
      enabled: !busy,
      responder: widget.chatResponder ?? aiService,
      reviewPatch: (proposal) => reviewAiPatch(proposal, activeChat.workspace),
      openWiki: Platform.isWindows ? () => run(openWiki) : null,
      reviewWiki: openWiki,
      wikiAuthorization: Platform.isWindows
          ? () => WikiWorkspace(activeStore, workspaces.managed).authorization()
          : null,
      reviewGit: (proposal) =>
          run(() => reviewAiGit(proposal, activeChat.workspace)),
      openGit:
          repository == null ||
              !p.equals(activeChat.workspace, activeStore.root.absolute.path)
          ? null
          : () => rebuild(() {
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
    Row(
      children: [
        if (outlineOpen &&
            Theme.of(context).platform != TargetPlatform.android &&
            liveControllers[session.path]?.engine.sourceMode == false)
          SizedBox(
            width: (MediaQuery.sizeOf(context).width * .32).clamp(100.0, 238.0),
            child: outline(
              liveControllers[session.path]!,
              () => rebuild(() => outlineOpen = false),
            ),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (externalStates.containsKey(session)) externalBanner(session),
              if (session.dirty &&
                  !externalStates.containsKey(session) &&
                  saveFailures.containsKey(session))
                Text(
                  "${s.get('saveFailed')} · ${s.error(saveFailures[session]!)}",
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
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
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                        ),
                      )
                    : LiveDocumentEditor(
                        key: ObjectKey(liveControllers[session.path]),
                        controller: liveControllers[session.path]!,
                        surfaceKey: editorKey,
                        onOpenLink: (destination) =>
                            run(() => followLink(session, destination)),
                        onPreviewHtml:
                            kDebugMode &&
                                (Platform.isWindows || Platform.isAndroid)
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
                  if (session.dirty)
                    Text(
                      s.get('dirty'),
                      style: TextStyle(
                        fontSize: 13,
                        color: context.secondaryText,
                      ),
                    ),
                  if (session.dirty)
                    Text(
                      draftBackup.failureFor(session) == null
                          ? s.get(
                              draftBackup.isPending(session)
                                  ? 'draftBackingUp'
                                  : 'draftBackedUp',
                            )
                          : s.error(draftBackup.failureFor(session)!),
                      style: TextStyle(
                        fontSize: 13,
                        color: context.secondaryText,
                      ),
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
                      onPressed: busy
                          ? null
                          : () => referenceSelection(session),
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
                    onPressed: busy
                        ? null
                        : () => run(() => saveDocument(session)),
                    child: Text(
                      s.get(
                        session.dirty &&
                                saveFailures.containsKey(session) &&
                                !externalStates.containsKey(session)
                            ? 'retrySave'
                            : 'save',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
    width: outlineOpen ? 1100 : 860,
  );
}
