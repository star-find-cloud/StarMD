import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart'
    show FlarkSurface, RenderFlarkSurface;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:starmd/editor/inline_html_block.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/main.dart' as app;
import 'package:starmd/ui/offline_html_page.dart';
import 'package:starmd/ui/fields_dialog.dart';
import 'package:starmd/ui/workspace_resource_page.dart';

class PreviewWindow {
  PreviewWindow(this.owner);
  final int owner;
  final u = DynamicLibrary.open('user32.dll');
  int get visible {
    final next = u
        .lookupFunction<
          IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
          int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
        >('FindWindowExW');
    final style = u
        .lookupFunction<IntPtr Function(IntPtr, Int32), int Function(int, int)>(
          'GetWindowLongPtrW',
        );
    final klass = 'STATIC'.toNativeUtf16();
    try {
      var child = 0;
      while ((child = next(owner, child, klass, nullptr)) != 0) {
        if ((style(child, -16) & 0x10000000) != 0) return child;
      }
      return 0;
    } finally {
      malloc.free(klass);
    }
  }
}

Element? find(bool Function(Widget) match, [Element? root]) {
  final start = root ?? WidgetsBinding.instance.rootElement;
  Element? result;
  void visit(Element node) {
    if (result != null || !node.mounted) return;
    if (match(node.widget)) {
      result = node;
      return;
    }
    node.visitChildren(visit);
  }

  if (start != null) visit(start);
  return result;
}

Future<Element> waitFor(
  String label,
  bool Function(Widget) match, [
  Element? scope,
]) async {
  for (var i = 0; i < 160; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final candidate = find(match, scope);
    if (candidate != null) return candidate;
  }
  throw StateError('Not found: $label');
}

Future<ButtonStyleButton> labeledButton(
  Set<String> labels, [
  Element? scope,
]) async {
  for (var i = 0; i < 160; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final text = find((w) => w is Text && labels.contains(w.data), scope);
    final button =
        text?.findAncestorWidgetOfExactType<TextButton>() ??
        text?.findAncestorWidgetOfExactType<FilledButton>();
    if (button?.onPressed != null) return button!;
  }
  throw StateError('Button not found: $labels');
}

int ownWindow = 0;
Future<void> sizeOwnTestWindow(int width) async {
  final lib = DynamicLibrary.open('user32.dll');
  final nextWindow = lib
      .lookupFunction<
        IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
        int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowExW');
  final windowPid = lib
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  final getDpi = lib.lookupFunction<Uint32 Function(IntPtr), int Function(int)>(
    'GetDpiForWindow',
  );
  final resize = lib
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
        int Function(int, int, int, int, int, int, int)
      >('SetWindowPos');
  final name = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final owner = calloc<Uint32>();
  try {
    var handle = 0;
    do {
      handle = nextWindow(0, handle, name, nullptr);
      if (handle == 0) throw StateError('Test window not found');
      windowPid(handle, owner);
    } while (owner.value != pid);
    ownWindow = handle;
    final scale = getDpi(handle) / 96;
    if (resize(
          handle,
          0,
          0,
          0,
          (width * scale).round(),
          (800 * scale).round(),
          0x16,
        ) ==
        0) {
      throw StateError('Could not resize test window');
    }
  } finally {
    calloc.free(owner);
    malloc.free(name);
  }
  await Future<void>.delayed(const Duration(milliseconds: 500));
}

