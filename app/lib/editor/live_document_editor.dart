import 'dart:async';
import 'dart:math' as math;

import 'package:flark/code.dart' show codeAutoLanguage, codeInfoLanguage;
import 'package:flark_flutter/code.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import '../files/workspace_references.dart';
import '../l10n/html_preview_strings.dart';
import '../l10n/strings.dart';
import '../ui/prototype_widgets.dart';
import 'inline_html_flow.dart';
import 'insert_block.dart';
import 'link_controls.dart';
import 'live_document_controller.dart';
import 'mermaid_preview.dart';
import 'table_edit.dart';

part 'editor_context_menu.dart';

enum _MenuAction {
  rowAbove(tableAction: TableAction.rowAbove),
  rowBelow(tableAction: TableAction.rowBelow),
  columnLeft(tableAction: TableAction.columnLeft),
  columnRight(tableAction: TableAction.columnRight),
  deleteRow(tableAction: TableAction.deleteRow),
  deleteColumn(tableAction: TableAction.deleteColumn),
  table,
  code,
  codeLanguage,
  previewHtml,
  quote,
  cut,
  copy,
  paste,
  selectAll,
  bold(style: live.Style.strong),
  italic(style: live.Style.emphasis),
  strike(style: live.Style.strikethrough),
  inlineCode(style: live.Style.code),
  link,
  paragraph(level: 0),
  heading1(level: 1),
  heading2(level: 2),
  heading3(level: 3),
  bullets,
  referenceHtml;

  const _MenuAction({this.tableAction, this.style, this.level});
  final TableAction? tableAction;
  final int? style, level;
}

class LiveDocumentEditor extends StatefulWidget {
  const LiveDocumentEditor({
    super.key,
    required this.controller,
    this.onPreviewHtml,
    this.surfaceKey,
    this.onOpenLink,
    this.searchHighlights,
    this.coveredByWorkspaceOverlay = false,
    this.workspaceReferences,
    this.documentPath,
    this.currentDocument,
    this.onHtmlReferenceEdit,
    this.onInsertHtmlReference,
    this.previewReturnFocus,
  });
  final LiveDocumentController controller;
  final WorkspaceReferences? workspaceReferences;
  final String? documentPath;
  final bool Function()? currentDocument;
  final InlineHtmlEdit? onHtmlReferenceEdit;
  final Future<bool> Function()? onInsertHtmlReference;
  final GlobalKey<live.FlarkEditorWidgetState>? surfaceKey;
  final ValueChanged<String>? onOpenLink;
  final ValueListenable<live.FlarkSearchHighlights>? searchHighlights;
  final bool coveredByWorkspaceOverlay;

  /// Resolves a workspace overlay under the preview at the moment it closes.
  final FocusNode? Function()? previewReturnFocus;

  /// Opens a read-only preview of the current fence body. Completes on close.
  final Future<void> Function(String html)? onPreviewHtml;
  @override
  State<LiveDocumentEditor> createState() => _LiveDocumentEditorState();
}

class _LiveDocumentEditorState extends State<LiveDocumentEditor> {
  final focus = FocusNode();
  final _localSurface = GlobalKey<live.FlarkEditorWidgetState>();
  GlobalKey<live.FlarkEditorWidgetState> get _surface =>
      widget.surfaceKey ?? _localSurface;

  @override
  void initState() {
    super.initState();
    _bindViewport();
  }

