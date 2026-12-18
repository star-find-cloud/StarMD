import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppExitResponse, FontFeature, PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kDebugMode, listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;

import 'ui/prototype_widgets.dart';
import 'ui/desktop_workspace_navigation.dart';

import 'core/errors/app_error.dart';
import 'credentials/credential_vault.dart';
import 'credentials/git_accounts.dart';
import 'core/diagnostics/diagnostic_log.dart';
import 'core/diagnostics/diagnostic_export.dart';
import 'core/diagnostics/diagnostic_scope.dart';
import 'files/document_store.dart';
import 'files/workspace_browser.dart';
import 'files/workspace_references.dart';
import 'ui/workspace_resource_page.dart';
import 'files/document_links.dart';
import 'files/document_backups.dart';
import 'files/editing_backup.dart';
import 'files/external_monitor.dart';
import 'editor/external_position.dart';
import 'editor/auto_save.dart';
import 'files/platform_files.dart';
import 'files/system_file_manager.dart';
export 'files/platform_files.dart' show filesChannel;
import 'editor/source_text_controller.dart';
import 'editor/live_document_controller.dart';
import 'editor/document_find.dart';
import 'editor/document_find_panel.dart';
import 'l10n/document_find_strings.dart';

import 'editor/live_document_editor.dart';
import 'editor/html_preview_page.dart';
import 'editor/html_reference_edit.dart';
import 'ui/html_reference_picker.dart';

import 'files/workspace_manager.dart';
import 'git/repository_service.dart';
import 'git/remote_access.dart';
import 'git/remote_repository_service.dart';
import 'git/remote_cancellation.dart';
import 'ui/git_changes_page.dart';
import 'ui/git_push_page.dart';
import 'ui/git_remote_settings.dart';
import 'l10n/git_accounts_strings.dart';
import 'ui/fields_dialog.dart';
import 'ui/document_review_dialog.dart';
import 'ui/backup_list.dart';
import 'ui/merge_page.dart';
import 'merge/merge_repository.dart';
import 'l10n/strings.dart';
import 'wiki/wiki_workspace.dart';
import 'wiki/wiki_bootstrap.dart';
import 'models/preferences_store.dart';
import 'models/model_registry.dart';
import 'ui/models_page.dart';
import 'ui/wiki_page.dart';
import 'ai/wiki_tools.dart';
import 'ai/chat_session.dart';
import 'ai/chat_history_store.dart';
import 'ui/chat_page.dart';
import 'ui/chat_folder_dialog.dart';
import 'ai/ai_request_service.dart';
import 'ai/audit_checkpoint_store.dart';
import 'ai/ai_scope.dart';
import 'ai/model_http_transport.dart';

part 'ui/home_views.dart';
part 'ui/workspace_loading.dart';
part 'ui/external_changes.dart';
part 'ui/document_saving.dart';
part 'ui/backup_hub.dart';
part 'ui/document_outline.dart';
part 'ui/document_header.dart';
part 'ui/document_workspace.dart';
part 'ui/document_find_workspace.dart';
part 'ui/document_html_reference.dart';
part 'ui/remote_views.dart';
part 'ui/branch_picker.dart';
part 'ui/file_actions.dart';
part 'ui/directory_actions.dart';
part 'ui/recovery_views.dart';
part 'ui/ai_actions.dart';
part 'ui/chat_history_actions.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Explicit Debug-only isolation for a connected preview while another
  // session owns the user's ordinary workspace. No startup sample data.
  const previewRoot = String.fromEnvironment('STARMDS_DEBUG_WORKSPACE');
  final isolated = kDebugMode && Platform.isWindows && previewRoot.isNotEmpty;
  if (isolated && !Directory(previewRoot).isAbsolute) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  final root = isolated
      ? Directory(previewRoot)
      : await platformWorkspaceRoot();
  final store = DocumentStore(root, WorkspaceQueue());
  final diagnostics = Platform.isAndroid ? DiagnosticLog(root.parent) : null;
  if (diagnostics != null) {
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      diagnostics.record(
        DiagnosticStage.flutter,
        details.exception,
        details.stack,
      );
      previousFlutter?.call(details);
    };
    final previousPlatform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      diagnostics.record(DiagnosticStage.platform, error, stack);
      return previousPlatform?.call(error, stack) ?? false;
    };
  }
  if (!await WorkspaceManager(store).metadata.exists()) {
    await root.create(recursive: true);
  }
  runApp(
    StarMdApp(
      store: store,
      diagnostics: diagnostics,
      initialDocumentPath: Platform.isWindows ? arguments.firstOrNull : null,
    ),
  );
}

