import 'package:flark/code.dart' show codeAutoLanguage, codeInfoLanguage;
import 'package:flark_flutter/code.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import 'insert_block.dart';
import 'live_document_controller.dart';
import 'table_edit.dart';

enum _MenuAction {
  rowAbove(TableAction.rowAbove),
  rowBelow(TableAction.rowBelow),
  columnLeft(TableAction.columnLeft),
  columnRight(TableAction.columnRight),
  deleteRow(TableAction.deleteRow),
  deleteColumn(TableAction.deleteColumn),
  table,
  code,
  codeLanguage,
  quote,
  cut,
  copy,
  paste,
  selectAll;

  const _MenuAction([this.tableAction]);
  final TableAction? tableAction;
}

class LiveDocumentEditor extends StatefulWidget {
  const LiveDocumentEditor({super.key, required this.controller});
  final LiveDocumentController controller;
  @override
  State<LiveDocumentEditor> createState() => _LiveDocumentEditorState();
}

class _LiveDocumentEditorState extends State<LiveDocumentEditor> {
  final focus = FocusNode();
  bool showing = false;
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

  List<CodeMirrorLanguage> _languages(String prefix) {
    final delegate = widget.controller.engine.codeEditing;
    if (delegate is! FlarkCodeMirror) return const [];
    final query = prefix.toLowerCase();
    return delegate.languages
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
    final labelStyle = Theme.of(context).textTheme.bodyMedium;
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
      _languagePopup.hide();
      _dismissedRevision = null;
    }
  }

  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  Future<void> menu(Offset point, [live.ProjectedRow? row]) async {
    if (showing) return;
    showing = true;
    final controller = widget.controller;
    controller.input.finishComposition();
    final revision = controller.engine.revision;
    final selected = controller.input.selectedText;
    final material = MaterialLocalizations.of(context);
    final cellLabelStyle = Theme.of(context).textTheme.bodyMedium;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final position = overlay.globalToLocal(point);
    try {
      final action = await showMenu<_MenuAction>(
        context: context,
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(position.dx, position.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        items: row?.kind == live.RowKind.tableCell
            ? [
                for (final action in _MenuAction.values.where(
                  (a) => a.tableAction != null,
                ))
                  PopupMenuItem(
                    value: action,
                    child: Text(
                      s.get(action.tableAction!.name),
                      style: cellLabelStyle,
                    ),
                  ),
              ]
            : [
                if (row?.fenced == true)
                  PopupMenuItem(
                    value: _MenuAction.codeLanguage,
                    child: Text(s.get('fenceLanguage')),
                  ),
                PopupMenuItem(
                  value: _MenuAction.table,
                  child: Text(s.get('insertTable')),
                ),
                PopupMenuItem(
                  value: _MenuAction.code,
                  child: Text(s.get('insertCodeBlock')),
                ),
                PopupMenuItem(
                  value: _MenuAction.quote,
                  child: Text(s.get('insertQuote')),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: _MenuAction.cut,
                  enabled: selected.isNotEmpty,
                  child: Text(material.cutButtonLabel),
                ),
                PopupMenuItem(
                  value: _MenuAction.copy,
                  enabled: selected.isNotEmpty,
                  child: Text(material.copyButtonLabel),
                ),
                PopupMenuItem(
                  value: _MenuAction.paste,
                  child: Text(material.pasteButtonLabel),
                ),
                PopupMenuItem(
                  value: _MenuAction.selectAll,
                  child: Text(material.selectAllButtonLabel),
                ),
              ],
      );
      if (action == null ||
          !mounted ||
          !identical(widget.controller, controller)) {
        return;
      }
      if (controller.engine.revision != revision) {
        throw const AppError(AppErrorCode.editorChanged);
      }
      switch (action) {
        case _MenuAction.codeLanguage:
          final engine = controller.engine;
          final info = engine.document.codeInfo(row!)!;
          final current = codeInfoLanguage(info);
          final language = await _pickLanguage(current);
          if (language == null ||
              language == current ||
              (language.isEmpty &&
                  current == codeAutoLanguage &&
                  info != current) ||
              !mounted ||
              !identical(widget.controller, controller)) {
            return;
          }
          if (engine.revision != revision ||
              !engine.canSetCodeLanguage() ||
              engine.document.caretRow.index != row.index) {
            throw const AppError(AppErrorCode.editorChanged);
          }
          if (!controller.input.command(
            live.SetCodeLanguage(language),
            expectedRevision: revision,
          )) {
            throw const AppError(AppErrorCode.editorInsertFailed);
          }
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
        case _MenuAction.copy:
        case _MenuAction.cut:
          await Clipboard.setData(ClipboardData(text: selected));
          if (action == _MenuAction.cut &&
              mounted &&
              identical(widget.controller, controller)) {
            controller.input.command(
              const live.DeleteBackward(),
              expectedRevision: revision,
            );
          }
        case _MenuAction.paste:
          final data = await Clipboard.getData(Clipboard.kTextPlain);
          if (mounted &&
              identical(widget.controller, controller) &&
              data?.text != null) {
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
      showing = false;
    }
  }

  Future<String?> _pickLanguage(String current) {
    var value = current;
    var filtered = _languages('');
    final strings = s;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          final choices = filtered;
          final valid =
              value.isEmpty ||
              RegExp(r'^[a-zA-Z0-9_+.#-]{1,40}$').hasMatch(value);
          final material = MaterialLocalizations.of(context);
          return AlertDialog(
            title: Text(strings.get('fenceLanguage')),
            content: SizedBox(
              width: 320,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    initialValue: current,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: strings.get('languageName'),
                      errorText: valid
                          ? null
                          : strings.get('invalidLanguageName'),
                    ),
                    onChanged: (text) => refresh(() {
                      value = text.trim();
                      if (mounted) filtered = _languages(value);
                    }),
                    onFieldSubmitted: (_) {
                      if (valid) Navigator.pop(context, value);
                    },
                  ),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: choices.length,
                        itemBuilder: (context, i) => ListTile(
                          title: Text(choices[i].label),
                          onTap: () => Navigator.pop(context, choices[i].name),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(material.cancelButtonLabel),
              ),
              TextButton(
                onPressed: valid ? () => Navigator.pop(context, value) : null,
                child: Text(material.okButtonLabel),
              ),
            ],
          );
        },
      ),
    );
  }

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
    child: OverlayPortal(
      controller: _languagePopup,
      overlayChildBuilder: _buildLanguages,
      child: CallbackShortcuts(
        bindings: {
          if (_languagePopup.isShowing)
            const SingleActivator(LogicalKeyboardKey.escape): _dismissLanguages,
        },
        child: live.FlarkEditorWidget(
          onCaretBoundsChanged: _updateLanguages,
          controller: widget.controller.input,
          focusNode: focus,
          onContextMenuRequested: menu,
          onTableCellContextMenuRequested: menu,
          onCodeBlockContextMenuRequested: menu,
          showSourceModeNotice: false,
          sourcePageLabel: s.sourcePage,
          previousSourcePageLabel: s.get('previousSourcePage'),
          nextSourcePageLabel: s.get('nextSourcePage'),
          showToolbar: false,
          showImagePreviews: false,
          style: const TextStyle(
            fontSize: 16,
            height: 1.65,
            color: Color(0xff171717),
          ),
          theme: live.FlarkThemeData(
            inlineCodeDecoration: BoxDecoration(
              color: const Color(0xfff5f5f5),
              border: Border.all(color: Colors.black),
              borderRadius: BorderRadius.circular(4),
            ),
            styles: {
              // Override Flark's bundled code font with the host's body font.
              live.FlarkTextRole.codeBlock: TextStyle(
                fontFamily:
                    Theme.of(context).textTheme.bodyLarge?.fontFamily ?? '',
              ),
              live.FlarkTextRole.inlineCode: TextStyle(
                fontFamily:
                    Theme.of(context).textTheme.bodyLarge?.fontFamily ?? '',
              ),
            },
            colors: {
              live.FlarkColorRole.canvas: Colors.white,
              live.FlarkColorRole.codeBackground: const Color(0xfff5f5f5),
              live.FlarkColorRole.caret: Colors.black,
              live.FlarkColorRole.tableBorder: const Color(0xffdddddd),
              live.FlarkColorRole.tableHeaderBackground: const Color(
                0xfff5f5f5,
              ),
              live.FlarkColorRole.quoteBackground: const Color(0xfff8f8f8),
              live.FlarkColorRole.quoteRail: const Color(0xffdddddd),
              live.FlarkColorRole.selection: const Color(0x33171717),
            },
          ),
        ),
      ),
    ),
  );
}
