import 'package:flark/render_model.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show CharacterRange;

/// Parses the line currently being typed as literal text until Return.
class FenceDraftParser implements live.FlarkParseBackend {
  FenceDraftParser(this.backend);
  final live.FlarkParseBackend backend;
  String? draft;
  int markerStart = 0;
  int markerLength = 0;

  @override
  RenderModel parse(String source) {
    if (source != draft) return backend.parse(source);
    // The projection reads glyphs from the original source. Equal-length ASCII
    // keeps both UTF-8 and UTF-16 ranges in the parser model valid.
    return backend.parse(
      source.replaceRange(
        markerStart,
        markerStart + markerLength,
        'x' * markerLength,
      ),
    );
  }

  @override
  int get schemaVersion => backend.schemaVersion;
  @override
  void dispose() => backend.dispose();
}

/// Keeps an opening fence editable until Return, then enters its rendered body.
class FenceInputController extends live.FlarkController {
  FenceInputController(live.FlarkEditor editor, this.parser)
    : super(editor, keepCodeBlankLines: true);
  final FenceDraftParser parser;
  bool _opening = false;

  /// A structural insertion must not enter the unclosed fence that the
  /// typing projection temporarily draws as a normal paragraph.
  bool draftFenceContainsInsertion(int utf16Offset) {
    final source = text;
    if (parser.draft != source || utf16Offset < parser.markerStart)
      return false;
    // Use the original parser without changing the draft, caret or history.
    final model = parser.backend.parse(source);
    final line = model.lineOfUtf16(parser.markerStart);
    return model.blocks.any(
      (block) =>
          block.parent == 0 &&
          block.firstLine == line &&
          block.kind == BlockKind.codeBlock &&
          block.flags & BlockFlag.fenced != 0 &&
          block.flags & BlockFlag.closed == 0,
    );
  }

  void resetOpening() {
    _opening = false;
    parser.draft = null;
    sourceMode(false);
  }

  bool _opener(String text, int caret) {
    if (caret < 0 || caret > text.length) return false;
    if (caret < text.length && text.codeUnitAt(caret) != 10) return false;
    final start = text.lastIndexOf('\n', caret - 1) + 1;
    if (!RegExp(r'^ {0,3}(`{3,}|~{3,})[^\r\n`]*$')
        .hasMatch(text.substring(start, caret))) {
      return false;
    }
    // Do not turn a literal fence typed inside an existing code body into markup.
    String? fence;
    for (final line in text.substring(0, start).split('\n')) {
      final match = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$').firstMatch(line);
      if (match == null) continue;
      if (fence == null) {
        fence = match[1];
      } else if (match[1]![0] == fence[0] &&
          match[1]!.length >= fence.length &&
          match[2]!.trim().isEmpty) {
        fence = null;
      }
    }
    return fence == null;
  }

  void _prepare(TextEditingValue next) {
    if (composing ||
        !next.composing.isCollapsed ||
        !next.selection.isCollapsed) {
      return;
    }
    if (_opener(next.text, next.selection.extentOffset)) {
      _opening = true;
      final caret = next.selection.extentOffset;
      final start = next.text.lastIndexOf('\n', caret - 1) + 1;
      final marker = RegExp(r'^ {0,3}(`{3,}|~{3,})')
          .firstMatch(next.text.substring(start, caret))!;
      parser.markerLength = marker[1]!.length;
      parser.markerStart = start + marker.end - parser.markerLength;
      parser.draft = next.text;
    }
  }

  /// Typed language prefix at the end of the active opening fence.
  String? get languagePrefix {
    if (!_opening ||
        composing ||
        !editor.selection.isCollapsed ||
        text != parser.draft) {
      return null;
    }
    final start = parser.markerStart + parser.markerLength;
    final end = editor.selection.extent;
    return end >= start ? text.substring(start, end) : null;
  }

  /// Completes the selected language and its fence as one undoable edit.
  bool chooseLanguage(String language, {required int expectedRevision}) =>
      editor.revision == expectedRevision &&
      languagePrefix != null &&
      _complete(language: language);