class StarMdApp extends StatefulWidget {
  const StarMdApp({
    super.key,
    required this.store,
    this.diagnostics,
    this.initialDocumentPath,
    this.chatResponder,
    this.chatHistoryStore,
    this.auditCheckpointStore,
    this.documentBackups,
    this.modelTransport,
    this.credentialVault,
  });
  final DocumentStore store;
  final DiagnosticLog? diagnostics;
  final String? initialDocumentPath;
  final ChatResponder? chatResponder;
  final ChatHistoryStore? chatHistoryStore;
  final AuditCheckpointStore? auditCheckpointStore;
  final DocumentBackups? documentBackups;
  final ModelHttpTransport? modelTransport;
  final CredentialVault? credentialVault;
  @override
  State<StarMdApp> createState() => _StarMdAppState();
}

class _StarMdAppState extends State<StarMdApp> {
  Locale? locale;
  bool dark = false;
  static const _appearance = MethodChannel('starmd/appearance');
  String? _systemFont;
  int _fontRevision = 0;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows || Platform.isAndroid) {
      _appearance.setMethodCallHandler((call) async {
        if (call.method == 'systemUiFontChanged') {
          _fontRevision++;
          _applySystemFont(call.arguments as String?);
        }
      });
      _readSystemFont();
    }
  }

  Future<void> _readSystemFont() async {
    final revision = _fontRevision;
    try {
      final family = await _appearance.invokeMethod<String>('systemUiFont');
      if (revision == _fontRevision) _applySystemFont(family);
    } on MissingPluginException {
      // A host without this channel uses Flutter's platform typography.
    }
  }

  void _applySystemFont(String? family) {
    if (mounted && _systemFont != family) setState(() => _systemFont = family);
  }

  @override
  void dispose() {
    if (Platform.isWindows || Platform.isAndroid) {
      _appearance.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'StarMD',
    builder: widget.diagnostics == null
        ? null
        : (_, child) =>
              DiagnosticScope(log: widget.diagnostics!, child: child!),
    debugShowCheckedModeBanner: false,
    locale: locale,
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    darkTheme: ThemeData(
      useMaterial3: true,
      fontFamily: _systemFont,
      brightness: Brightness.dark,
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: const Color(0xff92b7ff),
            brightness: Brightness.dark,
          ).copyWith(
            surface: const Color(0xff17191d),
            surfaceContainerLow: const Color(0xff21242a),
            onSurface: const Color(0xffededf0),
            surfaceTint: Colors.transparent,
          ),
      scaffoldBackgroundColor: const Color(0xff17191d),
      dividerColor: const Color(0xff40434b),
      popupMenuTheme: const PopupMenuThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        iconColor: ink,
        labelTextStyle: WidgetStatePropertyAll(TextStyle(color: ink)),
      ),
    ),
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: _systemFont,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.black).copyWith(
        primary: Colors.black,
        onPrimary: Colors.white,
        surface: Colors.white,
        surfaceContainerLow: navSurface,
        surfaceTint: Colors.transparent,
        secondaryContainer: const Color(0xffe8e8e8),
        onSecondaryContainer: Colors.black,
      ),
      scaffoldBackgroundColor: Colors.white,
      canvasColor: Colors.white,
      dialogTheme: const DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: const PopupMenuThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      menuTheme: const MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(Colors.white),
          surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        modalBackgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      dividerColor: const Color(0xffdddddd),
      textTheme: ThemeData.light().textTheme.apply(
        fontFamily: _systemFont,
        bodyColor: ink,
        displayColor: ink,
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: Color(0xfff5f5f5),
      ),
    ),
    home: Home(
      store: widget.store,
      diagnostics: widget.diagnostics,
      initialDocumentPath: widget.initialDocumentPath,
      chatResponder: widget.chatResponder,
      chatHistoryStore: widget.chatHistoryStore,
      auditCheckpointStore: widget.auditCheckpointStore,
      documentBackups: widget.documentBackups,
      modelTransport: widget.modelTransport,
      credentialVault: widget.credentialVault,
      onDark: (value) {
        if (dark != value) setState(() => dark = value);
      },
      onLocale: (value) => setState(() => locale = value),
    ),
  );
}

