part of '../main.dart';

const _treeIndent = 22.0;
final _modifiedPaths = Expando<Set<String>>();

class _DocumentRows {
  final _runs = <(int, Widget Function(int))>[];
  int length = 0;

  void add(Widget row) => addRun(1, (_) => row);

  void addRun(int count, Widget Function(int) build) {
    if (count == 0) return;
    length += count;
    _runs.add((length, build));
  }

  Widget build(int index) {
    var low = 0;
    var high = _runs.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_runs[middle].$1 <= index) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final start = low == 0 ? 0 : _runs[low - 1].$1;
    return _runs[low].$2(index - start);
  }
}

class _CardPreview extends StatefulWidget {
  const _CardPreview({
    super.key,
    required this.browser,
    required this.path,
    required this.style,
    required this.enabled,
  });

  final WorkspaceBrowser browser;
  final String path;
  final TextStyle style;
  final bool enabled;

  @override
  State<_CardPreview> createState() => _CardPreviewState();
}

class _CardPreviewState extends State<_CardPreview> {
  String? preview;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) loadPreview();
  }

  @override
  void didUpdateWidget(_CardPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.browser != oldWidget.browser || widget.path != oldWidget.path) {
      preview = null;
      if (widget.enabled) loadPreview();
    } else if (widget.enabled && !oldWidget.enabled && preview == null) {
      loadPreview();
    }
  }

  void loadPreview() {
    final browser = widget.browser;
    final path = widget.path;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          !widget.enabled ||
          widget.browser != browser ||
          widget.path != path) {
        return;
      }
      final result = await browser.preview(path);
      if (!mounted || widget.browser != browser || widget.path != path) return;
      if (preview != result) setState(() => preview = result);
    });
  }

  @override
  Widget build(BuildContext context) => Text(
    preview ?? '',
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: widget.style,
  );
}

extension _HomeViews on _HomeState {
  // Match the file row inset, including the card border.
  double get treeIconInset => cards ? 13 : 8;
  void selectHomeTab(int index) {
    // Close the current page's drawer while it still belongs to this
    // Scaffold, so neither its open flag nor its back entry follows the tab.
    homeScaffold.currentState?.closeDrawer();
    _desktopFiles.currentState?.closeIfOpen();
    _desktopOutline.currentState?.closeIfOpen();
    rebuild(() {
      navigationRevision++;
      _desktopFocusMode = false;
      tab = index;
      selected = null;
      detail = null;
    });
  }

