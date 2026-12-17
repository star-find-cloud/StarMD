import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show FlarkSurface, RenderFlarkSurface;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

final _rail = find.byKey(const ValueKey('desktop-navigation'));
final _files = find.byKey(const ValueKey('desktop-workspace-files'));
final _path = find.byKey(const ValueKey('desktop-document-path'));
final _outline = find.byKey(const ValueKey('document-outline'));
final _editor = find.byType(LiveDocumentEditor);
final _surface = find.byType(live.FlarkEditorWidget);
final _list = find.byKey(const PageStorageKey(('document-list', 'local')));

Finder _tab(int index) => find.byKey(ValueKey('desktop-tab:$index'));
Finder _file(String path) => find.byKey(ValueKey('document:$path'));
Finder _folder(String path) => find.byKey(ValueKey('directory:$path'));

/// On case-sensitive test hosts, model Windows' file lookup for this fixture.
class _CaseAliasStore extends DocumentStore {
  _CaseAliasStore(DocumentStore store) : super(store.root, store.queue);

  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) =>
      super.resolve(
        relative == 'beta.md' ? 'Beta.md' : relative,
        markdownOnly: markdownOnly,
      );
}

class _Workspace {
  _Workspace(this.tester, this.fixture);

  final WidgetTester tester;
  final IsolatedWorkspace fixture;

  LiveDocumentController get controller =>
      tester.widget<LiveDocumentEditor>(_editor).controller;

  ScaffoldState get scaffold => tester.state<ScaffoldState>(
    find
        .descendant(of: find.byType(Home), matching: find.byType(Scaffold))
        .first,
  );

  static Future<_Workspace> start(
    WidgetTester tester, {
    required double width,
    Brightness brightness = Brightness.light,
    int extraFiles = 0,
    bool cards = true,
    bool caseAlias = false,
    String betaSource = '# Beta\n\nSecond document',
  }) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final app = _Workspace(tester, fixture);
    await tester.binding.setSurfaceSize(Size(width, 760));
    await tester.runAsync(() async {
      final store = caseAlias && !Platform.isWindows
          ? _CaseAliasStore(fixture.store)
          : fixture.store;
      await store.import(
        caseAlias ? 'Beta.md' : 'beta.md',
        utf8.encode(betaSource),
      );
      await store.createDirectory('guides');
      await store.import(
        'guides/alpha.md',
        utf8.encode('# Alpha\n\nUnchanged draft'),
      );
      if (extraFiles > 0) {
        final root = store.root.path;
        for (var i = 0; i < extraFiles; i++) {
          final suffix = i.toString().padLeft(3, '0');
          await File('$root/note-$suffix.md').writeAsString('# Note $suffix');
        }
      }
      // Make this an existing workspace so the editor keeps manual-save mode.
      final manager = WorkspaceManager(store);
      await manager.load();
      final preferences = PreferencesStore(
        File('${manager.managed.path}/preferences.json'),
      );
      await preferences.load();
      await preferences.save(Preferences(cards: cards));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.windows,
            brightness: brightness,
          ),
          home: Home(
            store: store,
            onLocale: (_) {},
            initialDocumentPath: caseAlias
                ? '${store.root.path}/beta.md'
                : null,
          ),
        ),
      );
    });
    await app.until(
      () => _folder('guides').hitTestable().evaluate().isNotEmpty,
      'workspace tree is ready',
    );
    return app;
  }

  Future<void> until(bool Function() condition, String description) async {
    for (var step = 0; step < 200; step++) {
      const tick = Duration(milliseconds: 30);
      await tester.runAsync(() => Future<void>.delayed(tick));
      await tester.pump(tick);
      final alert = find.byType(SnackBar);
      if (alert.evaluate().isNotEmpty) {
        final message = tester.widget<SnackBar>(alert.first).content;
        if (message is Text) {
          fail('$description: ${message.data}');
        }
      }
      if (condition() && !tester.binding.hasScheduledFrame) return;
    }
    fail('Timed out waiting for $description');
  }

  Future<void> click(
    Finder target,
    bool Function() condition,
    String description,
  ) async {
    await tester.runAsync(() => tester.tap(target.hitTestable()));
    await until(condition, description);
  }

  Future<void> expandGuides() => click(
    _folder('guides'),
    () => _file('guides/alpha.md').hitTestable().evaluate().isNotEmpty,
    'nested document to become visible',
  );

  Future<void> open(String path) => click(
    _file(path),
    () =>
        _editor.evaluate().isNotEmpty && controller.source.session.path == path,
    '$path to open',
  );

  Future<void> resize(double width) async {
    await tester.binding.setSurfaceSize(Size(width, 760));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  void expectSelected(String path, bool selected) {
    final row = _file(path);
    expect(row.hitTestable(), findsOneWidget);
    final marked = find.descendant(
      of: row,
      matching: find.byWidgetPredicate(
        (widget) =>
            (widget is ListTile && widget.selected) ||
            (widget is Semantics && widget.properties.selected == true),
      ),
      matchRoot: true,
    );
    expect(marked, selected ? findsWidgets : findsNothing);
  }

  void expectPath(List<String> expected, {String? absent}) {
    expect(_path, findsOneWidget);
    final text = tester
        .widgetList<Text>(
          find.descendant(
            of: _path,
            matching: find.byType(Text),
            matchRoot: true,
          ),
        )
        .map((span) => span.data ?? span.textSpan?.toPlainText() ?? '')
        .join(' ');
    for (final part in expected) {
      expect(text, contains(part));
    }
    if (absent != null) expect(text, isNot(contains(absent)));
  }
}