class Home extends StatefulWidget {
  const Home({
    super.key,
    required this.store,
    this.diagnostics,
    required this.onLocale,
    this.onDark,
    this.initialDocumentPath,
    this.chatResponder,
    this.chatHistoryStore,
    this.auditCheckpointStore,
    this.documentBackups,
    this.modelTransport,
    this.credentialVault,
  });
  final DocumentStore store;
  final DiagnosticLog? diagnostics;
  final ValueChanged<Locale?> onLocale;
  final ValueChanged<bool>? onDark;
  final String? initialDocumentPath;
  final ChatResponder? chatResponder;
  final ChatHistoryStore? chatHistoryStore;
  final AuditCheckpointStore? auditCheckpointStore;
  final DocumentBackups? documentBackups;
  final ModelHttpTransport? modelTransport;
  final CredentialVault? credentialVault;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  ChatSession newChatSession(String workspace) => watchHistoryChat(
    ChatSession(
      workspace,
      restoreTurn: (chat, turn) => restoreAiTurn(chat, turn),
      onFailure: (error, stack) =>
          widget.diagnostics?.record(DiagnosticStage.action, error, stack),
    ),
  );

  late final historyStore =
      widget.chatHistoryStore ??
      ChatHistoryStore(
        Directory(p.join(workspaces.managed.path, 'chat-history')),
      );
  late final auditCheckpoints =
      widget.auditCheckpointStore ??
      AuditCheckpointStore(
        Directory(p.join(workspaces.managed.path, 'audit-checkpoints')),
      );
  Timer? historyTimer;
  bool historyLoaded = false, historyDirty = false;
  bool historyHadRecords = false;
  String? historyFailure;
  Future<void>? historyWrite;

  int tab = 0;
  bool exportingDiagnostics = false;
  String? detail;
  String languageChoice = 'system';
  final lastPull = <(String, String), ({DateTime time, String resultKey})>{};
  String? historyQuery;
  bool? historyByName;
  final conversations = <String, ChatSession>{};
  final inactiveChats = <ChatSession>[];
  late ChatSession activeChat;
  Iterable<ChatSession> get rootChats sync* {
    yield activeChat;
    yield* inactiveChats.where(
      (chat) => chat.available && chat.workspace == activeChat.workspace,
    );
  }

  Iterable<ChatSession> get workspaceChats =>
      rootChats.where((chat) => chat.folder == activeChat.folder);

  bool focusChatDraft = false;