  void back() => rebuild(() {
    navigationRevision++;
    _desktopFocusMode = false;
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

  Widget buildHome(
    _DocumentWorkspaceLayout layout, {
    required bool android,
    required bool windows,
  }) {
    final session = selected == null ? null : sessions[selected];
    final nested = selected != null || detail != null;

    final controller = liveControllers[selected];
    final overlay = layout.usesOutlineDrawer;
    final documentWidth = android ? 860.0 : double.infinity;
    final showingDocuments = session != null || !nested && tab == 0;
    final desktopDocument = windows && session != null;
    final desktopWorkspace = windows && showingDocuments;
    final findActive = session != null && documentFindActive;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final showChatControls = !nested && tab == 2;
    final showingChanges = selected == null && detail == 'changes';
    final title =
        (session == null ? null : displayPath(session.path).split('/').last) ??
        (detail == null ? 'StarMD' : s.get(detail!));
    final header = PreferredSize(
      preferredSize: Size.fromHeight(nested ? 56 : 64),
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: showingDocuments ? documentWidth : 860,
            ),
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
                  if (desktopDocument)
                    Expanded(child: desktopDocumentPath(session))
                  else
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
                  if (session != null && externalStates.containsKey(session))
                    externalIndicator(session),
                  if (showChatControls)
                    Builder(
                      builder: (context) => IconButton(
                        tooltip: s.get('chatHistory'),
                        icon: const Icon(Icons.menu),
                        onPressed: () => Scaffold.of(context).openDrawer(),
                      ),
                    ),
                  if (desktopDocument) ...[
                    IconButton(
                      key: const ValueKey('desktop-toggle-files'),
                      tooltip: s.get(
                        desktopFilesShown(layout, controller)
                            ? 'closeDocumentFiles'
                            : 'documentFiles',
                      ),
                      icon: const Icon(Icons.folder_outlined),
                      onPressed: () =>
                          toggleDesktopPane(layout, _DesktopDocumentPane.files),
                    ),
                    if (controller != null)
                      ListenableBuilder(
                        listenable: controller.input,
                        builder: (_, _) => controller.engine.sourceMode
                            ? const SizedBox.shrink()
                            : IconButton(
                                key: const ValueKey('desktop-toggle-outline'),
                                tooltip: s.get(
                                  desktopOutlineShown(layout, controller)
                                      ? 'closeOutline'
                                      : 'outline',
                                ),
                                icon: const Icon(Icons.toc),
                                onPressed: () => toggleDesktopPane(
                                  layout,
                                  _DesktopDocumentPane.outline,
                                ),
                              ),
                      ),
                    if (!overlay) ...[
                      IconButton(
                        key: const ValueKey('desktop-toggle-width'),
                        isSelected: _desktopFullWidth,
                        tooltip: s.get(
                          _desktopFullWidth
                              ? 'desktopComfortableWidth'
                              : 'desktopFullWidth',
                        ),
                        icon: const Icon(Icons.width_normal),
                        selectedIcon: const Icon(Icons.width_full),
                        onPressed: () => rebuild(
                          () => _desktopFullWidth = !_desktopFullWidth,
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('desktop-toggle-focus'),
                        isSelected: desktopFocusActive(layout),
                        tooltip: s.get(
                          desktopFocusActive(layout)
                              ? 'desktopExitFocus'
                              : 'desktopEnterFocus',
                        ),
                        icon: const Icon(Icons.fullscreen),
                        selectedIcon: const Icon(Icons.fullscreen_exit),
                        onPressed: () => toggleDesktopFocus(layout),
                      ),
                    ],
                  ] else if (controller != null)
                    ListenableBuilder(
                      listenable: controller.input,
                      builder: (ctx, _) => controller.engine.sourceMode
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: s.get(
                                !overlay && _outlinePinned
                                    ? 'closeOutline'
                                    : 'outline',
                              ),
                              icon: const Icon(Icons.toc),
                              onPressed: () {
                                if (android) {
                                  Scaffold.of(ctx).openDrawer();
                                } else if (overlay) {
                                  _desktopOutline.currentState?.open();
                                } else {
                                  rebuild(
                                    () => _outlinePinned = !_outlinePinned,
                                  );
                                }
                              },
                            ),
                    ),
                  if (session != null &&
                      controller != null &&
                      browser != null &&
                      !session.path.startsWith(LinkedDocument.keyPrefix))
                    ListenableBuilder(
                      listenable: controller.input,
                      builder: (_, _) {
                        final onPressed = canReferenceHtml(session)
                            ? () => changeHtmlReference(session, browser!)
                            : null;
                        return desktopDocument && !overlay
                            ? TextButton.icon(
                                key: const ValueKey('html-reference-insert'),
                                onPressed: onPressed,
                                icon: const Icon(Icons.add),
                                label: Text(s.get('htmlReferenceInsert')),
                              )
                            : IconButton(
                                key: const ValueKey('html-reference-insert'),
                                onPressed: onPressed,
                                icon: const Icon(Icons.add),
                                tooltip: s.get('htmlReferenceInsert'),
                              );
                      },
                    ),
                  if (controller != null)
                    IconButton(
                      key: const ValueKey('document-find-open'),
                      tooltip: s.findQuery,
                      icon: const Icon(Icons.search),
                      onPressed: documentFindCanEdit
                          ? () => openDocumentFind(layout)
                          : null,
                    ),
                  if (session != null) fileMenu(session.path),
                  if (!nested && tab == 1)
                    IconButton(
                      tooltip: s.gitAccountsTitle,
                      onPressed: busy ? null : () => run(manageGitAccounts),
                      icon: const Icon(Icons.key_outlined),
                    ),
                  if (!nested && tab < 2)
                    PopupMenuButton<String>(
                      tooltip: s.get('more'),
                      icon: const Icon(Icons.more_horiz, size: 20),
                      onSelected: (key) {
                        if (key == 'emptyFolders') {
                          rebuild(() => showEmptyFolders = !showEmptyFolders);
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
                      onPressed: () => rebuild(() => detail = 'gitTutorial'),
                      icon: const Icon(Icons.menu_book_outlined),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop ||
            controller?.dismissExpandedHtml?.call() == true ||
            _desktopFiles.currentState?.closeIfOpen() == true ||
            _desktopOutline.currentState?.closeIfOpen() == true) {
          return;
        }
        final scaffold = homeScaffold.currentState;
        if (scaffold != null && scaffold.isDrawerOpen) {
          scaffold.closeDrawer();
          return;
        }
        if (!documentFindDismiss(layout)) back();
      },
      child: Scaffold(
        key: homeScaffold,
        drawer: showChatControls
            ? chatHistoryDrawer()
            : android && controller != null && !controller.engine.sourceMode
            ? outlineDrawer(
                controller,
                () => homeScaffold.currentState?.closeDrawer(),
              )
            : null,
        appBar: showingChanges || desktopWorkspace || findActive
            ? null
            : header,
        body: LayoutBuilder(
          builder: (context, constraints) {
            // The Scaffold body is already above the keyboard. Very short
            // screens may also need the compact dock at large text sizes
            // after the keyboard closes.
            final largeText = MediaQuery.textScalerOf(context).scale(16) > 20;
            final height = constraints.maxHeight;
            final shortFind =
                findActive &&
                !desktopWorkspace &&
                (keyboardOpen && height < 520 || largeText && height < 600);
            return Column(
              children: [
                if (findActive && !desktopWorkspace)
                  SafeArea(
                    bottom: false,
                    child: documentFindPanel(layout, shortView: shortFind),
                  ),
                if (busy && !showingChanges)
                  const LinearProgressIndicator(minHeight: 2),
                if (remoteCancellation != null)
                  TextButton(
                    onPressed: cancellingRemote ? null : cancelRemote,
                    child: Text(
                      s.get(
                        cancellingRemote ? 'cancellingRemote' : 'cancelRemote',
                      ),
                    ),
                  ),
                Expanded(
                  child: RevealPage(
                    tab: desktopDocument ? 0 : tab,
                    detail: desktopDocument ? null : selected ?? detail,
                    pages: [
                      () => windows
                          ? desktopDocumentWorkspace(
                              layout,
                              desktopDocument ? session : null,
                              header: findActive
                                  ? documentFindPanel(layout)
                                  : desktopWorkspace
                                  ? header.child
                                  : null,
                            )
                          : documents(width: documentWidth),
                      gitPage,
                      aiPage,
                      settings,
                    ],
                    detailPage: desktopDocument
                        ? null
                        : session != null
                        ? ExcludeFocus(
                            excluding: documentLocked(session.path),
                            child: AbsorbPointer(
                              absorbing: documentLocked(session.path),
                              child: editor(
                                session,
                                width: documentWidth,
                                layout: layout,
                                showActions: !shortFind,
                              ),
                            ),
                          )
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
            );
          },
        ),
        bottomNavigationBar: nested || windows && !overlay
            ? null
            : PrototypeNavigation(
                labels: ['MD', 'Git', 'AI', s.get('me')],
                selected: tab,
                onSelect: selectHomeTab,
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
        : (await store.scan(
            excludeDirectory: workspaces.isHidden,
            allowPartial: true,
          )).directories;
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
    if (directoryLocked(p.join(store.root.path, folder))) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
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
      if (directoryLocked(p.join(store.root.path, target))) {
        throw const AppError(AppErrorCode.repositoryBusy);
      }
      if (workspaces.isHidden(p.join(store.root.path, target))) {
        throw const AppError(AppErrorCode.invalidPath);
      }
      await store.createDirectory(target);
      await refreshChanged([target]);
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
    if (!picked.isContentUri && workspaces.isPrivateBackup(picked.source)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    if (Platform.isWindows && !picked.isContentUri) {
      final parent = File(picked.source).parent;
      final store = DocumentStore(parent, workspace.queue);
      final file = await store.resolve(picked.name);
      if (!await file.exists()) {
        throw const AppError(AppErrorCode.linkAccessLost);
      }
      if (!mounted || workspace != activeStore) return;
      if (p.equals(parent.path, workspace.root.absolute.path)) {
        await refreshChanged([picked.name]);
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
      await refreshChanged([relative]);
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

  Widget documents({required double width}) =>
      page(documentBrowser(), width: width, side: 20);

  Widget documentBrowser({bool desktop = false}) => _DocumentBrowserPane(
    header: _DocumentHeader(
      key: desktop ? _desktopFileHeader : ValueKey(workspaces.activeId),
      dismissDrawer: desktop
          ? () => _desktopFiles.currentState?.closeIfOpen() == true
          : null,
      strings: s,
      initialQuery: search,
      onSearch: (value) => rebuild(() => search = value),
      onImport: busy ? null : importDocument,
    ),
    tree: _WorkspaceFileTree(browser: browser, buildList: documentList),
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

  Widget documentList(double width, WorkspaceBrowser? collection) {
    final rows = _DocumentRows()
      ..add(documentWorkspaceBar())
      ..add(backupEntry())
      ..add(const SizedBox(height: 18));
    final groups = workspaceGroups
        .where((group) => group.$2.isNotEmpty)
        .toList();
    final foldersFirst = models.value.foldersFirst;
    final orderedGroups = foldersFirst ? groups.reversed : groups;

    Widget heading(String key) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(s.get(key), style: Theme.of(context).textTheme.titleSmall),
    );
    rows.add(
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
    );
    if (!Platform.isWindows && linkedDocuments.isNotEmpty) {
      rows.add(heading('linkedDocuments'));
      final matches = linkedDocuments.values
          .where(
            (link) => link.name.toLowerCase().contains(search.toLowerCase()),
          )
          .toList();
      rows.addRun(matches.length, (index) {
        final link = matches[index];
        return fileContextMenu(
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
            onTap: busy || documentLocked(link.key)
                ? null
                : () => run(() => open(link.key)),
          ),
        );
      });
    }
    for (final (group, entries) in orderedGroups) {
      final project = group == 'documentProjects';
      if (project) {
        rows.add(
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
                  style: TextStyle(color: context.secondaryText, fontSize: 13),
                ),
              ],
            ),
          ),
        );
      }
      for (final entry in entries) {
        rows.add(workspaceRoot(entry, width: width, project: project));
        if (entry.id == workspaces.activeId &&
            !directoryLocked(activeStore.root.absolute.path) &&
            (workspaceRootExpanded || search.isNotEmpty)) {
          addDocumentRows(rows, collection, width, project: project);
        }
      }
    }
    return ListView.builder(
      key: PageStorageKey(('document-list', workspaces.activeId)),
      itemCount: rows.length,
      itemBuilder: (context, index) => rows.build(index),
    );
  }

  Widget workspaceRoot(
    WorkspaceEntry entry, {
    required double width,
    required bool project,
  }) {
    final rootIndent = project ? _treeIndent : 0.0;
    final active = entry.id == workspaces.activeId;
    final open = active && (workspaceRootExpanded || search.isNotEmpty);
    final locked = directoryLocked(
      workspaces.store(entry.id).root.absolute.path,
    );
    return directoryActions(
      entry.id,
      '',
      entryLabel(entry),
      ListTile(
        key: ValueKey('workspace-root:${entry.id}'),
        contentPadding: EdgeInsetsDirectional.only(start: rootIndent, end: 4),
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
                constraints: BoxConstraints(maxWidth: width * .26),
                child: Text(
                  repository!.branch,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.secondaryText, fontSize: 13),
                ),
              ),
            if (locked)
              browserDeleting()
            else
              Icon(
                open ? Icons.expand_more : Icons.chevron_right,
                size: 18,
                color: context.secondaryText,
              ),
          ],
        ),
        onTap: busy || locked
            ? null
            : () {
                if (active) {
                  rebuild(() => workspaceRootExpanded = !workspaceRootExpanded);
                } else {
                  run(() => selectWorkspace(entry.id));
                }
              },
      ),
    );
  }

  void addDocumentRows(
    _DocumentRows rows,
    WorkspaceBrowser? collection,
    double width, {
    required bool project,
  }) {
    final initialIndent = (project ? 2 : 1) * _treeIndent - treeIconInset;
    if (collection == null ||
        collection.discovering ||
        (collection.page('') == null && !collection.unreadable(''))) {
      rows.add(browserNotice('browserDiscovering'));
    }
    if (collection == null) return;
    if (collection.incomplete || collection.unreadable('')) {
      rows.add(browserNotice('listingIncomplete', retry: true));
    }

    final expandedByParent = <String, List<String>>{};
    for (final path in expanded) {
      final directory = path.substring(0, path.length - 1);
      (expandedByParent[documentParent(directory)] ??= []).add(directory);
    }
    for (final children in expandedByParent.values) {
      children.sort();
    }

    final searching = search.isNotEmpty;
    final matchingFolders = <String, Set<String>>{};
    final matchingFiles = <String, List<String>>{};
    if (searching) {
      final query = search.toLowerCase();
      void addFolder(String path) {
        while (path.isNotEmpty) {
          final parent = documentParent(path);
          if (!(matchingFolders[parent] ??= {}).add(path)) return;
          path = parent;
        }
      }

      for (final path in collection.browsableFiles) {
        if (!path.toLowerCase().contains(query)) continue;
        final parent = documentParent(path);
        (matchingFiles[parent] ??= []).add(path);
        addFolder(parent);
      }
      if (showEmptyFolders) {
        for (final directory in collection.directories) {
          if (directory.toLowerCase().contains(query)) addFolder(directory);
        }
      }
      for (final files in matchingFiles.values) {
        files.sort();
      }
    }

    final firstRow = rows.length;
    final snapshot = repository;
    final modified = snapshot == null
        ? const <String>{}
        : _modifiedPaths[snapshot] ??= snapshot.unstaged.toSet();

    void addDirectory(String directory, int depth) {
      final page = collection.page(directory);
      final indent = (initialIndent + depth * _treeIndent).clamp(
        0.0,
        (width - 180).clamp(0.0, width),
      );
      final folders = searching
          ? ((matchingFolders[directory]?.toList() ?? <String>[])..sort())
          : showEmptyFolders
          ? page?.directories ?? const <String>[]
          : collection.visibleDirectories(directory);
      final files = searching
          ? matchingFiles[directory] ?? const <String>[]
          : page?.browsableFiles ?? const <String>[];
      if (page == null && !searching) {
        if (collection.unreadable(directory)) {
          if (directory.isNotEmpty) {
            rows.add(browserNotice('browserUnreadable', indent: indent));
          }
        } else if (directory.isNotEmpty) {
          rows.add(browserNotice('browserDiscovering', indent: indent));
        }
        return;
      }

      // A collapsed run shares one index range, even in a very wide directory.
      var start = 0;
      void addCollapsed(int end) {
        final offset = start;
        rows.addRun(
          end - start,
          (index) =>
              documentFolder(folders[offset + index], indent, open: false),
        );
      }

      if (searching) {
        for (final folder in folders) {
          rows.addRun(1, (_) => documentFolder(folder, indent, open: true));
          if (!directoryLocked(p.join(activeStore.root.path, folder))) {
            addDirectory(folder, depth + 1);
          }
        }
      } else {
        for (final folder in expandedByParent[directory] ?? const <String>[]) {
          final index = documentFolderIndex(folders, folder, start);
          if (index == -1) continue;
          addCollapsed(index);
          rows.addRun(1, (_) => documentFolder(folder, indent, open: true));
          if (!directoryLocked(p.join(activeStore.root.path, folder))) {
            addDirectory(folder, depth + 1);
          }
          start = index + 1;
        }
        addCollapsed(folders.length);
      }
      final columns = cards && width - indent >= 620 ? 2 : 1;
      rows.addRun((files.length + columns - 1) ~/ columns, (index) {
        final offset = index * columns;
        Widget file(String path) => documentFile(path, collection, modified);
        return Padding(
          padding: EdgeInsetsDirectional.fromSTEB(indent, 0, 0, 10),
          child: columns == 1
              ? file(files[offset])
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: file(files[offset])),
                    const SizedBox(width: 10),
                    Expanded(
                      child: offset + 1 < files.length
                          ? file(files[offset + 1])
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
        );
      });

      if (directory.isNotEmpty && folders.isEmpty && files.isEmpty) {
        rows.add(browserNotice('empty', indent: indent));
      }
    }

    addDirectory('', 0);
    if (firstRow == rows.length &&
        collection.discovered &&
        !collection.incomplete &&
        (Platform.isWindows || linkedDocuments.isEmpty || searching)) {
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            s.get(searching ? 'noSearchResults' : 'empty'),
            textAlign: TextAlign.center,
            style: TextStyle(color: context.secondaryText),
          ),
        ),
      );
    }
  }

