import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show FlarkSurface, RenderFlarkSurface;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/document_find_panel.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

Finder _find(String name) => find.byKey(ValueKey('document-find-$name'));
final _editor = find.byType(LiveDocumentEditor);
final _surface = find.byType(live.FlarkEditorWidget);
const _original = '# Route\r\n\r\n8 km, 6 km, 7 km\r\n';

class _FindWorkspace {
  _FindWorkspace(this.tester, this.fixture);
  final WidgetTester tester;
  final IsolatedWorkspace fixture;

  LiveDocumentController get document =>
      tester.widget<LiveDocumentEditor>(_editor).controller;

  Future<void> until(bool Function() ready) async {
    const tick = Duration(milliseconds: 35);
    for (var i = 0; i < 160; i++) {
      await tester.runAsync(() => Future<void>.delayed(tick));
      await tester.pump(tick);
      if (ready()) return;
    }
    fail('The editor or find operation did not settle');
  }

  static Future<_FindWorkspace> open(
    WidgetTester tester, {
    required TargetPlatform platform,
    required double width,
    double height = 760,
    String original = _original,
  }) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final workspace = _FindWorkspace(tester, fixture);
    await tester.binding.setSurfaceSize(Size(width, height));
    await tester.runAsync(() async {
      await fixture.store.import('route.md', utf8.encode(original));
      await fixture.store.import(
        'other.md',
        utf8.encode('Other document only'),
      );
      final manager = WorkspaceManager(fixture.store);
      await manager.load();
      // Keep the same manual save path used in the desktop acceptance.
      final preferences = PreferencesStore(
        File('${manager.managed.path}/preferences.json'),
      );
      await preferences.load();
      await preferences.save(Preferences());
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Home(
            store: fixture.store,
            onLocale: (_) {},
            initialDocumentPath: '${fixture.store.root.path}/route.md',
          ),
        ),
      );
    });
    await workspace.until(
      () =>
          _editor.evaluate().isNotEmpty &&
          workspace.document.source.session.path == 'route.md',
    );
    await tester.pumpAndSettle();
    return workspace;
  }
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
  bool realIo = false,
}) async {
  Future<void> sendKeys() async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  // Native filesystem writes may spawn more work after the document clears
  // its dirty flag. Start saves in real time so that work isn't stranded in
  // the widget test's fake clock while waiting for the busy UI.
  if (realIo) {
    await tester.runAsync(sendKeys);
  } else {
    await sendKeys();
  }
  await tester.pump();
}