void main() {
  testWidgets('desktop navigation dismisses AI history before changing tabs', (
    tester,
  ) async {
    final app = await _Workspace.start(tester, width: 1440);
    final history = find.byTooltip('Conversation history');
    Future<void> openHistory() async {
      await app.click(
        _tab(2),
        () => history.hitTestable().evaluate().isNotEmpty,
        'AI tab',
      );
      expect(app.scaffold.isDrawerOpen, isFalse);
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(app.scaffold.isDrawerOpen, isTrue);
    }

    for (final destination in [0, 1, 3]) {
      await openHistory();
      await app.resize(859);
      expect(app.scaffold.isDrawerOpen, isTrue);
      await app.resize(860);
      expect(app.scaffold.isDrawerOpen, isTrue);
      await app.click(
        _tab(destination),
        () => history.hitTestable().evaluate().isEmpty,
        'leaving AI',
      );
      expect(app.scaffold.isDrawerOpen, isFalse);
      if (destination == 0) {
        await app.open('beta.md');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_editor, findsNothing);
      }
    }
    await openHistory();
    await tester.tap(find.byType(CloseButton).hitTestable());
    await tester.pumpAndSettle();
    expect(app.scaffold.isDrawerOpen, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  for (final cards in [false, true]) {
    testWidgets(
      'dark file actions and per-file dirty indicator (cards=$cards)',
      (tester) async {
        final app = await _Workspace.start(
          tester,
          width: 1440,
          brightness: Brightness.dark,
          cards: cards,
        );
        await app.expandGuides();
        await app.open('guides/alpha.md');
        await tester.runAsync(() async {
          app.controller.input.command(const live.InsertText('Unsaved'));
        });
        await tester.pump();
        await app.open('beta.md');

        Finder dirty(String path) => find.descendant(
          of: _file(path),
          matching: find.byTooltip('Unsaved changes'),
        );
        expect(dirty('guides/alpha.md'), findsOneWidget);
        expect(dirty('beta.md'), findsNothing);
        expect(find.text('Modified'), findsNothing);

        final menus = find.byKey(const ValueKey('file-menu:beta.md'));
        expect(menus, findsNWidgets(2));
        for (var index = 0; index < 2; index++) {
          final menu = menus.at(index);
          expect(
            tester.widget<PopupMenuButton<String>>(menu).iconColor,
            Theme.of(tester.element(menu)).colorScheme.onSurfaceVariant,
          );
        }
        final outlineHeader = find
            .descendant(of: _outline, matching: find.byType(Row))
            .first;
        expect(tester.getSize(outlineHeader).height, greaterThanOrEqualTo(48));

        await app.open('guides/alpha.md');
        await app.click(
          find.widgetWithText(FilledButton, 'Save'),
          () => !app.controller.source.session.dirty,
          'document save',
        );
        expect(dirty('guides/alpha.md'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final cards in [false, true]) {
    testWidgets('Windows aliases share session and file row (cards=$cards)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final app = await _Workspace.start(
          tester,
          width: 1440,
          cards: cards,
          caseAlias: true,
        );
        await app.until(
          () => _editor.evaluate().isNotEmpty,
          'document opened by the lower-case startup path',
        );
        final session = app.controller.source.session;
        expect(session.path, 'beta.md');
        app.expectSelected('Beta.md', true);
        await tester.runAsync(() async {
          app.controller.input.command(const live.InsertText('Unsaved alias'));
        });
        await tester.pump();
        await app.expandGuides();
        await app.open('guides/alpha.md');
        app.expectSelected('Beta.md', false);
        final row = _file('Beta.md');
        expect(
          find.descendant(of: row, matching: find.byTooltip('Unsaved changes')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.textContaining('Unsaved alias'),
          ),
          cards ? findsOneWidget : findsNothing,
        );
        await app.click(
          row,
          () => identical(app.controller.source.session, session),
          'same session to reopen from the mixed-case file row',
        );
        app.expectSelected('Beta.md', true);
        expect(session.dirty, isTrue);
        await app.click(
          find.widgetWithText(FilledButton, 'Save'),
          () => !session.dirty,
          'aliased document save',
        );
        final saved = await tester.runAsync(
          () => File('${app.fixture.store.root.path}/Beta.md').readAsString(),
        );
        expect(saved, contains('Unsaved alias'));
        expect(
          find.descendant(of: row, matching: find.byTooltip('Unsaved changes')),
          findsNothing,
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets(
    'Windows selects files directly without losing an unsaved buffer',
    (tester) async {
      final app = await _Workspace.start(
        tester,
        width: 1440,
        brightness: Brightness.dark,
      );
      await app.expandGuides();
      await app.open('guides/alpha.md');
      expect(_rail.hitTestable(), findsOneWidget);
      expect(_files.hitTestable(), findsOneWidget);
      expect(_outline.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(_rail).right,
        lessThanOrEqualTo(tester.getRect(_files).left),
      );
      expect(
        tester.getRect(_files).right,
        lessThanOrEqualTo(tester.getRect(_editor).left),
      );
      expect(
        tester.getRect(_editor).right,
        lessThanOrEqualTo(tester.getRect(_outline).left),
      );
      app.expectSelected('guides/alpha.md', true);
      app.expectSelected('beta.md', false);
      app.expectPath(['guides', 'alpha.md']);

      final alpha = app.controller;
      final session = alpha.source.session;
      await tester.runAsync(() async {
        final from = alpha.engine.source.indexOf('Unchanged draft');
        alpha.input.command(
          live.SetSelection(from, alpha.engine.source.length),
        );
        alpha.input.command(const live.InsertText('Keep this 中文🙂'));
      });
      await tester.pump();
      expect(session.dirty, isTrue);
      final revision = session.revision;

      await app.open('beta.md');
      expect(app.controller.source.text, contains('Second document'));
      app.expectSelected('beta.md', true);
      app.expectSelected('guides/alpha.md', false);
      app.expectPath(['beta.md'], absent: 'guides');
      await app.open('guides/alpha.md');
      expect(app.controller.source.session, same(session));
      expect(session.text, contains('Keep this 中文🙂'));
      expect(session.dirty, isTrue);
      expect(session.revision, revision);
      final disk = await tester.runAsync(
        () =>
            File('${app.fixture.store.root.path}/guides/alpha.md')
                .readAsString(),
      );
      expect(disk, '# Alpha\n\nUnchanged draft');

      await app.resize(859);
      final filesButton = find.byTooltip('Files').hitTestable();
      await tester.tap(filesButton);
      await tester.pumpAndSettle();
      expect(_files.hitTestable(), findsOneWidget);
      await app.open('beta.md');
      expect(_files.hitTestable(), findsNothing);
      await tester.tap(filesButton);
      await tester.pumpAndSettle();
      await app.open('guides/alpha.md');
      expect(_files.hitTestable(), findsNothing);
      expect(app.controller.source.session, same(session));
      expect(session.text, contains('Keep this 中文🙂'));

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Windows switches panels without remounting its editor or leaking a drawer',
    (tester) async {
      final app = await _Workspace.start(tester, width: 1200);
      await app.open('beta.md');
      expect(_files.hitTestable(), findsOneWidget);
      expect(_outline.hitTestable(), findsOneWidget);
      final state = tester.state<live.FlarkEditorWidgetState>(_surface);
      final document = app.controller;
      document.input.command(const live.SetSelection(2, 6));
      await tester.pump();
      final selection = document.engine.selection;

      void expectEditorUnchanged() {
        expect(
          tester.state<live.FlarkEditorWidgetState>(_surface),
          same(state),
        );
        expect(app.controller, same(document));
        expect(document.engine.selection, selection);
      }

      for (final width in [1199.0, 860.0]) {
        await app.resize(width);
        expect(_files.hitTestable(), findsOneWidget);
        expect(_outline.hitTestable(), findsNothing);
        await tester.tap(find.byTooltip('Document outline').hitTestable());
        await tester.pumpAndSettle();
        expect(_files.hitTestable(), findsNothing);
        expect(_outline.hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('Files').hitTestable());
        await tester.pumpAndSettle();
        expect(_files.hitTestable(), findsOneWidget);
        expect(_outline.hitTestable(), findsNothing);
        expectEditorUnchanged();
      }

      await app.resize(859);
      expect(_rail.hitTestable(), findsNothing);
      expect(_files.hitTestable(), findsNothing);
      expect(_outline.hitTestable(), findsNothing);
      expectEditorUnchanged();
      await tester.tap(find.byTooltip('Files').hitTestable());
      await tester.pumpAndSettle();
      expect(_files.hitTestable(), findsOneWidget);
      expect(_file('beta.md').hitTestable(), findsOneWidget);
      await app.resize(1200);
      expect(_files.hitTestable(), findsOneWidget);
      expect(_outline.hitTestable(), findsOneWidget);
      expectEditorUnchanged();

      await tester.tap(_tab(2).hitTestable());
      await tester.pumpAndSettle();
      final history = find.byTooltip('Conversation history');
      expect(history.hitTestable(), findsOneWidget);
      expect(app.scaffold.isDrawerOpen, isFalse);
      await tester.tap(history.hitTestable());
      await tester.pumpAndSettle();
      expect(app.scaffold.isDrawerOpen, isTrue);
      await tester.tap(find.byType(CloseButton).hitTestable());
      await tester.pumpAndSettle();
      expect(app.scaffold.isDrawerOpen, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('desktop panes resize independently and focus restores layout', (
    tester,
  ) async {
    final app = await _Workspace.start(tester, width: 1920);
    await app.open('beta.md');
    final controller = app.controller;
    final editorState = tester.state<live.FlarkEditorWidgetState>(_surface);
    final scrollable = find.descendant(
      of: _surface,
      matching: find.byType(Scrollable),
    );
    final viewport = tester.state<ScrollableState>(scrollable).position;
    final filesToggle = find.byKey(const ValueKey('desktop-toggle-files'));
    final outlineToggle = find.byKey(const ValueKey('desktop-toggle-outline'));
    final widthToggle = find.byKey(const ValueKey('desktop-toggle-width'));
    final filesGrip = find.byKey(const ValueKey('desktop-files-divider'));
    final outlineGrip = find.byKey(const ValueKey('desktop-outline-divider'));
    final filesColumn = find.byKey(const ValueKey('desktop-file-column'));
    final outlineColumn = find.byKey(const ValueKey('desktop-outline-column'));

    final initialFiles = tester.getSize(filesColumn).width;
    final initialOutline = tester.getSize(outlineColumn).width;
    for (final (grip, column, distance, initial) in [
      (filesGrip, filesColumn, 88.0, initialFiles),
      (outlineGrip, outlineColumn, -74.0, initialOutline),
    ]) {
      await tester.drag(grip, Offset(distance, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(column).width, greaterThan(initial + 30));
      await tester.tap(grip);
      await tester.pump(const Duration(milliseconds: 55));
      await tester.tap(grip);
      await tester.pumpAndSettle();
      expect(tester.getSize(column).width, closeTo(initial, 1));
    }

    await tester.tap(filesToggle);
    await tester.pumpAndSettle();
    expect(_files, findsNothing);
    expect(_outline, findsOneWidget);
    await tester.tap(outlineToggle);
    await tester.pumpAndSettle();
    expect(_outline, findsNothing);
    await tester.tap(outlineToggle);
    await tester.pumpAndSettle();
    expect(_outline, findsOneWidget);
    expect(_files, findsNothing);

    final comfortable = tester.getSize(_editor).width;
    await tester.tap(widthToggle);
    await tester.pumpAndSettle();
    expect(tester.getSize(_editor).width, greaterThan(comfortable + 200));
    final paragraph = controller.engine.source.indexOf('Second');
    controller.input.command(live.SetSelection(paragraph, paragraph + 6));
    await tester.pumpAndSettle();
    final selection = controller.engine.selection;

    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
    expect(_rail, findsNothing);
    expect(_files, findsNothing);
    expect(_outline, findsNothing);
    expect(controller.engine.selection, selection);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_rail, findsOneWidget);
    expect(_outline, findsOneWidget);
    expect(_files, findsNothing);
    expect(
      tester.state<live.FlarkEditorWidgetState>(_surface),
      same(editorState),
    );
    expect(tester.state<ScrollableState>(scrollable).position, same(viewport));
    expect(app.controller, same(controller));
    expect(controller.engine.selection, selection);

    await tester.tap(widthToggle);
    await tester.pumpAndSettle();
    expect(tester.getSize(_editor).width, closeTo(comfortable, 1));
    await app.resize(1200);
    await tester.tap(filesToggle);
    await tester.pumpAndSettle();
    await tester.drag(filesGrip, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(_editor).width, greaterThan(540));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop reflow preserves reading independently of the caret', (
    tester,
  ) async {
    final raw = [
      '# Beta',
      for (var i = 0; i < 60; i++) ...[
        '## Section $i',
        'Paragraph $i: ${List.filled(19, '中文阅读与 a line that wraps across the viewport.').join(' ')}',
      ],
    ].join('\n\n');
    final app = await _Workspace.start(tester, width: 1510, betaSource: raw);
    await app.open('beta.md');
    final controller = app.controller;
    final scrollable = find.descendant(
      of: _surface,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    final semanticId = tester.getSemantics(scrollable).id;
    final editor = tester.state<live.FlarkEditorWidgetState>(_surface);
    final render = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final focus = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
    focus.requestFocus();
    controller.input.command(const live.SetSelection(2, 3));
    await tester.pumpAndSettle();
    final selection = controller.engine.selection;
    position.jumpTo(2100);
    await tester.pumpAndSettle();

    Future<void> check(String action, Future<void> Function() perform) async {
      final anchor = editor.viewportAnchor!;
      expect(
        anchor.offset,
        greaterThan(700),
        reason: 'scrolled before $action',
      );
      await perform();
      await tester.pumpAndSettle();
      final visibleY = render.caretRectAt(anchor.offset).top - position.pixels;
      expect(
        visibleY,
        closeTo(anchor.y, 45),
        reason: 'the same source stays near the top after $action',
      );
      expect(app.controller, same(controller));
      expect(tester.state<live.FlarkEditorWidgetState>(_surface), same(editor));
      expect(
        tester.state<ScrollableState>(scrollable).position,
        same(position),
      );
      expect(tester.getSemantics(scrollable).id, semanticId);
      expect(controller.engine.selection, selection);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(render.visibleRect.overlaps(render.caretRectAt(2)), isFalse);
    }

    await check(
      'F8 entering focus',
      () => tester.sendKeyEvent(LogicalKeyboardKey.f8),
    );
    await check(
      'F8 leaving focus',
      () => tester.sendKeyEvent(LogicalKeyboardKey.f8),
    );
    await check(
      'dragging the file divider',
      () => tester.drag(
        find.byKey(const ValueKey('desktop-files-divider')),
        const Offset(83, 0),
      ),
    );
    await check(
      'dragging the outline divider',
      () => tester.drag(
        find.byKey(const ValueKey('desktop-outline-divider')),
        const Offset(-82, 0),
      ),
    );
    final filesToggle = find.byKey(const ValueKey('desktop-toggle-files'));
    final outlineToggle = find.byKey(const ValueKey('desktop-toggle-outline'));
    await check('hiding files', () => tester.tap(filesToggle));
    await check('restoring files', () => tester.tap(filesToggle));
    await check('hiding outline', () => tester.tap(outlineToggle));
    await check('restoring outline', () => tester.tap(outlineToggle));
    await check('crossing into split', () => app.resize(1050));
    await check('crossing into compact', () => app.resize(790));
    await check('growing into wide', () => app.resize(1920));
    final widthToggle = find.byKey(const ValueKey('desktop-toggle-width'));
    await check('turning on full width', () => tester.tap(widthToggle));
    await check('restoring comfortable width', () => tester.tap(widthToggle));
    await check('changing window height', () async {
      await tester.binding.setSurfaceSize(const Size(1920, 590));
    });

    // Genuine caret navigation must still reveal it without geometry changes.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(render.visibleRect.overlaps(render.caretRectAt(3)), isTrue);
    expect(controller.source.session.text, raw);
    expect(controller.source.session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('repeated F8 and Escape preserve the same Markdown reading line', (
    tester,
  ) async {
    final raw = [
      '# 行程计划',
      for (var i = 0; i < 36; i++) ...[
        '## 第 $i 章',
        for (var j = 0; j < 6; j++)
          '厦门第 $j 段：${List.filled(3 + (i + j) % 12, '从海边到山间，记录路线、日期和 Markdown 阅读位置。').join()}',
      ],
    ].join('\n\n');
    final app = await _Workspace.start(tester, width: 1440, betaSource: raw);
    await tester.binding.setSurfaceSize(const Size(1440, 683));
    await tester.pumpAndSettle();
    await app.open('beta.md');
    final viewport = find.descendant(
      of: _surface,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(viewport).position;
    final render = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final controller = app.controller;
    expect(controller.engine.sourceMode, isFalse);
    tester.widget<live.FlarkEditorWidget>(_surface).focusNode!.requestFocus();
    controller.input.command(const live.SetSelection(7, 7));
    await tester.pumpAndSettle();

    for (final pixels in [for (var i = 0; i < 9; i++) 680.0 + 8 * i, 2390.0]) {
      position.jumpTo(pixels);
      await tester.pumpAndSettle();
      final source = render.sourceAt(Offset(16, position.pixels + 24));
      final y = render.caretRectAt(source).top - position.pixels;
      expect(source, greaterThan(150));
      for (var cycle = 0; cycle < 4; cycle++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.f8);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          render.caretRectAt(source).top - position.pixels,
          closeTo(y, 1),
          reason: 'original source $source after cycle $cycle from $pixels',
        );
      }
    }
    expect(controller.engine.selection.extent, 7);
    expect(controller.source.session.text, raw);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop reflow keeps the visual line of long raw source', (
    tester,
  ) async {
    final raw = List.generate(
      1200,
      (i) => 'marker${i.toString().padLeft(4, '0')}中文',
    ).join(' ');
    final app = await _Workspace.start(tester, width: 1080, betaSource: raw);
    await tester.binding.setSurfaceSize(const Size(1080, 530));
    await tester.pumpAndSettle();
    await app.open('beta.md');
    final document = app.controller;
    expect(document.engine.sourceMode, isTrue);
    final viewport = find.descendant(
      of: _surface,
      matching: find.byType(Scrollable),
    );
    final scrollable = tester.state<ScrollableState>(viewport);
    final render = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final focus = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
    final semanticId = tester.getSemantics(viewport).id;
    focus.requestFocus();
    await tester.pumpAndSettle();

    Future<void> check(String action, Future<void> Function() move) async {
      final scroll = scrollable.position.pixels;
      final offset = render.sourceAt(Offset(16, scroll + 1));
      final y = render.caretRectAt(offset).top - scroll;
      final selection = document.engine.selection;
      expect(offset, greaterThan(selection.extent + 100));
      await move();
      await tester.pumpAndSettle();
      expect(
        render.caretRectAt(offset).top - scrollable.position.pixels,
        closeTo(y, 24),
        reason: 'first visible text after $action',
      );
      expect(tester.state<ScrollableState>(viewport), same(scrollable));
      expect(tester.getSemantics(viewport).id, semanticId);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(document.engine.selection, selection);
    }

    for (final place in [2, raw.indexOf('marker0360')]) {
      document.input.command(live.SetSelection(place, place + 1));
      await tester.pumpAndSettle();
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: tester.getCenter(viewport),
          scrollDelta: const Offset(0, 349),
        ),
      );
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(250));

      await check(
        'entering focus',
        () => tester.sendKeyEvent(LogicalKeyboardKey.f8),
      );
      await check(
        'leaving focus',
        () => tester.sendKeyEvent(LogicalKeyboardKey.f8),
      );
      final divider = find.byKey(const ValueKey('desktop-files-divider'));
      await check(
        'resizing the file pane',
        () => tester.drag(divider, const Offset(68, 0)),
      );
      await check('restoring the divider', () async {
        await tester.tap(divider);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(divider);
      });
    }
    expect(document.source.text, raw);
    expect(document.source.session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Ctrl+P opens file filtering and Escape closes the top drawer', (
    tester,
  ) async {
    final app = await _Workspace.start(tester, width: 1080);
    await app.open('beta.md');
    final outlineToggle = find.byKey(const ValueKey('desktop-toggle-outline'));
    final field = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.hintText == 'Search filenames',
    );

    Future<void> ctrlP() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
    }

    void expectFocusedFilter() {
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.widget<TextField>(field).focusNode?.hasFocus, isTrue);
    }

    await tester.tap(outlineToggle);
    await tester.pumpAndSettle();
    expect(_files, findsNothing);

    await ctrlP();
    expectFocusedFilter();
    expect(_outline, findsNothing);
    await tester.enterText(field, 'alpha');
    await tester.pumpAndSettle();
    expect(_file('guides/alpha.md').hitTestable(), findsOneWidget);
    expect(_file('beta.md'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(_file('beta.md').hitTestable(), findsOneWidget);
    expect(app.controller.source.session.path, 'beta.md');

    await app.resize(780);
    await tester.tap(outlineToggle);
    await tester.pumpAndSettle();
    expect(_outline.hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_outline, findsNothing);
    expect(_editor, findsOneWidget);

    await ctrlP();
    expectFocusedFilter();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_files, findsNothing);
    expect(_editor, findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_editor, findsNothing);
    await ctrlP();
    expectFocusedFilter();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop shortcuts leave Ctrl+B and Ctrl+S with the editor', (
    tester,
  ) async {
    final app = await _Workspace.start(tester, width: 1440);
    await app.open('beta.md');
    final controller = app.controller;
    final start = controller.engine.source.indexOf('Second');
    await tester.runAsync(() async {
      tester.widget<live.FlarkEditorWidget>(_surface).focusNode!.requestFocus();
    });
    await tester.pumpAndSettle();
    controller.input.command(live.SetSelection(start, start + 6));
    await tester.pumpAndSettle();

    Future<void> shortcut(LogicalKeyboardKey key) async {
      await tester.runAsync(() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        try {
          await tester.sendKeyEvent(key);
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
      });
      await tester.pump();
    }

    await shortcut(LogicalKeyboardKey.keyB);
    expect(controller.engine.source, contains('**Second**'));
    await shortcut(LogicalKeyboardKey.keyS);
    await app.until(() => !controller.source.session.dirty, 'keyboard save');
    final disk = await tester.runAsync(
      () => File('${app.fixture.store.root.path}/beta.md').readAsString(),
    );
    expect(disk, contains('**Second**'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Windows tree remains lazy and restores its scroll when switching panels',
    (tester) async {
      final app = await _Workspace.start(tester, width: 1440, extraFiles: 96);
      await app.expandGuides();
      await app.open('beta.md');

      final visibleList = _list.hitTestable();
      final listScrollable = find.descendant(
        of: visibleList,
        matching: find.byType(Scrollable),
      );
      double scrollOffset() =>
          tester.state<ScrollableState>(listScrollable).position.pixels;
      await app.until(
        () =>
            (tester
                    .widget<ListView>(visibleList)
                    .childrenDelegate
                    .estimatedChildCount ??
                0) >=
            96,
        'the file index to finish publishing',
      );
      expect(_file('note-090.md'), findsNothing);
      await tester.drag(visibleList, const Offset(0, -480));
      await tester.pumpAndSettle();
      final before = scrollOffset();
      expect(before, greaterThan(250));
      await app.resize(1199);
      await tester.tap(find.byTooltip('Document outline').hitTestable());
      await tester.pumpAndSettle();
      expect(_files.hitTestable(), findsNothing);
      await app.resize(1440);
      expect(visibleList, findsOneWidget);
      expect(scrollOffset(), closeTo(before, 1));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