Future<void> captureOwnFlutterFrame(File path) async {
  final view = RendererBinding.instance.renderViews.first;
  final layer = view.debugLayer;
  if (layer is! OffsetLayer) throw StateError('Expected Flutter scene layer');
  final image = await layer.toImage(view.paintBounds);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await path.writeAsBytes(bytes.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

void check(bool value, String label) {
  if (!value) throw StateError(label);
}

List<Element> matching(bool Function(Widget) query) {
  final result = <Element>[];
  void visit(Element e) {
    if (e.mounted && query(e.widget)) result.add(e);
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return result;
}

Future<void> settle([int millis = 450]) =>
    Future<void>.delayed(Duration(milliseconds: millis));

Future<void> until(String label, Future<bool> Function() condition) async {
  for (var i = 0; i < 140; i++) {
    if (await condition()) return;
    await settle(80);
  }
  throw StateError('Not complete: $label');
}

Rect bounds(Element e) {
  final r = e.renderObject! as RenderBox;
  return r.localToGlobal(Offset.zero) & r.size;
}

void focusKey(
  PhysicalKeyboardKey p,
  LogicalKeyboardKey l, {
  bool ctrl = false,
}) {
  void dispatch(PhysicalKeyboardKey p, LogicalKeyboardKey l, bool down) {
    final now = Duration(microseconds: DateTime.now().microsecondsSinceEpoch);
    final e = down
        ? KeyDownEvent(timeStamp: now, physicalKey: p, logicalKey: l)
        : KeyUpEvent(timeStamp: now, physicalKey: p, logicalKey: l);
    HardwareKeyboard.instance.handleKeyEvent(e);
    ServicesBinding.instance.keyEventManager.keyMessageHandler?.call(
      KeyMessage([e], null),
    );
  }

  if (ctrl) {
    dispatch(
      PhysicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.controlLeft,
      true,
    );
  }
  dispatch(p, l, true);
  dispatch(p, l, false);
  if (ctrl) {
    dispatch(
      PhysicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.controlLeft,
      false,
    );
  }
}

Future<void> main() async {
  const path = String.fromEnvironment('STARMDS_DEBUG_WORKSPACE');
  if (!kDebugMode ||
      !Platform.isWindows ||
      path.isEmpty ||
      !Directory(path).isAbsolute ||
      !File('$path/.joint-testing-fixture').existsSync()) {
    throw StateError(
      'Use a new isolated Windows Debug fixture; see OFFLINE_HTML_JOINT_REVIEW.md.',
    );
  }
  final root = Directory(path);
  if (root.listSync().any((entry) {
    final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
    return name != '.joint-testing-fixture' && name != 'pinned-design';
  })) {
    throw StateError('Refusing to reuse a non-empty workspace.');
  }

  // Let the launcher hold a process handle before the window can close.
  stdout.writeln('STARMDS_TEST_PID=$pid');
  final evidence = root.parent;
  final log = File('$path/joint-result.txt');
  await log.writeAsString('StarMD official Windows Debug joint review\n');
  Future<void> note(String message) async {
    await log.writeAsString('$message\n', mode: FileMode.append, flush: true);
    stdout.writeln(message);
  }

  Future<void> image(String name) =>
      captureOwnFlutterFrame(File('${evidence.path}/$name.png'));
  Future<void> write(String name, String value) async {
    final f = File('$path/$name');
    await f.parent.create(recursive: true);
    await f.writeAsString(value, flush: true);
  }

  Future<Element> byKey(String key) =>
      waitFor(key, (w) => w.key == ValueKey(key));
  Future<Element> text(Set<String> words, [Element? root]) => waitFor(
    words.join('/'),
    (w) => w is Text && words.contains(w.data),
    root,
  );
  int id = 520;
  void pointer(Offset point, {bool secondary = false}) {
    final pointer = id++;
    final b = GestureBinding.instance;
    b.handlePointerEvent(
      PointerDownEvent(
        pointer: pointer,
        position: point,
        kind: PointerDeviceKind.mouse,
        buttons: secondary ? kSecondaryMouseButton : kPrimaryMouseButton,
      ),
    );
    b.handlePointerEvent(
      PointerUpEvent(
        pointer: pointer,
        position: point,
        kind: PointerDeviceKind.mouse,
      ),
    );
  }

  void tap(Element e) => pointer(bounds(e).center);
  Future<void> act(Set<String> words, [Element? scope]) async {
    (await labeledButton(words, scope)).onPressed!();
    await settle();
  }

  Future<void> visibleIcon(Set<String> labels, [Element? scope]) async {
    final e = await waitFor(
      labels.join('/'),
      (w) =>
          w is IconButton && w.onPressed != null && labels.contains(w.tooltip),
      scope,
    );
    (e.widget as IconButton).onPressed!();
    await settle();
  }

  Future<void> fill(Element scope, String value) async {
    final e = await waitFor(
      'editable field',
      (w) => w is EditableText,
      scope,
    ) as StatefulElement;
    final field = e.state as EditableTextState;
    field.widget.focusNode.requestFocus();
    field.userUpdateTextEditingValue(
      TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      ),
      SelectionChangedCause.keyboard,
    );
    await settle();
  }

  Future<void> tree(String key, {bool expand = false}) async {
    Element? currentRow() => find((w) => w.key == ValueKey(key));

    // A refresh can replace the row while ensureVisible or the next frame
    // is pending. Reacquire the current render box before sending the tap.
    await until('visible and clickable file-tree row $key', () async {
      Element? row = currentRow();
      if (row == null || ModalRoute.of(row)?.isCurrent == false) return false;
      bool expanded(Element row) =>
          find((w) => w is Icon && w.icon == Icons.folder_open_outlined, row) !=
          null;
      if (expand && expanded(row)) return true;
      final oldBox = row.findRenderObject();
      if (oldBox is! RenderBox || !oldBox.attached || !oldBox.hasSize) {
        return false;
      }
      await Scrollable.ensureVisible(row, alignment: .4);
      await WidgetsBinding.instance.endOfFrame;

      row = currentRow();
      if (row == null || ModalRoute.of(row)?.isCurrent == false) return false;
      if (expand && expanded(row)) return true;
      final target = find((w) => w is InkWell && w.onTap != null, row);
      final box = target?.findRenderObject();
      if (target == null ||
          box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          box.size.isEmpty) {
        return false;
      }

      final point = box.localToGlobal(box.size.center(Offset.zero));
      final hits = HitTestResult();
      GestureBinding.instance.hitTestInView(
        hits,
        point,
        View.of(target).viewId,
      );
      if (!hits.path.any((entry) {
        final hit = entry.target;
        if (hit is! RenderObject) return false;
        for (RenderObject? node = hit; node != null; node = node.parent) {
          if (identical(node, box)) return true;
        }
        return false;
      })) {
        return false;
      }
      pointer(point);
      await settle();
      return true;
    });
  }

  Future<LiveDocumentEditor> open(String name) async {
    final segments = name.split('/');
    for (var i = 1; i < segments.length; i++) {
      if (find((w) => w.key == ValueKey('document:$name')) != null) break;
      await tree('directory:${segments.take(i).join('/')}', expand: true);
    }
    await tree('document:$name');
    return (await waitFor(
          name,
          (w) => w is LiveDocumentEditor && w.documentPath == name,
        )).widget
        as LiveDocumentEditor;
  }

  Future<void> jump(int source, [double y = 180]) async {
    final e = await waitFor(
      'Flark editor',
      (w) => w is live.FlarkEditorWidget,
    ) as StatefulElement;
    (e.state as live.FlarkEditorWidgetState).revealSource(source, viewportY: y);
    await settle();
  }

  Future<Offset> at(int source) async {
    final r =
        (await waitFor(
              'Flark render surface',
              (w) => w is FlarkSurface,
            )).renderObject!
            as RenderFlarkSurface;
    return r.localToGlobal(r.caretRectAt(source).center);
  }

  void esc() => focusKey(PhysicalKeyboardKey.escape, LogicalKeyboardKey.escape);
  Future<void> pick(String target, String preview) async {
    final search = await byKey('html-reference-search');
    await fill(search, 'seat');
    await byKey('html-reference-file:prototype/mobile/seat.html');
    tap(await byKey('html-reference-file:$target'));
    await text({preview});
  }

  Future<Element> block(String reference) => waitFor(
    reference,
    (w) => w is InlineHtmlReference && w.reference == reference,
  );
  Future<void> checkMore(Element slot, String phase) async {
    final home =
        (await waitFor('official Home', (w) => w is app.Home)).widget
            as app.Home;
    for (final dark in [false, true]) {
      home.onDark?.call(dark);
      await settle();
      final popup = await waitFor(
        'HTML card more',
        (w) => w is PopupMenuButton<bool>,
        slot,
      );
      final icon = await waitFor(
        'HTML card more icon',
        (w) => w is Icon,
        popup,
      );
      final theme = Theme.of(icon);
      final color = (icon.widget as Icon).color ?? IconTheme.of(icon).color!;
      final bg = theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow;
      final pair = [color.computeLuminance(), bg.computeLuminance()]..sort();
      final contrast = (pair.last + .05) / (pair.first + .05);
      check(
        theme.brightness == (dark ? Brightness.dark : Brightness.light) &&
            contrast >= 3,
        '$phase more icon contrast is $contrast',
      );
      await image('joint-more-$phase-${dark ? 'dark' : 'light'}');
      await note(
        'N8_MORE_ICON $phase ${dark ? 'dark' : 'light'} contrast=${contrast.toStringAsFixed(2)}',
      );
    }
    home.onDark?.call(false);
    await settle();
  }

  Future<Element> runPage(Element slot, {bool verifyMore = false}) async {
    if (verifyMore) await checkMore(slot, 'pending');
    await act({'Review local dependencies', '核对本地依赖'}, slot);
    check(
      find((w) => w is OfflineHtmlSurface, slot) == null,
      'page ran before confirmation',
    );
    if (verifyMore) await checkMore(slot, 'reviewed');
    await act({'Run offline', '离线运行'}, slot);
    check(
      find((w) => w is OfflineHtmlSurface, slot) == null,
      'page ran while confirmation open',
    );
    await act({'Run just once', '仅运行这一次'});
    return waitFor('live native surface', (w) => w is OfflineHtmlSurface, slot);
  }

  try {
    const mainName = 'requirements/flow.md';
    const original =
        'Before\r\n\r\nAfter\r\n\r\n![[../prototype/missing.html]]\r\n';
    const marker = '![[../prototype/seat.html]]';
    const other = '![[../prototype/mobile/seat.html]]';
    const seat = '../prototype/seat.html';
    await write(mainName, '\ufeff$original');
    await write('requirements/idle.md', 'Other document\n');
    const designEntry = '../pinned-design/选座.html';
    final hasDesignSample = await File('$path/pinned-design/选座.html').exists();
    if (hasDesignSample) {
      await write(
        'requirements/design.md',
        'Pinned design sample\n\n![[$designEntry]]\n',
      );
    }

    await write(
      'prototype/mobile/seat.html',
      '<!doctype html><p>Other seat</p>',
    );
    await write(
      'prototype/local.css',
      'body{font:16px sans-serif;background:#fff9fc}'
          '.sample{background:#dc297b;color:#222;padding:12px}'
          '.author-gray{filter:grayscale(1)}',
    );
    // No network in these fixtures. The local renderer emits missing-image
    // status markers so the native path can be observed without adding a
    // production script bridge.
    await write('prototype/seat.js', r"""
const seat=document.getElementById('seat'), output=document.getElementById('count');
let count=2;
function mark(name) {
  if (document.querySelector('[data-run="'+name+'"]')) return;
  const i=new Image(); i.dataset.run=name; i.src='./'+name+'.png'; document.body.append(i);
}
seat.onclick=()=>{ count++; output.textContent=count; mark('joint-count-'+count); };
const a=document.getElementById('color'), b=document.getElementById('gray');
if(getComputedStyle(a).backgroundColor==='rgb(220, 41, 123)' &&
   getComputedStyle(b).filter==='grayscale(1)') mark('joint-author-css');
// Fixture-only DOM input; no OS mouse event is sent to the browser.
const token=Math.random().toString(16).slice(2,10);
let tick=0;
setTimeout(()=>seat.click(),700);
const timer=setInterval(()=>{
  mark('joint-state-'+token+'-'+(++tick)+'-'+count);
  if(tick>=14) clearInterval(timer);
},1200);
""");
    await write(
      'prototype/seat.html',
      '<!doctype html><meta charset=utf-8>'
          '<meta name=viewport content="width=device-width,initial-scale=1">'
          '<link rel=stylesheet href=local.css><main style="width:800px">'
          '<p id=color class=sample>Author pink</p><p id=gray class="sample author-gray">Author gray</p>'
          '<button id=seat>Add seat</button><output id=count>2</output></main><script src=seat.js></script>',
    );
    // Keep accessibility active for the entire editor and preview flow,
    // even when no screen reader is attached to the test machine.
    WidgetsFlutterBinding.ensureInitialized().ensureSemantics();
    await app.main(const []);
    await sizeOwnTestWindow(1220);
    final home =
        (await waitFor('official Home', (w) => w is app.Home)).widget
            as app.Home;
    // Root creation through the same import/new-document flow as the UI.
    await visibleIcon({'Import document', '导入文档'});
    tap(await text({'New document', '新建文档'}));
    final rootChoice = await text({'Workspace root', '工作区根目录'});
    final option = rootChoice
        .findAncestorWidgetOfExactType<SimpleDialogOption>();
    check(option?.onPressed != null, 'root folder choice is unavailable');
    option!.onPressed!();
    final dialog = await waitFor('file name dialog', (w) => w is FieldsDialog);
    await fill(dialog, 'joint-empty.md');
    await act({'Confirm', '确认'}, dialog);
    final empty = await open('joint-empty.md');
    final emptyFile = File('$path/joint-empty.md');
    final c = empty.controller;
    await note('N8_NEW_EMPTY_MARKDOWN_FROM_FILE_TREE_ACTION');
    check(
      await emptyFile.length() == 0 && c.engine.source.isEmpty,
      'new Markdown was not empty',
    );
    pointer((await at(0)) + const Offset(2, 0), secondary: true);
    tap(await byKey('editor-menu-group-insert'));
    tap(await byKey('editor-menu-code'));
    final language = await waitFor(
      'code language field',
      (w) => w is EditableText,
    );
    await fill(language, 'dart');
    (language.widget as EditableText).onSubmitted?.call('dart');
    await settle();
    final code = c.engine.source;
    check(code.contains('dart'), 'fence insertion did not select Dart');
    final before = c.engine.revision;
    final surface =
        (await waitFor(
              'editor',
              (w) => w is live.FlarkEditorWidget,
            ) as StatefulElement).state
            as live.FlarkEditorWidgetState;
    surface.widget.focusNode!.requestFocus();
    await settle();
    focusKey(PhysicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowUp);
    await settle(80);
    check(
      c.input.fenceBoundaryBefore == true &&
          c.engine.source == code &&
          c.engine.revision == before,
      'move above fence changed source or lost boundary',
    );
    check(
      c.input.command(const live.InsertText('Before fence')),
      'input above fence rejected',
    );
    check(
      c.engine.source.startsWith('Before fence\n'),
      'text above fence misplaced',
    );
    check(
      c.input.command(const live.Undo()) && c.engine.source == code,
      'undo above fence failed',
    );
    final fence = c.engine.document.projection.rows.firstWhere(
      (row) => row.fenced,
    );
    c.input.command(live.PlaceCaret(fence.index, fence.text.length));
    await until(
      'quiet save before movement',
      () async =>
          (await emptyFile.readAsString()) == code && !c.source.session.dirty,
    );
    final beforeMove = c.source.session.revision;
    focusKey(PhysicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowDown);
    await settle(80);
    final lowerMovedWithoutWrite =
        c.engine.source == code &&
        c.source.session.revision == beforeMove &&
        await emptyFile.readAsString() == code;
    final lowerInput = c.input.command(const live.InsertText('After fence'));
    final lowerPassed =
        lowerInput && c.engine.source.trimRight().endsWith('After fence');
    await note(
      'Lower fence: movement preserved bytes/revision=$lowerMovedWithoutWrite, '
      'input landed after block=$lowerPassed',
    );
    if (lowerInput) {
      check(
        c.input.command(const live.Undo()) && c.engine.source == code,
        'undo below fence failed',
      );
    }
    await until(
      'first quiet disk save',
      () async =>
          (await emptyFile.readAsString()).contains('dart') &&
          !c.source.session.dirty,
    );
    await note(
      'N8_EMPTY_NEW_FENCE_BOTH_BOUNDARIES_MOVEMENT_NO_REVISION_AND_UNDO',
    );

    final e = await open(mainName);
    await note('N8_OPENED_EXISTING_BOM_CRLF_DOCUMENT');
    final ctl = e.controller;
    final disk = File('$path/$mainName');
    bool savedNotice() =>
        find((w) => w is Text && {'Saved', '已保存'}.contains(w.data)) != null;
    void add(String value) {
      ctl.input.command(live.SetSelection.caret(0));
      check(
        ctl.input.command(live.InsertText(value)),
        'insert $value was rejected',
      );
    }

    Future<void> diskMatches() async {
      await until(
        'exact BOM/CRLF on disk',
        () async =>
            !ctl.source.session.dirty &&
            base64Encode(await disk.readAsBytes()) ==
                base64Encode(utf8.encode('\ufeff${ctl.source.session.text}')),
      );
    }

    final settings = File('${evidence.path}/.fixture-managed/preferences.json');
    check(
      (jsonDecode(await settings.readAsString()) as Map)['autoSave'] == true,
      'auto-save is not enabled in the isolated editor',
    );
    for (final value in ['A ', 'B ']) {
      add(value);
      await diskMatches();
      check(
        !savedNotice(),
        'auto-save unexpectedly displayed a success notice',
      );
    }
    add('Manual ');
    focusKey(PhysicalKeyboardKey.keyS, LogicalKeyboardKey.keyS, ctrl: true);
    await waitFor(
      'manual save confirmation',
      (w) => w is Text && {'Saved', '已保存'}.contains(w.data),
    );
    await diskMatches();
    await note('N8_TWO_QUIET_AUTOSAVES_AND_MANUAL_CONFIRM_EXACT_BOM_CRLF');

    if (find((w) => w.key == const ValueKey('document:prototype/seat.js')) ==
        null) {
      await tree('directory:prototype', expand: true);
    }
    await tree('document:prototype/seat.js');
    final sourcePage = await waitFor(
      'JS source',
      (w) => w is WorkspaceResourcePage,
    );
    await byKey('project-resource-source-pane');
    await waitFor(
      'rendered JS syntax colors',
      (w) =>
          w is SelectableText &&
          (w.textSpan?.children?.any((part) => part.style?.color != null) ??
              false),
      sourcePage,
    );

    check(
      find((w) => w is OfflineHtmlSurface, sourcePage) == null,
      'source view started a page',
    );
    await act({'Find references', '查找引用'}, sourcePage);
    final use = await text({'prototype/seat.html'}, sourcePage);
    final row = use.findAncestorWidgetOfExactType<ListTile>();
    check(row?.onTap != null, 'referencing HTML row missing');
    row!.onTap!();
    await text({'Local dependencies', '本地依赖'}, sourcePage);
    await text({'prototype/local.css', 'local.css'}, sourcePage);
    check(
      find((w) => w is OfflineHtmlSurface, sourcePage) == null,
      'lookup started an HTML page',
    );
    await image('joint-source-reverse-lookup');
    Navigator.of(sourcePage).pop();
    await settle();
    await note(
      'N8_SOURCE_VIEW_SCRIPT_REVERSE_LOOKUP_DEPENDENCIES_NO_EXECUTION',
    );

    final editStart = ctl.source.session.text;
    final firstLineEnd = ctl.engine.source.indexOf('\n');
    ctl.input.command(live.SetSelection.caret(firstLineEnd));
    tap(await byKey('html-reference-insert'));
    await pick('prototype/seat.html', marker);
    await act({'Cancel', '取消'});
    check(ctl.source.session.text == editStart, 'picker cancel changed file');
    tap(await byKey('html-reference-insert'));
    await pick('prototype/seat.html', marker);
    tap(await byKey('html-reference-apply'));
    await settle();
    check(
      ctl.source.session.text.contains('\r\n$marker\r\n') &&
          ctl.source.session.text.indexOf(marker) <
              ctl.source.session.text.indexOf('After'),
      'picked marker not inserted after first block',
    );
    await jump(ctl.engine.source.indexOf(marker), 70);
    final slot = await block(seat);
    final runtime = await runPage(slot, verifyMore: true);
    Future<void> signal(String name) async {
      await waitFor(
        name,
        (w) => w is Text && (w.data?.contains('$name.png') ?? false),
        runtime,
      );
      await settle();
    }

    await signal('joint-author-css');
    await signal('joint-count-3');
    final statePattern = RegExp(r'joint-state-([0-9a-f]+)-(\d+)-(\d+)\.png');
    List<RegExpMatch> pageStates() =>
        matching((w) => w is Text)
            .map((e) => (e.widget as Text).data ?? '')
            .map(statePattern.firstMatch)
            .whereType<RegExpMatch>()
            .toList();
    await until(
      'running DOM heartbeat',
      () async => pageStates().any((m) => m.group(3) == '3'),
    );
    final token = pageStates().last.group(1);
    final native = PreviewWindow(ownWindow);
    final hwnd = native.visible;
    check(hwnd != 0, 'native preview not visible');
    home.onDark?.call(true);
    await settle();
    check(
      Theme.of(runtime).brightness == Brightness.dark && native.visible == hwnd,
      'dark mode lost the native page',
    );
    await image('joint-inline-dark');
    home.onDark?.call(false);
    await settle();
    check(native.visible == hwnd, 'light mode lost the native page');
    await image('joint-inline-author-css');
    await note('N8_INLINE_LOCAL_CSS_SCRIPT_AND_DOM_COUNT_3');
    await checkMore(slot, 'running');
    final popup = await waitFor(
      'HTML card more',
      (w) => w is PopupMenuButton<bool>,
      slot,
    );
    tap(popup);
    await text({'Remove reference', '移除引用'});
    await image('joint-more-running-open');
    esc();
    await settle();
    check(
      native.visible == hwnd && runtime.mounted,
      'canceling the card menu changed the running page',
    );
    final current = ctl.engine.source;
    final revision = ctl.engine.revision;
    await visibleIcon({'Expand preview', '展开预览'}, slot);
    await sizeOwnTestWindow(623);
    check(
      native.visible == hwnd && runtime.mounted,
      'resize changed expanded WebView2',
    );
    await image('joint-narrow-expanded');
    await act({'Back to document', '返回文档'});
    final lastTick = pageStates()
        .map((m) => int.parse(m.group(2)!))
        .fold(0, (a, b) => a > b ? a : b);
    await until(
      'same DOM and count emit again after return',
      () async => pageStates().any(
        (m) =>
            m.group(1) == token &&
            m.group(3) == '3' &&
            int.parse(m.group(2)!) > lastTick,
      ),
    );

    check(
      runtime.mounted &&
          native.visible == hwnd &&
          ctl.engine.source == current &&
          ctl.engine.revision == revision,
      'expanded return lost native/editor state',
    );
    await sizeOwnTestWindow(1220);
    await jump(ctl.engine.source.indexOf('After'), 340);
    pointer(await at(ctl.engine.source.indexOf('After') + 1), secondary: true);
    await byKey('editor-desktop-menu');
    await settle();
    check(
      runtime.mounted && native.visible == 0,
      'native surface drew above context menu',
    );
    esc();
    await settle();
    check(
      native.visible == hwnd && runtime.mounted,
      'menu return did not restore live window',
    );
    focusKey(PhysicalKeyboardKey.keyF, LogicalKeyboardKey.keyF, ctrl: true);
    await byKey('document-find-panel');
    esc();
    await settle();
    check(
      runtime.mounted && native.visible == hwnd,
      'find discarded native page',
    );
    await note(
      'N8_DUPLICATE_NAMES_CANCEL_RELATIVE_INSERT_AUTHOR_CSS_NATIVE_EXPAND_2_TO_3_AND_RETURN_MENU_FIND',
    );

    final afterWord = ctl.engine.source.indexOf('After') + 'After'.length;
    ctl.input.command(live.SetSelection.caret(afterWord));
    check(
      ctl.input.command(const live.InsertText(' reviewed')) &&
          ctl.engine.source.contains('After reviewed') &&
          runtime.mounted,
      'text edit after preview changed the wrong target or restarted HTML',
    );
    check(
      ctl.input.command(const live.Undo()) &&
          !ctl.engine.source.contains('After reviewed'),
      'undo of adjacent text failed',
    );
    check(
      ctl.input.command(const live.Redo()) &&
          ctl.engine.source.contains('After reviewed'),
      'redo of adjacent text failed',
    );
    await diskMatches();

    // Insert the same reference a second time but do not trust it. This
    // should create a separate pending occurrence without restarting the first.
    ctl.input.command(live.SetSelection.caret(ctl.engine.source.length));
    tap(await byKey('html-reference-insert'));
    await pick('prototype/seat.html', marker);
    tap(await byKey('html-reference-apply'));
    await settle();
    final slots = matching(
      (w) => w is InlineHtmlReference && w.reference == seat,
    );
    check(
      slots.length == 2 &&
          slots
                  .where((e) => find((w) => w is OfflineHtmlSurface, e) != null)
                  .length ==
              1 &&
          runtime.mounted,
      'duplicate did not keep independent trust',
    );
    check(ctl.input.command(const live.Undo()), 'duplicate undo failed');
    await settle();
    check(runtime.mounted, 'undo duplicate discarded existing page');

    final missing = await block('../prototype/missing.html');
    (missing.widget as InlineHtmlReference).onReplace!.call();
    final replacement = await byKey('html-reference-search');
    await fill(replacement, 'seat');
    tap(await byKey('html-reference-file:prototype/mobile/seat.html'));
    await text({other});
    tap(await byKey('html-reference-apply'));
    await settle();
    final changed = ctl.source.session.text;
    check(
      changed.contains(other) && runtime.mounted,
      'missing relink lost original runtime',
    );
    final otherBlock = await block('../prototype/mobile/seat.html');
    (otherBlock.widget as InlineHtmlReference).onRemove!.call();
    await settle();
    final removed = ctl.source.session.text;
    check(
      !removed.contains(other) && removed.contains(marker) && runtime.mounted,
      'wrong reference removed',
    );
    check(
      ctl.input.command(const live.Undo()) &&
          ctl.source.session.text == changed,
      'undo removal failed',
    );
    check(
      ctl.input.command(const live.Undo()) &&
          ctl.source.session.text.contains('missing.html'),
      'undo relink failed',
    );
    check(
      ctl.input.command(const live.Redo()) &&
          ctl.source.session.text == changed,
      'redo relink failed',
    );
    check(
      ctl.input.command(const live.Redo()) &&
          ctl.source.session.text == removed,
      'redo removal failed',
    );
    await diskMatches();
    await open('requirements/idle.md');
    check(
      !runtime.mounted && native.visible == 0,
      'leaving document did not release preview',
    );
    // Rebuild the official app and stores, not merely the cached tab.
    runApp(const SizedBox.shrink());
    await settle();
    await app.main(const []);
    final reopened = await open(mainName);
    check(
      reopened.controller.source.session.text == removed &&
          base64Encode(await disk.readAsBytes()) ==
              base64Encode(utf8.encode('\ufeff$removed')),
      'reopen changed BOM, CRLF, or content',
    );
    final pending = await block(seat);
    check(
      find((w) => w is OfflineHtmlSurface, pending) == null &&
          find(
                (w) =>
                    w is Text &&
                    {'Review local dependencies', '核对本地依赖'}.contains(w.data),
                pending,
              ) !=
              null,
      'reopen did not require re-confirmation',
    );
    await note(
      'N8_DUPLICATE_INDEPENDENCE_RELINK_REMOVE_UNDO_REDO_RELEASE_REOPEN_EXACT_AND_NEW_CONFIRM',
    );
    await image('joint-reopened-awaiting-confirmation');
    if (hasDesignSample) {
      await open('requirements/design.md');
      final officialSample = await block(designEntry);
      final officialRuntime = await runPage(officialSample);
      check(
        officialRuntime.mounted && native.visible != 0,
        'pinned design sample did not create a visible WebView2',
      );
      await note(
        'N8_PINNED_DESIGN_SEAT_AND_LOCAL_RESOURCES_USE_OFFICIAL_ENTRY',
      );
    }
    check(
      lowerPassed && lowerMovedWithoutWrite,
      'below-fence input did not land in Markdown after the fence',
    );
    await note('PASS WINDOWS JOINT EDITOR FLOW');
    // Report before requesting closure; the parent records the process exit
    // separately, so an existing teardown failure does not erase evidence.
    final user = DynamicLibrary.open('user32.dll');
    final post = user
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, IntPtr, IntPtr),
          int Function(int, int, int, int)
        >('PostMessageW');
    check(
      post(ownWindow, 0x10, 0, 0) != 0,
      'could not request test window close',
    );
    await settle(6000);
    await note('CLOSE DID NOT TERMINATE WITHIN 6S');
    exit(2);
  } catch (e, st) {
    await note('FAIL $e\n$st');
    exit(1);
  }
}