  bool _complete({String? language}) {
    if (!_opening ||
        composing ||
        editor.selection.base != editor.selection.extent) {
      return false;
    }
    final caret = editor.selection.extent;
    if (!_opener(text, caret)) return false;
    final start = text.lastIndexOf('\n', caret - 1) + 1;
    final match = RegExp(r'^( {0,3})(`{3,}|~{3,})')
        .firstMatch(text.substring(start, caret))!;
    final prefix = match[1]!, ticks = match[2]!;
    final tail = text.substring(caret);
    final hasClosing = RegExp(
      '^\n(?:[ \t]*\n)* {0,3}${RegExp.escape(ticks)}${ticks[0]}*[ \t]*(?:\n|\$)',
    ).hasMatch(tail);
    final inserted = hasClosing ? '\n$prefix' : '\n$prefix\n$prefix$ticks';
    sourceMode(true);
    final from = language == null
        ? caret
        : parser.markerStart + parser.markerLength;
    final replacement = '${language ?? ''}$inserted';
    final result = super.command(live.ReplaceRange(from, caret, replacement));
    if (result) {
      super.command(
        live.SetSelection.caret(
          from + (language?.length ?? 0) + 1 + prefix.length,
        ),
      );
    }
    _opening = false;
    sourceMode(false);
    return result;
  }

  void _leaveOpener() {
    _opening = parser.draft == text && _opener(text, editor.selection.extent);
  }

  // A hidden opening delimiter is one formatting boundary, even when
  // Markdown requires several backticks. Remove the pair in one undo step.
  bool _unwrapCode() {
    if (composing || editor.sourceMode || !editor.selection.isCollapsed) {
      return false;
    }
    final caret = editor.selection.extent;
    final doc = editor.document;
    for (final owner in doc.ownersOf(doc.caretRow)) {
      if (owner.style != live.Style.code || owner.contentStart != caret) {
        continue;
      }
      super.command(live.SetSelection(owner.contentStart, owner.contentEnd));
      if (!super.command(
        const live.SetStyle(live.Style.code, enabled: false),
      )) {
        super.command(live.SetSelection.caret(caret));
        return true;
      }
      super.command(live.SetSelection.caret(owner.start));
      return true;
    }
    return false;
  }

  @override
  bool command(live.FlarkCommand command, {int? expectedRevision}) {
    if (expectedRevision != null && expectedRevision != editor.revision) {
      return super.command(command, expectedRevision: expectedRevision);
    }
    if ((command is live.DeleteBackward && !command.word ||
            command is live.DeleteForward && !command.word) &&
        _unwrapCode()) {
      return true;
    }
    if (command is live.Newline && _complete()) return true;
    if (command is live.InsertText && !composing) {
      final next = value.replaced(value.selection, command.text);
      _prepare(next);
    }
    if (_opening &&
        command is live.DeleteBackward &&
        !command.word &&
        value.selection.isCollapsed &&
        value.selection.start > 0) {
      final caret = value.selection.start;
      final previous = CharacterRange.at(text, caret);
      if (previous.moveBack()) {
        _prepare(
          value.replaced(
            TextRange(start: previous.stringBeforeLength, end: caret),
            '',
          ),
        );
      }
    }
    final result = super.command(command, expectedRevision: expectedRevision);
    _leaveOpener();
    return result;
  }

  @override
  bool receive(
    TextEditingValue next, {
    int? expectedRevision,
    bool authenticated = false,
    bool resynchronized = false,
  }) {
    if (expectedRevision == null || expectedRevision == editor.revision) {
      final caret = value.selection.start;
      if (caret > 0 &&
          next.composing.isCollapsed &&
          next.selection.isCollapsed &&
          next.selection.start == caret - 1 &&
          text.codeUnitAt(caret - 1) == 96 &&
          next.text == text.replaceRange(caret - 1, caret, '') &&
          _unwrapCode()) {
        return true;
      }
      if (_opening &&
          next.composing.isCollapsed &&
          next.text ==
              value.text.replaceRange(
                value.selection.start,
                value.selection.end,
                '\n',
              ) &&
          _complete()) {
        return true;
      }
      _prepare(next);
    }
    final result = super.receive(
      next,
      expectedRevision: expectedRevision,
      authenticated: authenticated,
      resynchronized: resynchronized,
    );
    _leaveOpener();
    return result;
  }
}
