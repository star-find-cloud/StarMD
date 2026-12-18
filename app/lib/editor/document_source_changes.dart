import 'package:flark/flark.dart';
import 'package:flark/recorder.dart';

/// A UTF-16 splice in the source as it existed immediately before the splice.
typedef SourceSplice = ({int start, int end, int length});
typedef SourceReplacement = ({int start, int end, String value});
typedef SourceChangeListener = void Function(List<SourceSplice> edits);

/// Publish edit positions without changing the editor's text or undo groups.
/// Full document loads invalidate anchors; an empty splice list denotes a load.
class DocumentSourceChanges {
  DocumentSourceChanges(this._editor)
    : _text = _editor.source,
      _selection = _editor.selection,
      _undoGroup = _editor.history.undoTarget?.group,
      _redoGroup = _editor.history.redoTarget?.group {
    _editor.onCall = _changed;
  }

  final FlarkEditor _editor;
  String _text;
  FlarkSelection _selection;
  int? _undoGroup, _redoGroup;
  final _history =
      <int, ({String before, String after, List<SourceSplice> edits})>{};
  final _listeners = <SourceChangeListener>{};
  List<SourceReplacement>? _replacements;

  void addListener(SourceChangeListener listener) => _listeners.add(listener);
  void removeListener(SourceChangeListener listener) =>
      _listeners.remove(listener);

  T withReplacements<T>(
    List<SourceReplacement> replacements,
    T Function() edit,
  ) {
    _replacements = replacements;
    try {
      return edit();
    } finally {
      _replacements = null;
    }
  }

  void _changed(FlarkEditorCall call, bool? applied, Object? error) {
    final before = _text;
    final selection = _selection;
    final undo = _undoGroup;
    final redo = _redoGroup;
    _text = _editor.source;
    _selection = _editor.selection;
    _undoGroup = _editor.history.undoTarget?.group;
    _redoGroup = _editor.history.redoTarget?.group;
    if (error != null || before == _text) return;
    final previous = _history[undo];
    final following = _history[redo];
    final List<SourceSplice> edits;
    switch (call) {
      case LoadMarkdownCall():
        _history.clear();
        edits = const [];
      case ApplyCall(command: Undo())
          when previous != null &&
              previous.after == before &&
              previous.before == _text:
        edits = [
          for (final e in previous.edits.reversed)
            (start: e.start, end: e.start + e.length, length: e.end - e.start),
        ];
      case ApplyCall(command: Redo())
          when following != null &&
              following.before == before &&
              following.after == _text:
        edits = following.edits;
      case ApplyCall(command: Undo() || Redo()):
        edits = const [];
      default:
        final replacements = _replacements;
        edits = replacements == null
            ? [_edit(call, before, _text, selection)]
            : [
                // The find controller emits one history entry; replay the
                // actual nonoverlapping edits from right to left.
                for (final e in replacements.reversed)
                  (start: e.start, end: e.end, length: e.value.length),
              ];
        final group = _undoGroup;
        if (group != null &&
            !_editor.composing &&
            applied != false &&
            call is! CompositionCall) {
          final existing = _history[group];
          if (existing == null) {
            if (_editor.history.undoTarget?.source == before) {
              _history[group] = (
                before: before,
                after: _text,
                edits: [...edits],
              );
            }
          } else if (existing.after == before) {
            existing.edits.addAll(edits);
            _history[group] = (
              before: existing.before,
              after: _text,
              edits: existing.edits,
            );
          } else {
            _history.remove(group);
          }
        }
    }
    final checkpoint = _editor.history.checkpoint();
    final groups = {
      for (final entry in checkpoint.undo) entry.group,
      for (final entry in checkpoint.redo) entry.group,
    };
    _history.removeWhere((group, _) => !groups.contains(group));
    for (final listener in _listeners.toList()) {
      listener(edits);
    }
  }

  static SourceSplice _edit(
    FlarkEditorCall call,
    String before,
    String after,
    FlarkSelection selection,
  ) {
    final delta = after.length - before.length;
    final (int, int)? range = switch (call) {
      ReplaceSourceRangeCall(:final start, :final end) => (start, end),
      ApplyCall(command: ReplaceRange(:final start, :final end)) => (
        start,
        end,
      ),
      ApplyCall(command: InsertText() || Paste()) => (
        selection.start,
        selection.end,
      ),
      ApplyCall(command: DeleteBackward()) when selection.isCollapsed => (
        selection.start + delta,
        selection.start,
      ),
      ApplyCall(command: DeleteForward()) when selection.isCollapsed => (
        selection.start,
        selection.start - delta,
      ),
      ApplyCall(command: DeleteBackward() || DeleteForward()) => (
        selection.start,
        selection.end,
      ),
      _ => null,
    };
    if (range case (final start, final end)
        when start >= 0 &&
            end >= start &&
            end <= before.length &&
            end + delta >= start &&
            end + delta <= after.length &&
            after.startsWith(before.substring(0, start)) &&
            after.startsWith(before.substring(end), end + delta)) {
      return (start: start, end: end, length: end + delta - start);
    }
    // Other commands may rewrite Markdown wrappers. Preserve only the
    // unchanged outer spans when no exact splice is available.
    var start = 0;
    final limit = before.length < after.length ? before.length : after.length;
    while (start < limit &&
        before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    var end = before.length;
    while (end > start &&
        end + delta > start &&
        before.codeUnitAt(end - 1) == after.codeUnitAt(end + delta - 1)) {
      end--;
    }
    return (start: start, end: end, length: end + delta - start);
  }

  void dispose() {
    _editor.onCall = null;
    _listeners.clear();
  }
}