  void _bindViewport() {
    final controller = widget.controller;
    controller.readViewport = () => _surface.currentState?.viewportAnchor;
    controller.returnEditorFocus = _restoreEditorFocus;
    final anchor = controller.pendingViewport;
    if (anchor == null) return;
    controller.pendingViewport = null;
    if (anchor.focused) focus.requestFocus();
    final snapshot = controller.engine.snapshot;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.controller != controller ||
          !identical(controller.engine.snapshot, snapshot)) {
        return;
      }
      _surface.currentState?.revealSource(
        anchor.offset,
        viewportY: anchor.y,
        restoringFocus: anchor.focused,
      );
    });
  }

  void _restoreEditorFocus({({int offset, double y, bool focused})? anchor}) {
    final surface = _surface.currentState;
    final viewport = anchor ?? surface?.viewportAnchor;
    if (viewport != null) {
      surface?.revealSource(
        viewport.offset,
        viewportY: viewport.y,
        restoringFocus: true,
      );
    }
    focus.requestFocus();
  }

  VoidCallback _capturePreviewReturnFocus() {
    final previous = FocusManager.instance.primaryFocus;
    final wasEditing = previous == focus;
    final anchor = wasEditing ? _surface.currentState?.viewportAnchor : null;
    return () {
      final overlay = widget.previewReturnFocus?.call();
      if (overlay != null) {
        overlay.requestFocus();
      } else if (wasEditing) {
        _restoreEditorFocus(anchor: anchor);
      } else if (previous?.context != null) {
        previous!.requestFocus();
      }
    };
  }

  void _unbindViewport(LiveDocumentController controller) {
    controller.readViewport = null;
    controller.returnEditorFocus = null;
    controller.editingFenceLanguage = false;
  }

  bool _menuShowing = false;
  final _languagePopup = OverlayPortalController();
  Rect? _languageAnchor;
  int? _dismissedRevision;
  int? _languageRevision;

  void _dismissLanguages() {
    _dismissedRevision = widget.controller.engine.revision;
    _hideLanguages();
  }

  void _hideLanguages() {
    if (_languagePopup.isShowing) setState(_languagePopup.hide);
  }

  MermaidPreview? _mermaid;

  MermaidPreview get _diagramPreview {
    if (_mermaid?.strings.zh != s.zh) _mermaid = MermaidPreview(s);
    return _mermaid!;
  }

  List<({String name, String label})> _languages(String prefix) {
    final delegate = widget.controller.engine.codeEditing;
    if (delegate is! FlarkCodeMirror) return const [];
    final query = prefix.toLowerCase();
    return [
          for (final language in delegate.languages)
            (name: language.name, label: language.label),
          (name: 'mermaid', label: 'Mermaid'),
        ]
        .where(
          (l) =>
              l.name.startsWith(query) ||
              l.label.toLowerCase().startsWith(query),
        )
        .toList();
  }

  void _updateLanguages(Rect? caret) {
    final prefix = widget.controller.input.languagePrefix;
    final revision = widget.controller.engine.revision;
    if (caret == null ||
        !focus.hasFocus ||
        prefix == null ||
        _dismissedRevision == revision ||
        _languages(prefix).isEmpty) {
      _hideLanguages();
      return;
    }
    if (!_languagePopup.isShowing ||
        _languageRevision != revision ||
        _languageAnchor != caret) {
      setState(() {
        _languageAnchor = caret;
        _languageRevision = revision;
      });
      _languagePopup.show();
    }
  }

  Widget _buildLanguages(BuildContext context) {
    final controller = widget.controller;
    final prefix = controller.input.languagePrefix;
    final anchor = _languageAnchor;
    final revision = _languageRevision;
    if (prefix == null || anchor == null || revision == null) {
      return const SizedBox.shrink();
    }
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final media = MediaQuery.of(context);
    final languages = _languages(prefix);
    final labelStyle = panelTheme(context).textTheme.bodyMedium;
    return CustomSingleChildLayout(
      delegate: live.LinkPopoverLayout(
        () => Rect.fromPoints(
          overlay.globalToLocal(anchor.topLeft),
          overlay.globalToLocal(anchor.bottomRight),
        ),
        Rect.fromLTRB(
          0,
          media.padding.top,
          overlay.size.width,
          overlay.size.height - media.viewInsets.bottom - media.padding.bottom,
        ),
      ),
      child: TapRegion(
        onTapOutside: (_) => _dismissLanguages(),
        child: Material(
          color: Colors.white,
          elevation: 6,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 216,
            height: (languages.length * 40.0 + 40).clamp(80.0, 280.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Text(s.get('fenceLanguage'), style: labelStyle),
                ),
                Expanded(
                  child: ListView.builder(
                    primary: false,
                    padding: EdgeInsets.zero,
                    itemExtent: 40,
                    itemCount: languages.length,
                    itemBuilder: (context, i) {
                      final language = languages[i];
                      return InkWell(
                        onTap: () {
                          if (!identical(controller, widget.controller)) return;
                          _dismissLanguages();
                          controller.input.chooseLanguage(
                            language.name,
                            expectedRevision: revision,
                          );
                          focus.requestFocus();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(language.label, style: labelStyle),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant LiveDocumentEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _unbindViewport(oldWidget.controller);
      _bindViewport();
      _dismissedRevision = null;
      _languageAnchor = null;
      _languageRevision = null;
      _editing = null;
      _headerBounds = null;
      _linkPopoverVisible = false;
      if (_languagePopup.isShowing || _headerPopup.isShowing) {
        final controller = widget.controller;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || widget.controller != controller) return;
          // OverlayPortal cannot hide during build, and a freshly opened
          // popup for the new document must remain visible.
          if (_languageAnchor == null && _languagePopup.isShowing) {
            _languagePopup.hide();
          }
          if (_editing == null && _headerPopup.isShowing) _headerPopup.hide();
        });
      }
    }
  }

  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  @override
  void dispose() {
    _unbindViewport(widget.controller);
    _headerText.dispose();
    _headerFocus.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> menu(Offset point, [live.ProjectedRow? row]) async {
    if (_menuShowing) return;
    final controller = widget.controller;
    controller.input.finishComposition();
    final engine = controller.engine;
    final revision = engine.revision;
    final selection = engine.selection;
    final wasFocused = focus.hasPrimaryFocus;
    final preview = widget.onPreviewHtml;
    final insertHtml = widget.onInsertHtmlReference;
    final document = engine.sourceMode ? null : engine.document;
    final info = row == null ? null : document?.codeInfo(row);
    final canPreview =
        preview != null &&
        info != null &&
        codeInfoLanguage(info).toLowerCase() == 'html';
    final focusedRow = document?.rowAt(selection.extent);
    final model = document?.model;
    final line = focusedRow?.firstLine ?? 0;
    final lineStart = model?.lineStartUtf16(line) ?? 0;
    final lineEnd = document?.projection.lineContentEnd(line) ?? 0;
    final source = engine.source;
    final singleParagraph =
        focusedRow != null &&
        focusedRow.kind == live.RowKind.paragraph &&
        focusedRow.lineCount == 1 &&
        focusedRow.text.trim().isNotEmpty &&
        selection.start >= lineStart &&
        selection.end <= lineEnd;
    final shells = focusedRow?.shells;
    final plain =
        singleParagraph &&
        shells!.isEmpty &&
        !source.substring(lineStart, lineEnd).trimLeft().startsWith('![[');
    final inList =
        shells?.any((shell) => shell.kind == live.ShellKind.list) ?? false;
    // The projected text row can cover only the first line of a list item.
    // Check the whole item before removing its marker, including any children.
    final bullet =
        singleParagraph &&
            shells!.length == 2 &&
            shells.first.kind == live.ShellKind.list &&
            !shells.first.ordered &&
            shells.last.kind == live.ShellKind.item &&
            !shells.last.task &&
            model!.blockEnd(shells.last.block) <= lineEnd + 1
        ? RegExp(r'[-+*] +').matchAsPrefix(source, lineStart)?.group(0)
        : null;
    final canChangeLanguage =
        row?.fenced == true &&
        engine.canSetCodeLanguage() &&
        document?.caretRow.index == row!.index;
    void changeBullet() {
      final String text;
      final int end, shift;
      if (bullet == null) {
        text = '- ';
        end = lineStart;
        shift = 2;
      } else {
        bool isNonempty(int index) =>
            index >= 0 &&
            model!.lineStartUtf16(index) < source.length &&
            source
                .substring(
                  model.lineStartUtf16(index),
                  document!.projection.lineContentEnd(index),
                )
                .trim()
                .isNotEmpty;
        final before = isNonempty(line - 1) ? '\n' : '';
        final after = lineEnd < source.length && isNonempty(line + 1)
            ? '\n'
            : '';
        text =
            before +
            source.substring(lineStart + bullet.length, lineEnd) +
            after;
        end = lineEnd;
        shift = before.length - bullet.length;
      }
      int moved(int offset) => math.max(lineStart, offset + shift);
      controller.input.sourceMode(true);
      try {
        if (controller.input.command(
          live.ReplaceRange(lineStart, end, text),
          expectedRevision: engine.revision,
        )) {
          controller.input.command(
            live.SetSelection(moved(selection.base), moved(selection.extent)),
          );
        }
      } finally {
        controller.input.sourceMode(false);
      }
    }

    final mobile = Theme.of(context).platform == TargetPlatform.android;
    final theme = panelTheme(context);
    final nav = Navigator.of(context);
    final overlay = nav.overlay!.context.findRenderObject()! as RenderBox;
    final position = overlay.globalToLocal(point);
    final labels = s;
    final readingAnchor = mobile ? _surface.currentState?.viewportAnchor : null;
    final clipboard = Clipboard.hasStrings();
    setState(() => _menuShowing = true);
    bool sameDocument() =>
        mounted &&
        identical(widget.controller, controller) &&
        (widget.currentDocument?.call() ?? true);
    bool sameTarget() =>
        sameDocument() &&
        engine.revision == revision &&
        engine.selection == selection;
    Widget content() => Theme(
      data: theme,
      child: _EditorMenu(
        strings: labels,
        anchor: position,
        mobile: mobile,
        hasSelection: !selection.isCollapsed,
        sourceMode: document == null,
        onTouchMenuTop: (top) {
          if (sameTarget()) {
            _surface.currentState?.revealSourceAbove(
              selection.extent,
              top - 12,
            );
          }
        },
        table: row?.kind == live.RowKind.tableCell,
        fence: row?.fenced == true,
        canPreview: canPreview,
        clipboard: clipboard,
        enabled: (action) => switch (action) {
          _MenuAction.cut || _MenuAction.copy => !selection.isCollapsed,
          _MenuAction.link => !selection.isCollapsed && engine.canSetResource(),
          _MenuAction.bullets => plain,
          _MenuAction.paragraph
              when inList && (focusedRow?.headingLevel ?? 0) == 0 =>
            bullet != null,
          _MenuAction.codeLanguage => canChangeLanguage,
          _MenuAction.referenceHtml => insertHtml != null,
          _ when action.style != null =>
            !selection.isCollapsed &&
                engine.styleState(action.style!).canToggle,
          _ when action.level != null => engine.canSetHeading(),
          _ => true,
        },
        active: (action) => switch (action) {
          _ when action.style != null => engine.styleState(action.style!).isOn,
          _MenuAction.bullets => bullet != null,
          _ when action.level != null =>
            bullet == null &&
                engine.canSetHeading() &&
                focusedRow?.headingLevel == action.level,
          _MenuAction.link =>
            document?.resourceAt(selection, image: false) != null,
          _ => false,
        },
      ),
    );
    try {
      final action = mobile
          ? await showModalBottomSheet<_MenuAction>(
              context: context,
              backgroundColor: Colors.white,
              barrierColor: Theme.of(context).colorScheme.scrim
                  .withValues(alpha: .26),
              showDragHandle: true,
              isScrollControlled: true,
              useSafeArea: true,
              constraints: BoxConstraints(
                maxWidth: 640,
                maxHeight: MediaQuery.sizeOf(context).height * .80,
              ),
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              ),
              builder: (_) => content(),
            )
          : await nav.push(
              RawDialogRoute<_MenuAction>(
                barrierDismissible: true,
                barrierLabel: MaterialLocalizations.of(context)
                    .modalBarrierDismissLabel,
                barrierColor: Colors.transparent,
                transitionDuration: Duration.zero,
                pageBuilder: (_, _, _) => content(),
              ),
            );
      if (action == null) {
        if (sameTarget()) {
          if (wasFocused) {
            _restoreEditorFocus(anchor: readingAnchor);
          } else if (readingAnchor != null) {
            _surface.currentState?.revealSource(
              readingAnchor.offset,
              viewportY: readingAnchor.y,
            );
          }
        }
        return;
      }
      if (!sameDocument() || engine.selection != selection) return;
      if (engine.revision != revision) {
        throw const AppError(AppErrorCode.editorChanged);
      }
      switch (action) {
        case _MenuAction.bold:
        case _MenuAction.italic:
        case _MenuAction.strike:
        case _MenuAction.inlineCode:
          controller.input.command(
            live.ToggleStyle(action.style!),
            expectedRevision: revision,
          );
        case _MenuAction.link:
          await _surface.currentState?.editSelectionLink();
        case _MenuAction.paragraph when bullet != null:
          changeBullet();
        case _MenuAction.paragraph:
        case _MenuAction.heading1:
        case _MenuAction.heading2:
        case _MenuAction.heading3:
          controller.input.command(
            live.SetHeadingLevel(action.level!),
            expectedRevision: revision,
          );
        case _MenuAction.bullets:
          if (plain) changeBullet();
        case _MenuAction.referenceHtml:
          await insertHtml?.call();
        case _MenuAction.previewHtml:
          // Flark projects only the body, removing fences and container syntax.
          await preview!(row!.text);
        case _MenuAction.codeLanguage:
          _startLanguage(row!);
          return;
        case _MenuAction.rowAbove:
        case _MenuAction.rowBelow:
        case _MenuAction.columnLeft:
        case _MenuAction.columnRight:
        case _MenuAction.deleteRow:
        case _MenuAction.deleteColumn:
          editTableCell(
            controller,
            row!,
            action.tableAction!,
            expectedRevision: revision,
          );
        case _MenuAction.table:
        case _MenuAction.code:
        case _MenuAction.quote:
          insertEditorBlock(
            controller,
            switch (action) {
              _MenuAction.table => EditorInsertKind.table,
              _MenuAction.code => EditorInsertKind.code,
              _ => EditorInsertKind.quote,
            },
            expectedRevision: revision,
            firstColumn: s.get('firstColumn'),
            secondColumn: s.get('secondColumn'),
          );
          if (action == _MenuAction.code && !controller.engine.sourceMode) {
            focus.requestFocus();
            _startLanguage(controller.engine.document.caretRow);
            return;
          }
        case _MenuAction.copy:
        case _MenuAction.cut:
          if (controller.engine.selection != selection) return;
          final text = action == _MenuAction.copy
              ? controller.copySelectionText()
              : controller.input.selectedText;
          await Clipboard.setData(ClipboardData(text: text));
          if (action == _MenuAction.cut && sameTarget()) {
            controller.input.command(
              const live.DeleteBackward(),
              expectedRevision: revision,
            );
          }
        case _MenuAction.paste:
          final data = await Clipboard.getData(Clipboard.kTextPlain);
          if (sameTarget() && data?.text != null) {
            controller.input.command(
              live.Paste(data!.text!),
              expectedRevision: revision,
            );
          }
        case _MenuAction.selectAll:
          controller.input.command(
            const live.SelectAll(),
            expectedRevision: revision,
          );
      }
      if (mounted && identical(widget.controller, controller)) {
        focus.requestFocus();
      }
    } on AppError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(s.error(error.code))));
      }
    } finally {
      if (mounted) setState(() => _menuShowing = false);
    }
  }

  bool _linkPopoverVisible = false;

  void _linkPopoverChanged(bool visible) {
    if (mounted && _linkPopoverVisible != visible) {
      setState(() => _linkPopoverVisible = visible);
    }
  }

  final _headerPopup = OverlayPortalController();
  final _headerText = TextEditingController();
  final _headerFocus = FocusNode(debugLabel: 'Code block language');
  ({int row, int revision})? _editing;
  Rect? _headerBounds;
  String _filter = '';
  static final _languageName = RegExp(r'^[a-zA-Z0-9_+.#-]{1,40}$');

  void _startLanguage(live.ProjectedRow row) {
    if (!row.fenced) return;
    widget.controller.editingFenceLanguage = true;
    final engine = widget.controller.engine;
    final language = codeInfoLanguage(engine.document.codeInfo(row)!);
    _hideLanguages();
    _headerText.value = TextEditingValue(
      text: language,
      selection: TextSelection(baseOffset: 0, extentOffset: language.length),
    );
    setState(() {
      _editing = (row: row.index, revision: engine.revision);
      _headerBounds = null;
      _filter = '';
    });
  }

  void _closeHeader({bool focusBody = false}) {
    widget.controller.editingFenceLanguage = false;
    _headerPopup.hide();
    setState(() {
      _editing = null;
      _headerBounds = null;
    });
    if (focusBody) focus.requestFocus();
  }

  void _updateHeader(Rect? bounds) {
    final target = _editing;
    if (target == null) return;
    final engine = widget.controller.engine;
    if (bounds == null ||
        engine.revision != target.revision ||
        !engine.canSetCodeLanguage() ||
        engine.document.caretRow.index != target.row) {
      _closeHeader();
      return;
    }
    if (_headerBounds != bounds) setState(() => _headerBounds = bounds);
    if (!_headerPopup.isShowing) {
      setState(_headerPopup.show);
      _headerFocus.requestFocus();
    }
  }

  void _submitLanguage(String value, {bool focusBody = true}) {
    final target = _editing;
    if (target == null) return;
    final controller = widget.controller;
    final engine = controller.engine;
    final language = value.trim();
    if (language.isNotEmpty && !_languageName.hasMatch(language)) return;
    if (engine.revision == target.revision &&
        engine.canSetCodeLanguage() &&
        engine.document.caretRow.index == target.row) {
      final info = engine.document.codeInfo(engine.document.caretRow)!;
      final old = codeInfoLanguage(info);
      final alreadyAuto =
          language.isEmpty && old == codeAutoLanguage && info != old;
      if (language != old &&
          !alreadyAuto &&
          !controller.input.command(
            live.SetCodeLanguage(language),
            expectedRevision: target.revision,
          )) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.error(AppErrorCode.editorInsertFailed))),
        );
      }
    }
    _closeHeader(focusBody: focusBody);
  }

  Widget _buildHeader(BuildContext context) {
    final bounds = _headerBounds;
    if (bounds == null) return const SizedBox.shrink();
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = Rect.fromPoints(
      overlay.globalToLocal(bounds.topLeft),
      overlay.globalToLocal(bounds.bottomRight),
    );
    final valid = _filter.isEmpty || _languageName.hasMatch(_filter);
    final languages = _languages(_filter);
    final media = MediaQuery.of(context);
    final viewport = Rect.fromLTRB(
      0,
      media.padding.top,
      overlay.size.width,
      overlay.size.height - media.viewInsets.bottom - media.padding.bottom,
    );
    final field = Rect.fromLTWH(
      anchor.left,
      anchor.top,
      math.min(240, anchor.width),
      anchor.height,
    );
    return Stack(
      children: [
        Positioned.fromRect(
          rect: field,
          child: TapRegion(
            groupId: _headerPopup,
            onTapOutside: (_) {
              if (valid) {
                _submitLanguage(_headerText.text, focusBody: false);
              } else {
                _closeHeader();
              }
            },
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      _closeHeader(focusBody: true),
                },
                child: TextField(
                  controller: _headerText,
                  focusNode: _headerFocus,
                  style: Theme.of(context).textTheme.bodySmall,
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    hintText: s.get('languageName'),
                  ),
                  onChanged: (text) => setState(() => _filter = text.trim()),
                  onEditingComplete: () {},
                  onSubmitted: _submitLanguage,
                ),
              ),
            ),
          ),
        ),
        if (languages.isNotEmpty || !valid)
          CustomSingleChildLayout(
            delegate: live.LinkPopoverLayout(() => field, viewport),
            child: TapRegion(
              groupId: _headerPopup,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(6),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: field.width,
                  height: valid ? math.min(200.0, languages.length * 40.0) : 64,
                  child: valid
                      ? ListView.builder(
                          primary: false,
                          padding: EdgeInsets.zero,
                          itemExtent: 40,
                          itemCount: languages.length,
                          itemBuilder: (context, i) {
                            final language = languages[i];
                            return InkWell(
                              onTap: () => _submitLanguage(language.name),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(language.label),
                                ),
                              ),
                            );
                          },
                        )
                      : Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(s.get('invalidLanguageName')),
                        ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  // Each portal needs its own traversal parent. If the two anchors merge
  // into one semantics node, only one popup can be reached from the root.
  Widget _languagePortal({
    required OverlayPortalController controller,
    required WidgetBuilder overlayChildBuilder,
    required Widget child,
  }) => Semantics(
    container: true,
    child: OverlayPortal(
      controller: controller,
      overlayChildBuilder: overlayChildBuilder,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller.input,
    builder: (context, child) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.controller.engine.sourceMode)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              s.get('liveUnavailable'),
              key: const ValueKey('editor-fallback-notice'),
            ),
          ),
        Expanded(child: child!),
      ],
    ),
    child: _languagePortal(
      controller: _headerPopup,
      overlayChildBuilder: _buildHeader,
      child: _languagePortal(
        controller: _languagePopup,
        overlayChildBuilder: _buildLanguages,
        child: CallbackShortcuts(
          bindings: {
            if (_languagePopup.isShowing)
              const SingleActivator(LogicalKeyboardKey.escape):
                  _dismissLanguages,
          },
          child: InlineHtmlFlow(
            controller: widget.controller,
            editorKey: _surface,
            document: widget.documentPath,
            references: widget.workspaceReferences,
            current: widget.currentDocument,
            captureReturnFocus: _capturePreviewReturnFocus,
            onReferenceEdit: widget.onHtmlReferenceEdit,
            covered:
                widget.coveredByWorkspaceOverlay ||
                (Theme.of(context).platform == TargetPlatform.windows &&
                    (_menuShowing ||
                        _linkPopoverVisible ||
                        _editing != null ||
                        (_languageAnchor != null && _languagePopup.isShowing))),
            editor:
                (
                  projection,
                  insets,
                  inlineBlocks,
                  hiddenSources,
                  hostPaint,
                ) => live.FlarkEditorWidget(
                  hostedProjection: projection,
                  blockInsets: insets,
                  inlineBlocks: inlineBlocks,
                  hiddenBlockSources: hiddenSources,
                  onHostBlockPaint: hostPaint,
                  key: _surface,
                  scrollBottomPadding:
                      _menuShowing &&
                          Theme.of(context).platform == TargetPlatform.android
                      ? MediaQuery.sizeOf(context).height * .80
                      : 0,
                  searchHighlights: widget.searchHighlights,
                  searchHighlightColor: context.documentFindMatch,
                  activeSearchHighlightColor: context.documentFindCurrent,
                  readingPosition: widget.controller.readingPosition,
                  preserveReadingViewport:
                      Theme.of(context).platform == TargetPlatform.windows,
                  onReadingViewportChanged:
                      Theme.of(context).platform == TargetPlatform.windows
                      ? widget.controller.updateReadingHeading
                      : null,
                  onLinkPopoverVisibilityChanged: _linkPopoverChanged,
                  linkPopoverBuilder: (_, actions) => LinkMenu(
                    actions: actions,
                    strings: s,
                    open: widget.onOpenLink,
                  ),
                  presentResourceEditor: (_, session) => showPanelDialog<void>(
                    context: context,
                    builder: (_) => LinkDialog(
                      session: session,
                      strings: s,
                      open: widget.onOpenLink,
                    ),
                  ),
                  fencePreviewBuilder: _diagramPreview.build,
                  onOpenFencePreview: (preview) => Navigator.of(context)
                      .push<void>(
                        MaterialPageRoute(
                          builder: (_) => MermaidViewer(preview: preview),
                        ),
                      ),
                  onCaretBoundsChanged: _updateLanguages,
                  controller: widget.controller.input,
                  copySelectionText: widget.controller.copySelectionText,
                  focusNode: focus,
                  onContextMenuRequested: menu,
                  onTableCellContextMenuRequested: menu,
                  onCodeBlockContextMenuRequested: menu,
                  onCodeLanguagePressed: _startLanguage,
                  emptyCodeLanguageLabel: s.get('languageName'),
                  editingCodeRow: _editing?.row,
                  onCodeLanguageBoundsChanged: _updateHeader,
                  showSourceModeNotice: false,
                  sourcePageLabel: s.sourcePage,
                  previousSourcePageLabel: s.get('previousSourcePage'),
                  nextSourcePageLabel: s.get('nextSourcePage'),
                  showToolbar: false,
                  showImagePreviews: false,
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.65,
                    color: context.foreground,
                  ),
                  theme: live.FlarkThemeData(
                    inlineCodeDecoration: BoxDecoration(
                      color: context.panelColor,
                      border: Border.all(
                        color: Theme.of(context).brightness == Brightness.dark
                            ? context.secondaryText
                            : Colors.black,
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    styles: {
                      // Override Flark's bundled code font with the host's body font.
                      live.FlarkTextRole.codeBlock: TextStyle(
                        fontFamily:
                            Theme.of(context).textTheme.bodyLarge?.fontFamily ??
                            '',
                      ),
                      live.FlarkTextRole.inlineCode: TextStyle(
                        fontFamily:
                            Theme.of(context).textTheme.bodyLarge?.fontFamily ??
                            '',
                      ),
                    },
                    colors: Theme.of(context).brightness == Brightness.dark
                        ? const {}
                        : {
                            live.FlarkColorRole.canvas: Colors.white,
                            live.FlarkColorRole.codeBackground: const Color(
                              0xfff5f5f5,
                            ),
                            live.FlarkColorRole.caret: Colors.black,
                            live.FlarkColorRole.tableBorder: const Color(
                              0xffdddddd,
                            ),
                            live.FlarkColorRole.tableHeaderBackground:
                                const Color(0xfff5f5f5),
                            live.FlarkColorRole.quoteBackground: const Color(
                              0xfff8f8f8,
                            ),
                            live.FlarkColorRole.quoteRail: const Color(
                              0xffdddddd,
                            ),
                            live.FlarkColorRole.selection: const Color(
                              0x33171717,
                            ),
                          },
                  ),
                ),
          ),
        ),
      ),
    ),
  );
}
