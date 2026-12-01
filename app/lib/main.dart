import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'ui/prototype_widgets.dart';

import 'core/errors/app_error.dart';
import 'files/document_store.dart';
import 'files/platform_files.dart';
export 'files/platform_files.dart' show filesChannel;
import 'editor/source_text_controller.dart';
import 'editor/live_document_controller.dart';

import 'editor/live_document_editor.dart';

import 'files/workspace_manager.dart';
import 'git/repository_service.dart';
import 'git/remote_repository_service.dart';
import 'ui/remote_access_dialog.dart';
import 'l10n/strings.dart';

part 'ui/home_views.dart';
part 'ui/remote_views.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final root = await filesChannel.invokeMethod<String>('root');
  final directory = await Directory(root!).create(recursive: true);
  runApp(StarMdApp(store: DocumentStore(directory, WorkspaceQueue())));
}

class StarMdApp extends StatefulWidget {
  const StarMdApp({super.key, required this.store});
  final DocumentStore store;
  @override
  State<StarMdApp> createState() => _StarMdAppState();
}

class _StarMdAppState extends State<StarMdApp> {
  Locale? locale;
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
    debugShowCheckedModeBanner: false,
    locale: locale,
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: _systemFont,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.black).copyWith(
        primary: Colors.black,
        onPrimary: Colors.white,
        surface: Colors.white,
        secondaryContainer: const Color(0xffe8e8e8),
        onSecondaryContainer: Colors.black,
      ),
      scaffoldBackgroundColor: Colors.white,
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
      onLocale: (value) => setState(() => locale = value),
    ),
  );
}

class Home extends StatefulWidget {
  const Home({super.key, required this.store, required this.onLocale});
  final DocumentStore store;
  final ValueChanged<Locale?> onLocale;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  String? detail;
  String languageChoice = 'system';
  bool searchVisible = false;
  final chatController = TextEditingController();
  String? chatDocument;
  bool cards = true;
  bool busy = false;
  String search = '';
  String? selected;
  final sessions = <String, DocumentSession>{};
  final controllers = <String, TextEditingController>{};
  final liveControllers = <String, LiveDocumentController>{};
  final expanded = <String>{};
  final previews = <String, String>{};
  int navigationRevision = 0;
  List<String> paths = [];
  RepositorySnapshot? repository;
  late DocumentStore activeStore = widget.store;
  late final workspaces = WorkspaceManager(widget.store);
  RepositoryService get git => RepositoryService(activeStore);
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        run(() async {
          activeStore = await workspaces.load();
          await refresh();
        });
      }
    });
  }

  @override
  void dispose() {
    chatController.dispose();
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

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (error) {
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
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refresh() async {
    final list = await activeStore.list();
    final nextPreviews = <String, String>{};
    for (final path in list) {
      nextPreviews[path] = await activeStore.preview(path);
    }
    RepositorySnapshot? snapshot;
    if (await Directory('${activeStore.root.path}/.git').exists()) {
      snapshot = await git.execute(RepositoryCommand.status);
    }
    if (mounted) {
      setState(() {
        paths = list;
        previews
          ..clear()
          ..addAll(nextPreviews);
        repository = snapshot;
      });
    }
  }

  Future<void> open(String path) async {
    final navigation = navigationRevision;
    if (!sessions.containsKey(path)) {
      final session = await activeStore.open(path);
      sessions[path] = session;
      controllers[path] = sourceController(session);
      try {
        final prepared = await LiveDocumentController.create(
          controllers[path]! as SourceTextController,
        );
        if (!mounted) {
          prepared.dispose();
          return;
        }
        liveControllers[path] = prepared;
      } catch (_) {
        /* The source editor remains available if live preparation fails. */
      }
    }
    if (mounted && navigation == navigationRevision) {
      setState(() {
        selected = path;
      });
    }
  }

  SourceTextController sourceController(DocumentSession session) =>
      SourceTextController(session)..addListener(() {
        if (mounted) setState(() {});
      });

  Future<bool> confirm(String prompt) async =>
      await showDialog<bool>(
        context: context,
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
  Future<List<String>?> form(List<String> keys) async {
    final fields = keys.map((_) => TextEditingController()).toList();
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < keys.length; i++)
                TextField(
                  controller: fields[i],
                  decoration: InputDecoration(labelText: s.get(keys[i])),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, fields.map((c) => c.text).toList()),
            child: Text(s.get('confirm')),
          ),
        ],
      ),
    );
    // Dialog exit animation may still reference the controllers.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (final field in fields) {
      field.dispose();
    }
    return result;
  }

  Future<void> command(RepositoryCommand command, {String? path}) async {
    if (command == RepositoryCommand.init &&
        !await confirm(s.get('initPrompt'))) {
      return;
    }
    if (!mounted) return;
    final values = command == RepositoryCommand.commit
        ? await form(['name', 'email', 'message'])
        : null;
    if (command == RepositoryCommand.commit && values == null) return;
    final snapshot = await git.execute(
      command,
      path: path,
      name: values?[0],
      email: values?[1],
      message: values?[2],
    );
    if (mounted) setState(() => repository = snapshot);
  }

  void rebuild(VoidCallback action) => setState(action);
  @override
  Widget build(BuildContext context) => buildHome();
}