  void switchChatFolder(String? folder, {TextEditingValue? composer}) {
    if (activeChat.folder == folder) return;
    final source = activeChat;
    final existing = rootChats
        .where((chat) => chat.folder == folder)
        .firstOrNull;
    final carryDraft =
        composer != null &&
        (composer.text.isNotEmpty ||
            source.references.any((path) => ChatSession.inside(path, folder)));
    // A typed mention must not overwrite another conversation's draft or
    // silently combine its attachments and permissions with this question.
    final target =
        existing == null ||
            (carryDraft &&
                (existing.sending ||
                    existing.draft.text.isNotEmpty ||
                    existing.references.isNotEmpty ||
                    existing.wikiScope != null))
        ? (newChatSession(source.workspace)
            ..chooseFolder(folder)
            ..useWorkspaceIndex(paths))
        : existing;
    if (composer != null) {
      if (carryDraft) target.draft.value = composer;
      for (final path in source.references) {
        if (!ChatSession.inside(path, folder) || !paths.contains(path)) {
          continue;
        }
        final selection = source.selectionFor(path);
        if (selection == null) {
          target.attach(path);
        } else {
          target.attachSelection(path, selection);
        }
      }
      focusChatDraft = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => focusChatDraft = false,
      );
    }
    selectChat(target);
    workspaceNotice(folder == null || folder.isEmpty ? workspaceLabel : folder);
  }

  OverlayEntry? _workspaceNotice;

  void clearWorkspaceNotice() {
    _workspaceNotice?.remove();
    _workspaceNotice?.dispose();
    _workspaceNotice = null;
  }

  void workspaceNotice(String name) => transientNotice(
    s.get('chatWorkspaceSwitched').replaceAll('{name}', name),
  );

  void transientNotice(String text) {
    clearWorkspaceNotice();
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        top: MediaQuery.paddingOf(context).top + 64,
        left: 16,
        right: 16,
        child: IgnorePointer(
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(seconds: 2),
              onEnd: clearWorkspaceNotice,
              builder: (_, progress, child) => Opacity(
                opacity: ((1 - progress) * 4).clamp(0, 1),
                child: child,
              ),
              child: Semantics(
                liveRegion: true,
                child: Material(
                  color: ink,
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _workspaceNotice = entry;
    Overlay.of(context).insert(entry);
  }

  ChatSession chatForRoot(String path, {bool authorizeRoot = false}) =>
      conversations.putIfAbsent(path, () {
        final previous = inactiveChats
            .where((chat) => chat.available && p.equals(chat.workspace, path))
            .firstOrNull;
        if (previous != null) {
          inactiveChats.remove(previous);
          return previous;
        }
        return newChatSession(path)..chooseFolder(authorizeRoot ? '' : null);
      });

  void activateStore(DocumentStore store, {bool authorizeRoot = false}) {
    final path = store.root.absolute.path;
    final changed = path != activeChat.workspace;
    setState(() {
      activeStore = store;
      activeChat = chatForRoot(path, authorizeRoot: authorizeRoot);
    });
    bindWikiBuild();
    if (authorizeRoot && activeChat.folder != '') {
      switchChatFolder('');
    } else if (changed) {
      workspaceNotice(
        activeChat.folder?.isNotEmpty == true
            ? activeChat.folder!
            : workspaceLabel,
      );
    }
  }

  void selectChat(ChatSession chat) {
    if (!chat.available ||
        identical(chat, activeChat) ||
        chat.workspace != activeChat.workspace) {
      return;
    }
    setState(() {
      inactiveChats.remove(chat);
      inactiveChats.insert(0, activeChat);
      activeChat = chat;
      conversations[chat.workspace] = chat;
    });
    scheduleHistorySave();
  }

  void newChat() {
    if (activeChat.isEmpty) return;
    final empty = workspaceChats.where((chat) => chat.isEmpty).firstOrNull;
    selectChat(
      empty ??
          (newChatSession(activeChat.workspace)
            ..chooseFolder(activeChat.folder)
            ..useWorkspaceIndex(paths)),
    );
  }

  late final AiRequestService aiService;
  bool cards = true;
  bool busy = false;
  RemoteCancellation? remoteCancellation;
  bool cancellingRemote = false;
  String search = '';
  String? _selected;
  String? get selected => _selected;
  set selected(String? value) {
    if (value != _selected) {
      if (_documentSearch.active) editorKey.currentState?.clearSearchPreview();
      _documentSearch.resetQuery();
      unawaited(autoSaves[sessions[_selected]]?.flush());
    }
    _selected = value;
    watchVisibleDocument();
  }

  ExternalMonitor? monitor;
  bool checkAfterAction = false;
  final externalStates = <DocumentSession, _ExternalState>{};
  final autoSaves = <DocumentSession, AutoSave>{};
  late final saveShortcut = handleSaveShortcut;
  final automaticWrites = <DocumentSession>{};
  final manualWrites = <DocumentSession>{};
  final manualActions = <DocumentSession>{};
  final saveFailures = <DocumentSession, AppErrorCode>{};
  final sessions = <String, DocumentSession>{};
  final linkedDocuments = <String, LinkedDocument>{};
  late final linkedIndex = LinkedDocumentIndex(
    workspaces.managed,
    widget.store.queue,
  );
  String displayPath(String path) => linkedDocuments[path]?.name ?? path;
  final controllers = <String, SourceTextController>{};
  final liveControllers = <String, LiveDocumentController>{};
  final expanded = <String>{};
  WorkspaceBrowser? browser;
  int publishedIndexRevision = -1;
  Future<void>? gitRead;
  int gitRevision = 0;
  GitRemoteSettings? remoteSettings;
  int metadataRevision = 0;
  Future<void>? metadataRead;
  final directoryTasks = <String>{};
  DocumentStore? _mutatingWorktree;
  final trashTasks = <String>{};
  int navigationRevision = 0;
  List<String> paths = [];
  bool showEmptyFolders = false;
  bool _outlinePinned = false;
  _DesktopDocumentPane? _desktopSplitPane = _DesktopDocumentPane.files;
  bool _desktopFilesVisible = true;
  bool _desktopOutlineVisible = true;
  bool _desktopFocusMode = false;
  bool _desktopFullWidth = false;
  double? _desktopFilesWidth;
  double? _desktopOutlineWidth;
  final _desktopFileHeader = GlobalKey<_DocumentHeaderState>();
  final _desktopOutline = GlobalKey<_DesktopWorkspaceDrawerState>();
  final _desktopFiles = GlobalKey<_DesktopWorkspaceDrawerState>();
  final homeScaffold = GlobalKey<ScaffoldState>();
  bool _htmlReferencePickerOpen = false;
  final editorKey = GlobalKey<live.FlarkEditorWidgetState>();
  final _documentSearch = _DocumentSearchUi();
  List<String> directories = [];
  Set<String> projectIds = {};
  bool workspaceRootExpanded = true;
  RepositorySnapshot? repository;
  AppErrorCode? repositoryReadError;
  bool canInitializeRepository = false;
  String? enclosingRepository;
  late DocumentStore activeStore = widget.store;
  WikiBootstrap? wikiBuild;
  void bindWikiBuild() {
    if (!mounted ||
        !Platform.isWindows ||
        wikiBuild?.workspace.root == activeStore.root.absolute.path) {
      return;
    }
    wikiBuild?.dispose();
    final job = WikiBootstrap(
      WikiWorkspace(activeStore, workspaces.managed),
      models,
      widget.modelTransport ?? ModelHttpTransport(),
      workspaces.isHidden,
    );
    wikiBuild = job;
    unawaited(job.start());
  }

  bool get supportsAutoSave =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.android;

  late final workspaces = WorkspaceManager(widget.store);
  late final gitAccounts = GitAccounts(
    workspaces.managed,
    widget.credentialVault ?? const CredentialVault(),
  );
  late final models = ModelRegistry(
    PreferencesStore(
      File('${workspaces.managed.path}/preferences.json'),
      initializeEditor: supportsAutoSave,
    ),
    vault: widget.credentialVault ?? const CredentialVault(),
    transport: widget.modelTransport,
  );
  late final backups =
      widget.documentBackups ??
      DocumentBackups(
        workspaces.managed,
        workspaceRoots: () => workspaces.workspaceRoots,
      );
  late final editingBackup = EditingBackup(backups);
  late final AppLifecycleListener lifecycle;
  Timer? trashTimer;
  AppErrorCode? backupFailure;
  RepositoryService get git => RepositoryService(activeStore);
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  @override
  void initState() {
    super.initState();
    activeChat = newChatSession(widget.store.root.absolute.path);
    conversations[activeChat.workspace] = activeChat;
    aiService = AiRequestService(
      models: models,
      currentStore: () => activeStore,
      wikiWorkspace: (store) => WikiWorkspace(store, workspaces.managed),
      document: aiDocument,
      backups: backups,
      editorFor: (path) => liveControllers[sessionPath(path)],
      canAccess: canAccessAiPath,
      hasUnsavedDocuments: () =>
          sessions.values.any((session) => session.dirty),
      checkout: checkoutAiBranch,
      onChanges: refreshAiChanges,
      onPathChange: refreshAiPathChange,
      reportFailure: (error, stack) =>
          widget.diagnostics?.record(DiagnosticStage.action, error, stack),
      transport: widget.modelTransport,
      auditCheckpoints: auditCheckpoints,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        run(() async {
          try {
            await models.load();
            applyPreferences();
          } on AppError catch (e, stack) {
            widget.diagnostics?.record(DiagnosticStage.startup, e, stack);
            if (mounted) showMessage(s.error(e.code));
          }
          if (!mounted) return;
          try {
            await gitAccounts.load();
          } on AppError catch (e, stack) {
            widget.diagnostics?.record(DiagnosticStage.startup, e, stack);
            if (mounted) showMessage(s.error(e.code));
          }
          try {
            await linkedIndex.pruneMissing();
          } on AppError catch (e, stack) {
            widget.diagnostics?.record(DiagnosticStage.startup, e, stack);
            if (mounted) showMessage(s.error(e.code));
          }
          activeStore = await workspaces.load();
          if (!mounted) return;
          await loadHistory();
          if (!mounted) return;
          if (Platform.isWindows) await migrateLinkedDirectories();
          if (!mounted) return;
          bindWikiBuild();
          try {
            await refresh();
          } finally {
            unawaited(backgroundDirectoryAction(expireDirectories));
          }
          if (!mounted) return;
          final path = widget.initialDocumentPath;
          if (path != null) {
            final source = p.normalize(p.absolute(path));
            await openDocumentReference(
              LinkedDocument.fromMap({
                'name': p.basename(source),
                'path': source,
              }),
            );
          }
        });
      }
    });
    editingBackup.addListener(() {
      if (mounted) setState(() {});
    });
    gitAccounts.addListener(updateGitAccounts);
    models.addListener(applyPreferences);
    HardwareKeyboard.instance.addHandler(saveShortcut);
    FocusManager.instance.addEarlyKeyEventHandler(_findReadyUndoShortcut);
    lifecycle = AppLifecycleListener(
      onInactive: () {
        unawaited(flushAutoSaves());
        unawaited(saveHistoryInBackground());
      },
      onResume: () {
        monitor?.recheck();
        if (workspaces.trash.isNotEmpty) scheduleTrashCleanup();
      },
      onExitRequested: () async {
        try {
          await flushHistory();
        } catch (_) {
          return AppExitResponse.cancel;
        }
        try {
          await flushAutoSaves();
          await editingBackup.flush();
          return AppExitResponse.exit;
        } catch (error, stack) {
          widget.diagnostics?.record(DiagnosticStage.save, error, stack);
          if (mounted) showMessage(s.error(AppErrorCode.draftStorageFailed));
          return AppExitResponse.cancel;
        }
      },
    );
  }

  void updateGitAccounts() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    gitAccounts.removeListener(updateGitAccounts);
    gitAccounts.dispose();
    historyTimer?.cancel();
    if (historyDirty) unawaited(saveHistoryInBackground());
    browser?.dispose();
    clearWorkspaceNotice();
    models.removeListener(applyPreferences);
    unawaited(
      aiService.close().catchError((Object error, StackTrace stack) {
        widget.diagnostics?.record(DiagnosticStage.action, error, stack);
      }),
    );
    wikiBuild?.dispose();
    models.dispose();
    for (final chat in [...conversations.values, ...inactiveChats]) {
      chat.dispose();
    }
    trashTimer?.cancel();
    lifecycle.dispose();
    HardwareKeyboard.instance.removeHandler(saveShortcut);
    FocusManager.instance.removeEarlyKeyEventHandler(_findReadyUndoShortcut);
    _documentSearch.dispose();
    for (final save in autoSaves.values) {
      save.dispose();
    }
    monitor?.dispose();
    editingBackup.dispose();
    for (final controller in liveControllers.values) {
      controller.dispose();
    }
    for (final controller in controllers.values) {
      controller.dispose();
    }
    for (final session in sessions.values) {
      session.dispose();
    }
    super.dispose();
  }

  void applyPreferences() {
    if (!mounted) return;
    for (final save in autoSaves.values) {
      save.preferencesChanged();
    }
    setState(() {
      languageChoice = models.value.language;
      cards = models.value.cards;
    });
    widget.onDark?.call(models.value.dark);
    widget.onLocale(languageChoice == 'system' ? null : Locale(languageChoice));
  }

  Future<void> changeDisplay({String? language, bool? useCards}) async {
    // The visible choice changes immediately; a failed write restores truth.
    setState(() {
      languageChoice = language ?? languageChoice;
      cards = useCards ?? cards;
    });
    widget.onLocale(languageChoice == 'system' ? null : Locale(languageChoice));
    try {
      await models.setDisplay(language: language, cards: useCards);
    } on AppError catch (e) {
      if (mounted) {
        applyPreferences();
        showMessage(s.error(e.code));
      }
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (error, stack) {
      widget.diagnostics?.record(DiagnosticStage.action, error, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.error(
                error is AppError ? error.code : AppErrorCode.storageFailed,
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (checkAfterAction) {
          checkAfterAction = false;
          monitor?.recheck();
        }
      }
    }
  }

  Future<void> migrateLinkedDirectories() async {
    for (final entry in workspaces.entries) {
      try {
        final links = await linkedIndex.list(entry.id);
        if (links.isEmpty) continue;
        final copies = await backups.list();
        final root = workspaces.store(entry.id).root.absolute.path;
        for (final link in links) {
          if (link.isContentUri || workspaces.isHidden(link.source)) continue;
          final file = File(link.source);
          if (!await file.exists()) continue;
          try {
            if (workspaces.entryForRoot(file.parent.path) == null) {
              await workspaces.openDirectory(file.parent.path, activate: false);
            }
            // Recovery still needs the original locator for a legacy draft.
            if (!copies.any(
              (copy) => p.equals(copy.root, root) && copy.path == link.key,
            )) {
              await linkedIndex.forget(entry.id, link);
            }
          } on AppError catch (e) {
            if (mounted) showMessage(s.error(e.code));
          }
        }
      } on AppError catch (e) {
        if (mounted) showMessage(s.error(e.code));
      }
    }
  }

  String sessionPath(String path) {
    if (defaultTargetPlatform != TargetPlatform.windows ||
        sessions.containsKey(path)) {
      return path;
    }
    String source(String key) =>
        linkedDocuments[key]?.source ?? p.join(activeStore.root.path, key);
    final requested = source(path);
    final uri = linkedDocuments[path]?.isContentUri == true;
    return sessions.keys.where((key) {
          final candidateUri = linkedDocuments[key]?.isContentUri == true;
          return uri == candidateUri &&
              (uri
                  ? source(key) == requested
                  : p.windows.equals(source(key), requested));
        }).firstOrNull ??
        path;
  }

  Future<void> open(
    String path, {
    bool reread = false,
    LinkedDocument? register,
  }) async {
    final navigation = navigationRevision;
    final workspace = activeStore;
    bool locked() =>
        documentLocked(path) ||
        (register != null &&
            !register.isContentUri &&
            directoryLocked(register.source));
    if (locked()) throw const AppError(AppErrorCode.repositoryBusy);
    await waitForMetadata(workspace);
    if (!mounted ||
        workspace != activeStore ||
        navigation != navigationRevision) {
      return;
    }
    // Explorer may use a different spelling of an already indexed Windows path.
    path = sessionPath(path);
    await browser?.finishPreview(path);
    if (!mounted ||
        workspace != activeStore ||
        navigation != navigationRevision ||
        locked()) {
      return;
    }
    final previous = sessions[path];
    final revision = previous?.revision;
    final link = register ?? linkedDocuments[path];
    final workspaceId = workspaces.activeId;
    if (previous == null ||
        (!Platform.isWindows && !previous.dirty && (link != null || reread))) {
      final session =
          await (link?.open(workspace.queue) ?? workspace.open(path));
      if (register != null) {
        try {
          await linkedIndex.remember(workspaceId, register);
        } catch (_) {
          session.dispose();
          rethrow;
        }
      }
      if (!mounted ||
          navigation != navigationRevision ||
          locked() ||
          !identical(workspace, activeStore)) {
        session.dispose();
        return;
      }
      await installSession(
        session,
        workspace,
        navigation,
        expected: previous,
        linkName: link?.name,
        expectedRevision: revision,
        stillCurrent: () => !locked(),
      );
      if (register != null) linkedDocuments[path] = register;
    }
    if (mounted && navigation == navigationRevision) {
      setState(() {
        selected = path;
      });
    }
  }

  SourceTextController sourceController(DocumentSession session) {
    final source = SourceTextController(session);
    var revision = session.revision;
    void syncSelection() {
      if (!mounted || sessions[session.path] != session) return;
      if (revision == session.revision) return;
      revision = session.revision;
      for (final chat in rootChats) {
        chat.syncDocumentSelection(
          session.path,
          session.text,
          session.revision,
        );
      }
      if (selected == session.path && externalStates.containsKey(session)) {
        monitor?.recheck();
      }
      setState(() {});
    }

    session.addListener(syncSelection);
    source.addListener(() {
      if (!mounted || sessions[session.path] != session) return;
      autoSaves[session]?.inputChanged();
      syncSelection();
      setState(() {});
    });
    return source;
  }

  Future<bool> confirm(String prompt, {Future<void>? cancelled}) async =>
      await showPanelDialog<bool>(
        context: context,
        cancelled: cancelled,
        builder: (context) => AlertDialog(
          content: Text(prompt),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.get('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.get('confirm')),
            ),
          ],
        ),
      ) ??
      false;
  Future<List<String>?> form(
    List<String> keys, {
    String? prompt,
    List<String>? initial,
    String? Function(List<String>)? validate,
  }) async {
    return showPanelDialog<List<String>>(
      context: context,
      builder: (context) => FieldsDialog(
        prompt: prompt,
        labels: keys.map(s.get).toList(),
        initial: initial,
        cancel: s.get('cancel'),
        confirm: s.get('confirm'),
        validate: validate,
      ),
    );
  }

  Future<void> command(RepositoryCommand command, {String? path}) async {
    guardRepository();
    final workspace = activeStore;
    final revision = ++gitRevision;
    bool current() =>
        mounted && activeStore == workspace && gitRevision == revision;
    if (command == RepositoryCommand.init) {
      final values = await form(
        ['initRemoteUrl'],
        prompt: s
            .get('initTargetPrompt')
            .replaceAll('{path}', activeStore.root.path),
        validate: (values) {
          if (values.single.trim().isEmpty) return null;
          try {
            RemoteAddress.parse(values.single);
            return null;
          } on AppError catch (error) {
            return s.error(error.code);
          }
        },
      );
      if (values == null || !current()) return;
      RepositorySnapshot? snapshot;
      try {
        snapshot = await git.execute(command, originUrl: values.single);
      } finally {
        if (current()) await refresh(inspected: snapshot);
      }
      return;
    }
    if (!current()) return;
    if (command == RepositoryCommand.commit) {
      final merge = MergeRepository(
        activeStore,
        MergeDraftStore(File('${workspaces.managed.path}/merges.json')),
      );
      final merging = await merge.inProgress();
      if (!current()) return;
      if (merging) {
        await mergeGit();
        return;
      }
      final latest = await git.execute(RepositoryCommand.status);
      if (!current()) return;
      setState(() => repository = latest);
      if (latest.staged.isEmpty) {
        throw const AppError(AppErrorCode.nothingStaged);
      }
    }
    final values = command == RepositoryCommand.commit
        ? await form(
            ['name', 'email', 'message'],
            validate: (v) => RepositoryService.validCommit(v[0], v[1], v[2])
                ? null
                : s.error(AppErrorCode.invalidInput),
          )
        : null;
    if (command == RepositoryCommand.commit && values == null) return;
    if (!current()) return;
    final snapshot = await git.execute(
      command,
      path: path,
      name: values?[0],
      email: values?[1],
      message: values?[2],
    );
    if (!current()) return;
    setState(() => repository = snapshot);
    if (command == RepositoryCommand.commit) {
      final settings = await readRemoteSettings(workspace);
      if (current()) setState(() => remoteSettings = settings);
    }
  }

  KeyEventResult _findReadyUndoShortcut(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (!mounted ||
        event is! KeyDownEvent ||
        Theme.of(context).platform != TargetPlatform.windows ||
        ModalRoute.of(context)?.isCurrent != true ||
        event.logicalKey != LogicalKeyboardKey.keyZ ||
        !keys.isControlPressed ||
        keys.isShiftPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed ||
        !documentFindActive ||
        !documentFindCanEdit ||
        liveControllers[selected]?.dismissExpandedHtml != null ||
        !_documentSearch.replacementUndoShortcut) {
      return KeyEventResult.ignored;
    }
    _documentSearch.undo();
    return KeyEventResult.handled;
  }

  void rebuild(VoidCallback action) => setState(action);

  void _desktopDrawerCoverageChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final platform = Theme.of(context).platform;
      final android = platform == TargetPlatform.android;
      final windows = platform == TargetPlatform.windows;
      final layout = _DocumentWorkspaceLayout.forWidth(
        constraints.maxWidth,
        android: android,
      );
      final controller = liveControllers[selected];
      final focusMode = windows && desktopFocusActive(layout);
      final rail =
          windows && layout != _DocumentWorkspaceLayout.compact && !focusMode;
      final findSheet = documentFindSheetOpen(layout);
      final workspace = Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: findSheet,
            child: Row(
              children: [
                if (rail)
                  DesktopWorkspaceNavigation(
                    labels: ['MD', 'Git', 'AI', s.get('me')],
                    selected: selected == null ? tab : 0,
                    onSelect: selectHomeTab,
                  ),
                Expanded(
                  key: const ValueKey('home-main-content'),
                  child: buildHome(layout, android: android, windows: windows),
                ),
              ],
            ),
          ),
          if (windows && layout.usesOutlineDrawer && sessions[selected] != null)
            _DesktopWorkspaceDrawer(
              key: _desktopFiles,
              onCoverageChanged: _desktopDrawerCoverageChanged,
              buildDrawer: (close) => desktopFilesDrawer(close),
            ),
          if (!android &&
              layout.usesOutlineDrawer &&
              controller != null &&
              !controller.engine.sourceMode)
            _DesktopWorkspaceDrawer(
              key: _desktopOutline,
              onCoverageChanged: _desktopDrawerCoverageChanged,
              buildDrawer: (close) => outlineDrawer(controller, close),
            ),
          if (findSheet) Positioned.fill(child: documentFindSheet(layout)),
        ],
      );
      return windows
          ? Focus(
              autofocus: true,
              skipTraversal: true,
              onKeyEvent: (_, event) => desktopWorkspaceKey(layout, event),
              child: workspace,
            )
          : workspace;
    },
  );
}