void main() {
  testWidgets('Windows find, resize, regex save and undo with semantics', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
    );
    final doc = app.document;
    final surface = tester.state<live.FlarkEditorWidgetState>(_surface);
    final focus = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
    final start = doc.source.text.indexOf('km');
    focus.requestFocus();
    doc.input.command(live.SetSelection(start, start + 2));
    final selection = doc.engine.selection;
    await tester.pump();

    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await app.until(() => doc.find.result?.matches.length == 3);
    expect(tester.widget<TextField>(_find('query')).controller!.text, 'km');
    expect(_find('results'), findsOneWidget);
    expect(doc.find.currentIndex, 0);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'km',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.escape);
    expect(_find('panel'), findsOneWidget);
    expect(_find('results'), findsOneWidget);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'km',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await app.until(() => doc.find.result?.matches.length == 3);
    await _key(tester, LogicalKeyboardKey.f3);
    expect(doc.find.currentIndex, 1);
    await _key(tester, LogicalKeyboardKey.f3, shift: true);
    expect(doc.find.currentIndex, 0);
    await _key(tester, LogicalKeyboardKey.enter, shift: true);
    expect(doc.find.currentIndex, 2);
    expect(doc.engine.selection, selection);
    expect(
      tester
          .widget<live.FlarkEditorWidget>(_surface)
          .searchHighlights!
          .value
          .ranges
          .length,
      3,
    );

    await tester.binding.setSurfaceSize(const Size(1190, 760));
    await tester.pumpAndSettle();
    expect(_find('results'), findsOneWidget);
    expect(tester.state<live.FlarkEditorWidgetState>(_surface), same(surface));
    expect(doc.find.currentIndex, 2);

    await tester.binding.setSurfaceSize(const Size(790, 760));
    await tester.pumpAndSettle();
    expect(tester.state<live.FlarkEditorWidgetState>(_surface), same(surface));
    expect(_find('panel'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.escape);
    expect(_find('panel'), findsOneWidget); // Results sheet closes first.
    await tester.binding.setSurfaceSize(const Size(1510, 760));
    await tester.pumpAndSettle();

    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    expect(_find('replacement'), findsOneWidget);
    expect(doc.find.currentIndex, 2);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(doc.source.session.text, _original);
    expect(doc.find.currentIndex, 2);
    await tester.tap(_find('regex'));
    await tester.enterText(_find('query'), r'(\d+) km');
    await tester.enterText(_find('replacement'), r'$1 公里');
    await app.until(() => doc.find.result?.matches.length == 3);
    expect(find.text('8 km → 8 公里'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.f3);
    expect(doc.find.currentIndex, 1);
    await tester.tap(_find('replace-all'), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(doc.source.session.text, '# Route\r\n\r\n8 公里, 6 公里, 7 公里\r\n');
    expect(doc.source.session.revision, 1);
    expect(doc.source.session.dirty, isTrue);
    await app.until(() => doc.find.result?.matches.isEmpty == true);
    final file = File('${app.fixture.store.root.path}/route.md');
    expect(await tester.runAsync(file.readAsString), _original);
    await _key(tester, LogicalKeyboardKey.keyS, control: true, realIo: true);
    await app.until(
      () =>
          !doc.source.session.dirty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );

    expect(
      await tester.runAsync(file.readAsString),
      '# Route\r\n\r\n8 公里, 6 公里, 7 公里\r\n',
    );
    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(doc.source.session.text, _original);
    expect(doc.source.session.dirty, isTrue);
    await app.until(() => doc.find.result?.matches.length == 3);
    expect(doc.find.currentIndex, 1);
    await _key(tester, LogicalKeyboardKey.keyS, control: true, realIo: true);
    await app.until(
      () =>
          !doc.source.session.dirty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );

    expect(await tester.runAsync(file.readAsString), _original);
    await _key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_find('panel'), findsNothing);
    expect(tester.state<live.FlarkEditorWidgetState>(_surface), same(surface));
    expect(focus.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
  }, semanticsEnabled: true);

  testWidgets('Windows find edits cannot bypass external save review', (
    tester,
  ) async {
    const original = '# Route\r\n\r\n8 km, 6 KM, 7 km\r\n';
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
      original: original,
    );
    final doc = app.document;
    final file = File('${app.fixture.store.root.path}/route.md');
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.enterText(_find('query'), 'km');
    await app.until(() => doc.find.result?.matches.length == 3);
    await tester.tap(_find('case'));
    await app.until(() => doc.find.result?.matches.length == 2);
    await tester.enterText(_find('replacement'), r'$5');
    await _key(tester, LogicalKeyboardKey.enter);
    await app.until(() => doc.find.result?.matches.length == 1);
    const replaced = '# Route\r\n\r\n8 \$5, 6 KM, 7 km\r\n';
    expect(doc.source.session.text, replaced);
    expect(await tester.runAsync(file.readAsString), original);

    const disk = 'External modification\r\n';
    await tester.runAsync(() => file.writeAsString(disk));
    await _key(tester, LogicalKeyboardKey.keyS, control: true, realIo: true);
    await app.until(() => find.text('Overwrite disk').evaluate().isNotEmpty);
    expect(doc.source.session.text, replaced);
    expect(doc.source.session.dirty, isTrue);
    expect(await tester.runAsync(file.readAsString), disk);

    final overwrite = find.text('Overwrite disk').hitTestable();
    await app.until(() => overwrite.evaluate().isNotEmpty);
    await tester.runAsync(() => tester.tap(overwrite));
    final confirm = find.text('Confirm').hitTestable();
    await app.until(() => confirm.evaluate().isNotEmpty);
    const newer = 'Newer external modification';
    await tester.runAsync(() => file.writeAsString(newer, flush: true));
    await tester.runAsync(() => tester.tap(confirm));
    await app.until(() => find.text(newer).evaluate().isNotEmpty);
    expect(doc.source.session.text, replaced);
    expect(doc.source.session.dirty, isTrue);
    expect(await tester.runAsync(file.readAsString), newer);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows F8 results sheet blocks editor input', (tester) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
    );
    final doc = app.document;
    final surface = tester.widget<live.FlarkEditorWidget>(_surface);
    surface.focusNode!.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.enterText(_find('query'), 'km');
    await app.until(() => doc.find.result?.matches.length == 3);
    expect(_find('results'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
    expect(_find('results'), findsOneWidget);
    expect(surface.focusNode!.hasFocus, isFalse);
    surface.focusNode!.requestFocus();
    await tester.pump();
    expect(surface.focusNode!.hasFocus, isFalse);
    await _key(tester, LogicalKeyboardKey.keyX);
    expect(doc.source.session.text, _original);
    await _key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_find('results'), findsNothing);
    expect(_find('panel'), findsOneWidget);
    expect(
      tester.widget<TextField>(_find('query')).focusNode!.hasFocus,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows Ctrl+P opens file filter when split results show', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1190,
    );
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.enterText(_find('query'), 'km');
    await app.until(() => app.document.find.result?.matches.length == 3);
    expect(_find('results'), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop-file-column')), findsNothing);
    await _key(tester, LogicalKeyboardKey.keyP, control: true);
    await tester.pumpAndSettle();
    expect(_find('results'), findsNothing);
    expect(find.byKey(const ValueKey('desktop-file-column')), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    final fileField = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('desktop-file-column')),
        matching: find.byType(TextField),
      ),
    );
    expect(fileField.focusNode!.hasFocus, isTrue);
    expect(app.document.source.session.text, _original);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows undo restores active ordinal and reading position', (
    tester,
  ) async {
    final text = [
      for (var i = 0; i < 205; i++)
        'Paragraph ${i == 22 || i == 110 || i == 190 ? 'needle' : i}',
    ].join('\n\n');
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
      original: text,
    );
    final doc = app.document;
    final editor = tester.state<live.FlarkEditorWidgetState>(_surface);
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.enterText(_find('query'), 'needle');
    await app.until(() => doc.find.result?.matches.length == 3);
    await _key(tester, LogicalKeyboardKey.f3);
    await tester.pumpAndSettle();
    expect(doc.find.currentIndex, 1);
    final reading = editor.viewportAnchor!;
    await tester.enterText(_find('replacement'), 'changed');
    await tester.tap(_find('replace'), kind: PointerDeviceKind.mouse);
    await app.until(() => doc.find.result?.matches.length == 2);
    await tester.pumpAndSettle();
    expect(doc.source.session.text, isNot(text));
    expect(editor.viewportAnchor!.offset, greaterThan(reading.offset + 500));
    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    await app.until(() => doc.find.result?.matches.length == 3);
    await tester.pumpAndSettle();
    expect(doc.find.currentIndex, 1);
    expect(doc.source.session.text, text);
    expect(editor.viewportAnchor!.offset, reading.offset);
    expect(editor.viewportAnchor!.y, closeTo(reading.y, 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows undo reveals the original wide-table match', (
    tester,
  ) async {
    const marker = 'needle';
    final text = [
      '| ${List.generate(18, (i) => 'H$i').join(' | ')} |',
      '| ${List.filled(18, '---').join(' | ')} |',
      '| ${[...List.generate(17, (i) => 'C$i'), marker].join(' | ')} |',
      '| ${[marker, ...List.generate(17, (i) => 'D$i')].join(' | ')} |',
    ].join('\n');
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 340,
      original: text,
    );
    final doc = app.document;
    final selection = doc.engine.selection;
    final first = text.indexOf(marker);
    final second = text.lastIndexOf(marker);
    final render = tester.renderObject(
      find.descendant(
        of: _surface,
        matching: find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == 'FlarkSurface',
        ),
      ),
    );
    final active = tester
        .widget<live.FlarkEditorWidget>(_surface)
        .activeSearchHighlightColor!;

    void expectVisibleMatch() {
      Rect? clip;
      final glyphs = <(Rect, Rect)>[];
      expect(
        render,
        paints..everything((method, args) {
          if (method == #clipRect) clip = args.first as Rect;
          if (method == #drawRect &&
              (args[1] as Paint).color.toARGB32() == active.toARGB32() &&
              clip != null) {
            glyphs.add((args.first as Rect, clip!));
          }
          return true;
        }),
      );
      expect(glyphs, hasLength(marker.length));
      for (final (rect, clip) in glyphs) {
        expect(rect.left, greaterThanOrEqualTo(clip.left));
        expect(rect.right, lessThanOrEqualTo(clip.right));
      }
    }

    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.enterText(_find('query'), marker);
    await tester.enterText(_find('replacement'), 'changed');
    await app.until(() => doc.find.current?.start == first);
    await tester.pumpAndSettle();
    expectVisibleMatch();

    await _key(tester, LogicalKeyboardKey.enter);
    final replaced = text.replaceFirst(marker, 'changed');
    await app.until(() => doc.find.result?.matches.length == 1);
    await tester.pumpAndSettle();
    expect(doc.find.current?.start, second + 1);
    expect(doc.source.session.text, replaced);
    expectVisibleMatch();

    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    await app.until(() => doc.find.result?.matches.length == 2);
    await tester.pumpAndSettle();
    expect(doc.find.currentIndex, 0);
    expect(doc.source.session.text, text);
    expect(doc.engine.selection, selection);
    expectVisibleMatch();

    await _key(tester, LogicalKeyboardKey.enter);
    await app.until(() => doc.find.result?.matches.length == 1);
    expect(doc.source.session.text, replaced);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('F8 keeps the actual find input, not the expanded replace row', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
    );
    final doc = app.document;
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.enterText(_find('query'), 'km');
    await tester.enterText(_find('replacement'), '公里');
    await app.until(() => doc.find.result?.matches.length == 3);
    await tester.tap(
      find.descendant(of: _find('results'), matching: find.byType(IconButton)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(_find('results'), findsNothing);
    final replacement = tester.widget<TextField>(_find('replacement'));
    expect(replacement.focusNode!.hasFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.pumpAndSettle();
    final query = tester.widget<TextField>(_find('query'));
    expect(query.focusNode!.hasFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
    expect(query.focusNode!.hasFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(doc.find.currentIndex, 1);
    expect(doc.source.session.text, _original);
    await tester.tap(_find('replacement'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
    expect(replacement.focusNode!.hasFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(doc.source.session.text, '# Route\r\n\r\n8 km, 6 公里, 7 km\r\n');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Ctrl+F searches a fresh body selection; Ctrl+H does not', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
    );
    final doc = app.document;
    final body = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
    final km = doc.engine.source.indexOf('km');
    body.requestFocus();
    doc.input.command(live.SetSelection(km, km + 2));
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await app.until(() => doc.find.result?.matches.length == 3);
    await _key(tester, LogicalKeyboardKey.f3);
    expect(doc.find.currentIndex, 1);

    final title = doc.engine.source.indexOf('Route');
    body.requestFocus();
    doc.input.command(live.SetSelection(title, title + 5));
    await tester.pump();
    expect(body.hasFocus, isTrue);
    expect(doc.input.selectedText, 'Route');
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    expect(doc.find.currentIndex, 1);
    expect(tester.widget<TextField>(_find('query')).controller!.text, 'km');

    body.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await app.until(() => doc.find.result?.matches.length == 1);
    expect(tester.widget<TextField>(_find('query')).controller!.text, 'Route');
    expect(doc.input.selectedText, 'Route');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows Ctrl+F closes the narrow sheet and resumes typing', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 340,
    );
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.enterText(_find('query'), 'km');
    await app.until(() => app.document.find.result?.matches.length == 3);
    await tester.tap(_find('count'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(_find('results'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.pumpAndSettle();
    expect(_find('results'), findsNothing);
    final query = tester.widget<TextField>(_find('query'));
    expect(query.focusNode!.hasFocus, isTrue);
    expect(
      query.controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 2),
    );
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'Route',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await app.until(() => app.document.find.result?.matches.length == 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows Ctrl+Z continues only through contiguous replacements', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1510,
    );
    final doc = app.document;
    final body = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.enterText(_find('query'), 'km');
    await tester.enterText(_find('replacement'), '公里');
    await app.until(() => doc.find.result?.matches.length == 3);
    await _key(tester, LogicalKeyboardKey.f3);
    await _key(tester, LogicalKeyboardKey.enter);
    await app.until(() => doc.find.result?.matches.length == 2);
    await _key(tester, LogicalKeyboardKey.enter);
    await app.until(() => doc.find.result?.matches.length == 1);
    expect(doc.source.session.text, '# Route\r\n\r\n8 km, 6 公里, 7 公里\r\n');

    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    await app.until(() => doc.find.result?.matches.length == 2);
    expect(doc.source.session.text, '# Route\r\n\r\n8 km, 6 公里, 7 km\r\n');
    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    await app.until(() => doc.find.result?.matches.length == 3);
    expect(doc.source.session.text, _original);
    expect(doc.find.currentIndex, 1);
    final replacement = tester.widget<TextField>(_find('replacement'));
    expect(replacement.controller!.text, '公里');

    await _key(tester, LogicalKeyboardKey.enter);
    await app.until(() => doc.find.result?.matches.length == 2);
    final once = doc.source.session.text;
    final end = doc.engine.source.length;
    doc.input.command(live.SetSelection(end, end));
    doc.input.command(const live.InsertText('ordinary'));
    await app.until(() => doc.find.result?.matches.length == 2);
    expect(doc.source.session.text, '${once}ordinary');
    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(doc.source.session.text, '${once}ordinary');

    body.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(doc.source.session.text, once);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('phone search respects the IME and results back order', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.android,
      width: 320,
      original: '# Route\n\n灯塔和另一座灯塔\n',
    );
    final doc = app.document;
    await tester.tap(_find('open'));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentFindExitIcon), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '灯',
        selection: TextSelection.collapsed(offset: 1),
        composing: TextRange(start: 0, end: 1),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(doc.find.result, isNull);
    expect(
      tester.widget<TextField>(_find('query')).controller!.value.composing,
      const TextRange(start: 0, end: 1),
    );
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '灯塔',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await app.until(() => doc.find.result?.matches.length == 2);
    final sameEditor = tester.state<live.FlarkEditorWidgetState>(_surface);
    await tester.tap(_find('count'));
    await tester.pumpAndSettle();
    expect(_find('results'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_find('results'), findsNothing);
    expect(_find('panel'), findsOneWidget);
    expect(
      tester.state<live.FlarkEditorWidgetState>(_surface),
      same(sameEditor),
    );
    await tester.tap(_find('exit'));
    await tester.pumpAndSettle();
    expect(_find('panel'), findsNothing);
    expect(_editor, findsOneWidget);
    expect(doc.source.session.dirty, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (width, height, keyboard) in [
    (320.0, 640.0, 300.0),
    (360.0, 740.0, 340.0),
    (360.0, 800.0, 320.0),
    (320.0, 568.0, 300.0),
  ]) {
    testWidgets(
      'phone replace leaves editor visible above keyboard at ${width.toInt()}×${height.toInt()}',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, height);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        final app = await _FindWorkspace.open(
          tester,
          platform: TargetPlatform.android,
          width: width,
          height: height,
        );
        final doc = app.document;
        Future<void> updateKeyboard(double value) async {
          tester.view.viewInsets = FakeViewPadding(bottom: value);
          await tester.pumpAndSettle();
        }

        void expectUsable(Iterable<String> names, double inset) {
          expect(tester.takeException(), isNull);
          if (_find('panel').evaluate().isNotEmpty) {
            final context = tester.element(_find('panel'));
            expect(MediaQuery.textScalerOf(context).scale(12), 24);
          }
          final editor = tester.getRect(_surface);
          expect(editor.height, greaterThanOrEqualTo(48));
          expect(editor.bottom, lessThanOrEqualTo(height - inset));
          for (final name in names) {
            final button = _find(name);
            expect(button.hitTestable(), findsOneWidget, reason: name);
            expect(
              tester.getRect(button).bottom,
              lessThanOrEqualTo(height - inset),
              reason: name,
            );
          }
        }

        void expectActivePainted() {
          final hit = doc.find.current!;
          final painted = tester.renderObject<RenderFlarkSurface>(
            find.byType(FlarkSurface),
          );
          final active = painted.localToGlobal(
            painted.caretRectAt(hit.start).center,
          );
          final visible = tester.getRect(_surface);
          expect(
            visible.contains(active),
            isTrue,
            reason: '$active outside $visible for match at ${hit.start}',
          );
        }

        final regex = height == 568;
        await tester.tap(_find('open'));
        await tester.pumpAndSettle();
        expect(
          MediaQuery.textScalerOf(tester.element(_find('panel'))).scale(12),
          24,
        );
        if (regex) await tester.tap(_find('regex'));
        await tester.enterText(_find('query'), regex ? r'(\d) km' : 'km');
        await app.until(() => doc.find.result?.matches.length == 3);
        final queryFocus = tester.widget<TextField>(_find('query')).focusNode!;
        expect(queryFocus.hasFocus, isTrue);
        await updateKeyboard(keyboard);
        expect(queryFocus.hasFocus, isTrue);
        expectUsable(['exit', 'toggle-replace'], keyboard);
        expectActivePainted();
        await tester.tap(_find('toggle-replace'));
        await tester.pumpAndSettle();
        expectUsable(['exit', 'replace', 'replace-all'], keyboard);
        final delete = _find('replace');
        final deleteAll = _find('replace-all');
        final deleteIcon = tester.widget<Icon>(
          find.descendant(of: delete, matching: find.byType(Icon)),
        );
        final deleteAllIcon = tester.widget<Icon>(
          find.descendant(of: deleteAll, matching: find.byType(Icon)),
        );
        expect(deleteIcon.icon, Icons.delete_outline);
        expect(deleteAllIcon.icon, Icons.delete_sweep_outlined);
        expect(
          find.descendant(of: delete, matching: find.text('1')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: deleteAll, matching: find.text('All')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: delete, matching: find.byTooltip('Delete')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: deleteAll,
            matching: find.byTooltip('Delete all'),
          ),
          findsOneWidget,
        );
        expect(doc.source.session.revision, 0);
        await tester.enterText(
          _find('replacement'),
          regex ? r'$1 mi' : 'kilometres',
        );
        await tester.pumpAndSettle();
        expectUsable(['exit', 'replace', 'replace-all'], keyboard);
        if (regex) {
          await tester.tap(_find('more'));
          await tester.pumpAndSettle();
          expect(find.text('8 km → 8 mi'), findsOneWidget);
          await tester.tap(find.text('Next match'));
          await tester.pumpAndSettle();
          expect(doc.find.current?.text, '6 km');
          expectActivePainted();
        }
        await tester.tap(_find('replace'));
        await app.until(() => doc.find.result?.matches.length == 2);
        expectActivePainted();
        expectUsable(['exit', 'replace', 'replace-all'], keyboard);
        expect(
          tester.widget<live.FlarkEditorWidget>(_surface).searchHighlights,
          isNotNull,
        );
        final replaceFocus = tester
            .widget<TextField>(_find('replacement'))
            .focusNode!;
        expect(replaceFocus.hasFocus, isTrue);
        await updateKeyboard(0);
        expect(replaceFocus.hasFocus, isTrue);
        expectUsable(['exit', 'replace', 'replace-all', 'regex', 'case'], 0);
        expectActivePainted();
        await tester.tap(_find('replacement'));
        await updateKeyboard(keyboard);
        expect(replaceFocus.hasFocus, isTrue);
        expectUsable(['exit', 'replace', 'replace-all'], keyboard);
        await tester.tap(_find('replace-all'));
        await app.until(() => doc.find.result?.matches.isEmpty == true);
        expect(
          doc.source.session.text,
          _original.replaceAll('km', regex ? 'mi' : 'kilometres'),
        );
        expectUsable(['exit'], keyboard);
        await tester.tap(_find('exit'));
        await updateKeyboard(0);
        expect(_find('panel'), findsNothing);
        expectUsable([], 0);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('far last match remains completely visible during phone relayout', (
    tester,
  ) async {
    const width = 320.0, height = 640.0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(width, height);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final original =
        '# Route\n\n${List.generate(220, (i) => 'Route line $i\n\n').join()}last needle\n';
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.android,
      width: width,
      height: height,
      original: original,
    );
    final doc = app.document;
    void expectFullMatch(String phase) {
      expect(tester.takeException(), isNull);
      final hit = doc.find.current!;
      expect(hit.start, original.lastIndexOf('needle'));
      final painted = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final visible = tester.getRect(_surface).inflate(1);
      for (final offset in [hit.start, hit.end]) {
        final caret = painted.caretRectAt(offset);
        final start = painted.localToGlobal(caret.topLeft);
        final end = painted.localToGlobal(caret.bottomRight);
        expect(
          visible.contains(start) && visible.contains(end),
          isTrue,
          reason: '$phase: caret $start–$end outside $visible',
        );
      }
    }

    await tester.tap(_find('open'));
    await tester.pumpAndSettle();
    await tester.enterText(_find('query'), 'needle');
    await app.until(() => doc.find.result?.matches.length == 1);
    await tester.pumpAndSettle();
    expectFullMatch('find');
    await tester.tap(_find('toggle-replace'));
    await tester.pumpAndSettle();
    expectFullMatch('replace opened');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expectFullMatch('keyboard shown');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(
      MediaQuery.textScalerOf(tester.element(_find('panel'))).scale(12),
      24,
    );
    expectFullMatch('font enlarged');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expectFullMatch('keyboard hidden');
    expect(doc.source.session.revision, 0);
    await tester.pumpWidget(const SizedBox());
  });

  for (final change in ['keyboard', 'font']) {
    testWidgets('body caret wins over search hit after $change reflow', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final original = [
        'unique needle',
        for (var i = 0; i < 100; i++) 'Paragraph $i',
        'Last editing line',
      ].join('\n\n');
      final app = await _FindWorkspace.open(
        tester,
        platform: TargetPlatform.android,
        width: 360,
        height: 740,
        original: original,
      );
      final doc = app.document;
      await tester.tap(_find('open'));
      await tester.pumpAndSettle();
      await tester.enterText(_find('query'), 'needle');
      await app.until(() => doc.find.current?.start == 7);
      await tester.pumpAndSettle();

      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(of: _surface, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      final render = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      Rect globalCaret(int offset) {
        final caret = render.caretRectAt(offset);
        return Rect.fromPoints(
          render.localToGlobal(caret.topLeft),
          render.localToGlobal(caret.bottomRight),
        );
      }

      final tail = original.lastIndexOf('Last editing line');
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      final point = globalCaret(tail + 5).center;
      expect(tester.getRect(_surface).contains(point), isTrue);
      await tester.tapAt(point, kind: PointerDeviceKind.touch);
      await tester.pumpAndSettle();
      final selection = doc.engine.selection;
      final editor = tester.widget<live.FlarkEditorWidget>(_surface);
      expect(editor.focusNode?.hasPrimaryFocus, isTrue);
      expect(selection.extent, greaterThan(tail));
      expect(_find('panel'), findsOneWidget);
      final heightBefore = tester.getSize(_surface).height;

      if (change == 'keyboard') {
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      } else {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
      }
      await tester.pumpAndSettle();
      final viewport = tester.getRect(_surface).inflate(1);
      final caret = globalCaret(selection.extent);
      if (change == 'keyboard') {
        expect(tester.getSize(_surface).height, lessThan(heightBefore));
      } else {
        expect(
          MediaQuery.textScalerOf(tester.element(_find('panel'))).scale(12),
          24,
        );
      }
      expect(doc.engine.selection, selection);
      expect(editor.focusNode?.hasPrimaryFocus, isTrue);
      expect(
        viewport.contains(caret.topLeft),
        isTrue,
        reason: 'editing caret $caret should stay inside $viewport',
      );
      expect(viewport.contains(caret.bottomRight), isTrue);
      expect(viewport.overlaps(globalCaret(7)), isFalse);
      expect(doc.find.current?.start, 7);

      // An intentional result click can still leave the editing caret offscreen.
      final Finder next;
      if (change == 'keyboard') {
        await tester.tap(_find('more').hitTestable());
        await tester.pumpAndSettle();
        next = find.text('Next match').hitTestable();
      } else {
        next = _find('next').hitTestable();
      }
      expect(next, findsOneWidget);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(tester.getRect(_surface).overlaps(globalCaret(7)), isTrue);
      expect(doc.engine.selection, selection);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Windows font changes keep the last match and body selection', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final original = [
      for (var i = 0; i < 220; i++) 'Paragraph $i',
      'last needle',
    ].join('\n\n');
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1150,
      original: original,
    );
    final doc = app.document;
    doc.input.command(const live.SetSelection(0, 9));
    final selection = doc.engine.selection;
    await _key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.enterText(_find('query'), 'needle');
    await app.until(
      () => doc.find.current?.start == original.lastIndexOf('needle'),
    );

    void expectVisible() {
      final match = doc.find.current!;
      final render = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final viewport = tester.getRect(_surface).inflate(1);
      for (final offset in [match.start, match.end]) {
        final caret = render.caretRectAt(offset);
        expect(viewport.contains(render.localToGlobal(caret.topLeft)), isTrue);
        expect(
          viewport.contains(render.localToGlobal(caret.bottomRight)),
          isTrue,
        );
      }
      expect(doc.engine.selection, selection);
    }

    await tester.pumpAndSettle();
    expectVisible();
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.pumpAndSettle();
    expectVisible();
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(
      MediaQuery.textScalerOf(tester.element(_find('panel'))).scale(12),
      24,
    );
    expectVisible();
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [600.0, 790.0]) {
    testWidgets('Windows text scaling respects caret visibility at $width', (
      tester,
    ) async {
      const height = 683.0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, height);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final original = [
        'needle',
        for (var i = 0; i < 36; i++) 'Body line $i',
      ].join('\n\n');
      final app = await _FindWorkspace.open(
        tester,
        platform: TargetPlatform.windows,
        width: width,
        height: height,
        original: original,
      );
      final doc = app.document;
      // Cover both the open-find reproduction and the standalone editor.
      if (width == 600) {
        await _key(tester, LogicalKeyboardKey.keyF, control: true);
        await tester.enterText(_find('query'), 'needle');
        await app.until(() => doc.find.current?.text == 'needle');
        await tester.pumpAndSettle();
      }
      final body = tester.widget<live.FlarkEditorWidget>(_surface).focusNode!;
      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(of: _surface, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      final render = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      Offset pointAt(int offset) =>
          render.localToGlobal(render.caretRectAt(offset).center);
      Rect viewport() => tester.getRect(_surface);
      for (var i = 0; i < 3; i++) {
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      final target = pointAt(original.length - 1);
      expect(viewport().contains(target), isTrue);
      await tester.tapAt(target, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(body.hasPrimaryFocus, isTrue);
      final selection = doc.engine.selection;
      expect(selection.extent, greaterThan(original.lastIndexOf('Body')));
      expect(viewport().contains(pointAt(selection.extent)), isTrue);

      Future<void> scale(double factor) async {
        tester.platformDispatcher.textScaleFactorTestValue = factor;
        await tester.pumpAndSettle();
        expect(
          MediaQuery.textScalerOf(tester.element(_surface)).scale(16),
          16 * factor,
        );
        expect(body.hasPrimaryFocus, isTrue);
        expect(doc.engine.selection, selection);
      }

      await scale(2);
      expect(viewport().contains(pointAt(selection.extent)), isTrue);
      if (width == 600) {
        await _key(tester, LogicalKeyboardKey.f3);
        await tester.pumpAndSettle();
        expect(viewport().contains(pointAt(0)), isTrue);
        expect(doc.engine.selection, selection);
      }

      // Moving the viewport away, without editing, gives priority back to
      // reading. A later scale change must not jump back to the stale caret.
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(viewport().contains(pointAt(selection.extent)), isFalse);
      await scale(1);
      expect(scroll.pixels, 0);
      expect(viewport().contains(pointAt(0)), isTrue);
      expect(viewport().contains(pointAt(selection.extent)), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('syntax and structural refusals appear without editing source', (
    tester,
  ) async {
    final app = await _FindWorkspace.open(
      tester,
      platform: TargetPlatform.windows,
      width: 1320,
      original: '[old]\n\n[old]: one.md\n[new]: two.md',
    );
    final doc = app.document;
    await _key(tester, LogicalKeyboardKey.keyH, control: true);
    await tester.tap(_find('regex'));
    await tester.enterText(_find('query'), '[');
    await app.until(
      () => find.text('Invalid regular expression.').evaluate().isNotEmpty,
    );
    await tester.tap(_find('regex'));
    await tester.enterText(_find('query'), 'old');
    await tester.enterText(_find('replacement'), 'new');
    await app.until(() => doc.find.result?.matches.length == 1);
    await tester.tap(_find('replace-all'));
    await tester.pumpAndSettle();
    expect(
      find.text('Replacement would change the Markdown structure.'),
      findsOneWidget,
    );
    expect(doc.source.session.revision, 0);
    expect(doc.engine.document.resources.single.destination, 'one.md');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'switching documents cancels a queued query and clears highlights',
    (tester) async {
      final app = await _FindWorkspace.open(
        tester,
        platform: TargetPlatform.windows,
        width: 1510,
      );
      final old = app.document;
      await _key(tester, LogicalKeyboardKey.keyF, control: true);
      await tester.enterText(_find('query'), 'km');
      await app.until(() => old.find.result?.matches.length == 3);
      await tester.enterText(_find('query'), 'Route');
      final target = find.byKey(const ValueKey('document:other.md'));
      await tester.runAsync(() => tester.tap(target.hitTestable()));
      await app.until(() => app.document.source.session.path == 'other.md');
      await tester.pump(const Duration(milliseconds: 300));
      expect(old.find.result, isNull);
      expect(_find('panel'), findsNothing);
      expect(
        tester.widget<live.FlarkEditorWidget>(_surface).searchHighlights,
        isNull,
      );
      expect(app.document.source.session.text, 'Other document only');
      expect(old.source.session.text, _original);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