  int documentFolderIndex(List<String> folders, String path, int start) {
    var low = start;
    var high = folders.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (folders[middle].compareTo(path) < 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low < folders.length && folders[low] == path ? low : -1;
  }

  String documentParent(String path) {
    final slash = path.lastIndexOf('/');
    return slash == -1 ? '' : path.substring(0, slash);
  }

  Widget browserNotice(String key, {bool retry = false, double indent = 0}) =>
      Padding(
        padding: EdgeInsetsDirectional.fromSTEB(indent + 8, 4, 4, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                s.get(key),
                style: TextStyle(color: context.secondaryText),
              ),
            ),
            if (retry)
              TextButton(
                onPressed: busy ? null : () => run(refresh),
                child: Text(s.get('refresh')),
              ),
          ],
        ),
      );

  Widget browserDeleting() => Tooltip(
    message: s.get('browserDeleting'),
    child: const SizedBox.square(
      dimension: 16,
      child: CircularProgressIndicator(strokeWidth: 2),
    ),
  );

  Widget documentFolder(String directory, double indent, {required bool open}) {
    final name = directory.split('/').last;
    final locked = directoryLocked(
      p.join(activeStore.root.absolute.path, directory),
    );
    return KeyedSubtree(
      key: ValueKey('directory:$directory'),
      child: Padding(
        padding: EdgeInsetsDirectional.only(start: indent, bottom: 10),
        child: directoryActions(
          workspaces.activeId,
          directory,
          name,
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: busy || locked || search.isNotEmpty
                ? null
                : () {
                    final key = '$directory/';
                    rebuild(() {
                      if (!expanded.add(key)) expanded.remove(key);
                    });
                    final collection = browser;
                    if (expanded.contains(key) && collection != null) {
                      unawaited(collection.load(directory));
                    }
                  },
            child: Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: context.ruleColor)),
              ),
              padding: EdgeInsetsDirectional.fromSTEB(treeIconInset, 10, 4, 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Row(
                  children: [
                    Icon(
                      open ? Icons.folder_open_outlined : Icons.folder_outlined,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (locked)
                      browserDeleting()
                    else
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
      ),
    );
  }

  Widget documentFile(
    String path,
    WorkspaceBrowser collection,
    Set<String> modified,
  ) {
    final locked = documentLocked(path);
    if (WorkspaceResourceKind.of(path) case final resource?) {
      final tile = ListTile(
        key: ValueKey('document:$path'),
        leading: Icon(
          resource == WorkspaceResourceKind.html
              ? Icons.web_outlined
              : Icons.code,
        ),
        title: Text(p.posix.basename(path)),
        subtitle: path.contains('/') ? Text(path) : null,
        onTap: busy || locked
            ? null
            : () {
                _desktopFiles.currentState?.closeIfOpen();
                openWorkspaceResource(path, collection);
              },
      );
      if (resource != WorkspaceResourceKind.html ||
          Theme.of(context).platform != TargetPlatform.windows ||
          !canReferenceHtml(sessions[selected]) ||
          locked) {
        return tile;
      }
      return Draggable<_WorkspaceHtmlDrag>(
        dragAnchorStrategy: pointerDragAnchorStrategy,
        data: (browser: collection, path: path),
        maxSimultaneousDrags: 1,
        feedback: Material(
          elevation: 4,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(p.posix.basename(path)),
          ),
        ),
        child: tile,
      );
    }
    final openPath = sessionPath(path);
    final session = sessions[openPath];
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    final active = windows && selected == openPath;
    final unsaved = windows && session?.dirty == true;
    final previewStyle = TextStyle(
      fontSize: 14,
      height: 1.5,
      color: context.secondaryText,
    );
    return KeyedSubtree(
      key: ValueKey('document:$path'),
      child: Semantics(
        selected: active ? true : null,
        child: fileContextMenu(
          path,
          InkWell(
            borderRadius: BorderRadius.circular(cards ? 12 : 0),
            onTap: busy || locked
                ? null
                : () {
                    _desktopFiles.currentState?.closeIfOpen();
                    run(() => open(path));
                  },
            child: Container(
              constraints: BoxConstraints(minHeight: cards ? 72 : 54),
              padding: cards
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
                  : const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              decoration: BoxDecoration(
                color: active
                    ? Theme.of(context).colorScheme.secondaryContainer
                    : null,
                border: cards
                    ? Border.all(color: context.ruleColor)
                    : Border(bottom: BorderSide(color: context.ruleColor)),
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
                          path.split('/').last,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            height: 1.4,
                          ),
                        ),
                      ),
                      if (unsaved)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Tooltip(
                            message: s.get('dirty'),
                            excludeFromSemantics: true,
                            child: Icon(
                              Icons.circle,
                              size: 8,
                              color: Theme.of(context).colorScheme.primary,
                              semanticLabel: s.get('dirty'),
                            ),
                          ),
                        ),
                      if (modified.contains(path))
                        Text(
                          s.get('documentModified'),
                          style: TextStyle(
                            fontSize: 12,
                            color: context.secondaryText,
                          ),
                        ),
                      if (locked) browserDeleting() else fileMenu(path),
                    ],
                  ),
                  if (search.isNotEmpty && path.contains('/'))
                    Text(
                      path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: previewStyle,
                    ),
                  if (cards) ...[
                    const SizedBox(height: 7),
                    if (session != null)
                      Text(
                        session.text.substring(
                          0,
                          session.text.length.clamp(0, 512),
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: previewStyle,
                      )
                    else if (!locked)
                      _CardPreview(
                        key: ValueKey(collection.previewRevision(path)),
                        browser: collection,
                        path: path,
                        style: previewStyle,
                        enabled:
                            !busy &&
                            tab == 0 &&
                            selected == null &&
                            detail == null,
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
                  onPressed: busy || repositoryLocked
                      ? null
                      : () => run(() => chooseBranch(currentProjectOnly: true)),
                  icon: const _BranchIcon(),
                  label: Text(s.get('switchBranch')),
                ),
                TextButton.icon(
                  onPressed: busy || repositoryLocked
                      ? null
                      : () => run(createGitBranch),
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
              writes: false,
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
            gitAction(
              'push',
              Icons.upload_outlined,
              () => run(pushGit),
              count: snapshot.unpushedCount ?? 0,
              subtitle: snapshot.unpushedCount == null
                  ? s.get('gitUnknownUpstream')
                  : null,
            ),
            gitAction(
              'gitRemoteSettings',
              Icons.settings_outlined,
              () => run(editRemote),
              subtitle: gitSession.description(s, remoteSettings?.selected),
            ),
          ],
          gitAction(
            'gitClone',
            Icons.account_tree_outlined,
            () => run(importGit),
          ),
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
    bool writes = true,
    int count = 0,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
    leading: Icon(icon),
    title: Text(
      s.get(key),
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
    subtitle: Text(subtitle ?? s.get('${key}Description')),
    trailing: count == 0
        ? const Icon(Icons.chevron_right, size: 18)
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              _pushCount(count),
              const Icon(Icons.chevron_right, size: 18),
            ],
          ),
    onTap: busy || (writes && repositoryLocked) ? null : action,
  );

  Widget _pushCount(int count) {
    final colors = GitDiffPalette.of(context);
    final value = MaterialLocalizations.of(context).formatDecimal(count);
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('push-badge'),
        constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: colors.accent,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            value,
            key: const ValueKey('push-count'),
            semanticsLabel: s.unpushedCommits(count, value),
            style: TextStyle(
              color: colors.onAccent,
              fontSize: 13,
              height: 1,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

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

  Widget changesPage() => GitChangesPage(
    key: ValueKey(activeStore.root.path),
    strings: s,
    workspace: workspaceLabel,
    repository: repository,
    error: repositoryReadError == null ? null : s.error(repositoryReadError!),
    busy: busy,
    locked: repositoryLocked,
    onBack: back,
    onRefresh: () => run(refresh),
    onChange: (path, staged) => run(
      () => command(
        staged ? RepositoryCommand.unstage : RepositoryCommand.stage,
        path: path,
      ),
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
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: const Icon(Icons.key_outlined, size: 22),
          title: Text(s.gitAccountsTitle),
          subtitle: Text(
            s.gitAccountTotal(
              gitAccounts.accounts.length,
              MaterialLocalizations.of(context)
                  .formatDecimal(gitAccounts.accounts.length),
            ),
          ),
          trailing: const Icon(Icons.chevron_right, size: 18),
          onTap: busy ? null : () => run(manageGitAccounts),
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

  Widget modelsPage() => page(
    ModelsPage(
      registry: models,
      sessions: {...conversations.values, ...inactiveChats}.toList(),
    ),
  );

  Widget aiPage() => page(
    ChatPage(
      key: ObjectKey(activeChat),
      session: activeChat,
      directories: directories,
      workspaceName: workspaceLabel,
      contextLabel:
          p.equals(activeChat.workspace, activeStore.root.absolute.path)
          ? workspaceLabel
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
      enabled: !busy && browser?.discovered == true,
      responder: widget.chatResponder ?? aiService,
      openWiki: Platform.isWindows ? () => run(openWiki) : null,
      reviewWiki: openWiki,
      wikiAuthorization: Platform.isWindows
          ? () => WikiWorkspace(activeStore, workspaces.managed).authorization()
          : null,
      configure: () => rebuild(() => detail = 'models'),
    ),
    width: 680,
    bottom: 12,
  );

  bool showSaveFailure(DocumentSession session) =>
      session.dirty &&
      !externalStates.containsKey(session) &&
      saveFailures.containsKey(session);

  Widget saveCopyButton(DocumentSession session) => TextButton(
    onPressed: busy ? null : () => run(() => saveDocumentCopy(session)),
    child: Text(s.get('saveDocumentCopy')),
  );

  Widget editor(
    DocumentSession session, {
    required double width,
    required _DocumentWorkspaceLayout layout,
    bool showActions = true,
  }) {
    final controller = liveControllers[session.path];
    return page(
      Row(
        children: [
          if (_outlinePinned &&
              !layout.usesOutlineDrawer &&
              controller != null &&
              !controller.engine.sourceMode)
            SizedBox(
              width: 238,
              child: outline(
                controller,
                () => rebuild(() => _outlinePinned = false),
              ),
            ),
          Expanded(
            key: const ValueKey('document-content-pane'),
            child: documentEditorPane(
              session,
              layout: layout,
              showActions: showActions,
            ),
          ),
        ],
      ),
      width: width,
    );
  }

  Widget documentEditorPane(
    DocumentSession session, {
    required _DocumentWorkspaceLayout layout,
    bool showActions = true,
  }) => _DocumentEditorPane(
    editor: documentEditor(session, layout),
    notices: [
      if (externalStates.containsKey(session)) externalBanner(session),
      if (showSaveFailure(session))
        Text(
          "${s.get('saveFailed')} · ${s.error(saveFailures[session]!)}",
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ],
    actions: showActions ? documentActions(session) : null,
  );

  Widget documentEditor(
    DocumentSession session,
    _DocumentWorkspaceLayout layout,
  ) {
    final controller = liveControllers[session.path];
    final collection = browser;
    final localReference =
        collection != null &&
        !session.path.startsWith(LinkedDocument.keyPrefix);
    final editor = controller == null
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
            key: Theme.of(context).platform == TargetPlatform.windows
                ? const ValueKey('windows-live-document-editor')
                : ObjectKey(controller),
            controller: controller,
            surfaceKey: editorKey,
            documentPath: localReference ? session.path : null,
            workspaceReferences: localReference
                ? WorkspaceReferences(collection)
                : null,
            currentDocument: () =>
                mounted &&
                identical(browser, collection) &&
                identical(sessions[selected], session) &&
                !documentLocked(session.path),
            onHtmlReferenceEdit: !localReference
                ? null
                : (reference, range, revision, remove) {
                    if (controller.engine.revision != revision) return;
                    unawaited(
                      changeHtmlReference(
                        session,
                        collection,
                        original: reference,
                        range: range,
                        remove: remove,
                      ),
                    );
                  },
            onInsertHtmlReference: localReference && canReferenceHtml(session)
                ? () => changeHtmlReference(session, collection)
                : null,
            previewReturnFocus: () => documentFindSheetOpen(layout)
                ? _documentSearch.resultsFocus
                : null,
            coveredByWorkspaceOverlay:
                Theme.of(context).platform == TargetPlatform.windows &&
                (_htmlReferencePickerOpen ||
                    documentFindSheetOpen(layout) ||
                    (layout.usesOutlineDrawer &&
                        (_desktopFiles.currentState?.coversEditor == true ||
                            _desktopOutline.currentState?.coversEditor ==
                                true))),
            searchHighlights:
                documentFindActive &&
                    identical(controller, _documentSearch.document)
                ? _documentSearch.highlights
                : null,
            onOpenLink: (destination) =>
                run(() => followLink(session, destination)),
            onPreviewHtml:
                kDebugMode && (Platform.isWindows || Platform.isAndroid)
                ? (html) => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => HtmlPreviewPage(html: html),
                    ),
                  )
                : null,
          );
    if (Theme.of(context).platform != TargetPlatform.windows ||
        !localReference ||
        controller == null) {
      return editor;
    }
    return DragTarget<_WorkspaceHtmlDrag>(
      onWillAcceptWithDetails: (details) =>
          canReferenceHtml(session) &&
          identical(details.data.browser, collection),
      onAcceptWithDetails: (details) {
        final anchor =
            editorKey.currentState?.sourceAtGlobalPosition(details.offset) ??
            controller.engine.selection.extent;
        unawaited(
          changeHtmlReference(
            session,
            collection,
            sourceFile: details.data.path,
            dropAnchor: anchor,
          ),
        );
      },
      builder: (_, _, _) => editor,
    );
  }

  Widget documentActions(DocumentSession session) => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (session.dirty)
        Text(
          s.get('dirty'),
          style: TextStyle(fontSize: 13, color: context.secondaryText),
        ),
      if (editingBackup.failureFor(session) case final error?)
        Text(
          s.error(error),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      TextButton(
        onPressed: busy ? null : () => run(() => compareDocument(session)),
        child: Text(s.get('compareDisk')),
      ),
      if (!session.path.startsWith(LinkedDocument.keyPrefix) &&
          controllers[session.path]?.selection.isValid == true &&
          controllers[session.path]?.selection.isCollapsed == false)
        TextButton(
          onPressed:
              busy ||
                  browser?.discovered != true ||
                  browser?.files.contains(session.path) != true
              ? null
              : () => referenceSelection(session),
          child: Text(s.get('aiReferenceSelection')),
        ),
      if (showSaveFailure(session)) saveCopyButton(session),
      FilledButton(
        onPressed: busy ? null : () => run(() => saveDocument(session)),
        child: Text(s.get(showSaveFailure(session) ? 'retrySave' : 'save')),
      ),
    ],
  );
}
