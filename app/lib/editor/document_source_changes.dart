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
  Set<int> _boundaryRedoGroups = const {};
  List<SourceReplacement>? _replacements;
  ({String before, List<SourceSplice> edits})? _composition;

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
    if (error != null) return;
    if (call case CompositionCall(:final step)) {
      switch (step) {
        case CompositionStep.begin:
          _composition = (before: before, edits: []);
        case CompositionStep.cancel:
          final composing = _composition;
          _composition = null;
          if (composing != null && _text == composing.before) {
            _publish(_inverse(composing.edits));
            return;
          }
        case CompositionStep.commit:
          final composing = _composition;
          _composition = null;
          if (composing != null) {
            if (_text == composing.before) {
              _publish(_inverse(composing.edits));
              return;
            }
            // Commit can create history without changing the last preedit
            // text. Its positions were already published one edit at a time.
            final List<SourceSplice> finish = before == _text
                ? const []
                : [_edit(call, before, _text, selection)];
            _record(composing.before, [...composing.edits, ...finish]);
            _publish(finish);
            return;
          }
      }
    }
    final active = _composition;
    if (active != null &&
        !_editor.composing &&
        call is ApplyCall &&
        call.command is Undo) {
      _composition = null;
      // Flark commits ongoing composition internally when Undo is invoked.
      // The redo snapshot may include markup added by that implicit commit.
      final redo = _editor.history.redoTarget;
      if (redo != null && _text == active.before) {
        _history[redo.group] = (
          before: _text,
          after: redo.source,
          edits: [
            ...active.edits,
            if (redo.source != before)
              _edit(call, before, redo.source, selection),
          ],
        );
        _publish(_inverse(active.edits));
        return;
      }
    }
    if (active != null &&
        !_editor.composing &&
        call is ApplyCall &&
        call.afterComposition &&
        call.command is! Undo &&
        call.command is! Redo) {
      _composition = null;
      final target = _editor.history.undoTarget;
      if (target != null && target.group != undo) {
        if (target.source == active.before) {
          _finishImplicitComposition(
            active,
            call,
            before,
            selection,
            target.group,
          );
          return;
        }
        final checkpoint = _editor.history.checkpoint();
        final compositionEntry = checkpoint.undo.length > 1
            ? checkpoint.undo[checkpoint.undo.length - 2]
            : null;
        if (compositionEntry != null &&
            compositionEntry.group != undo &&
            compositionEntry.source == active.before) {
          final finish = target.source == before
              ? const <SourceSplice>[]
              : [
                  _edit(
                    const CompositionCall(CompositionStep.commit),
                    before,
                    target.source,
                    selection,
                  ),
                ];
          _history[compositionEntry.group] = (
            before: active.before,
            after: target.source,
            edits: [...active.edits, ...finish],
          );
          final commandEdits = [
            if (target.source != _text)
              _edit(call, target.source, _text, target.selection),
          ];
          _record(target.source, commandEdits);
          _publish([...finish, ...commandEdits]);
          return;
        }
      }
    }
    if (call is LoadMarkdownCall) {
      _composition = null;
      _boundaryRedoGroups = const {};
    }
    if (before == _text) return;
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
        edits = _inverse(previous.edits);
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
        if (_editor.composing) {
          _composition?.edits.addAll(edits);
        } else if (applied != false && call is! CompositionCall) {
          _composition = null;
          _record(before, edits);
        }
    }
    _publish(edits, reset: edits.isEmpty);
  }

  void _finishImplicitComposition(
    ({String before, List<SourceSplice> edits}) active,
    ApplyCall call,
    String before,
    FlarkSelection selection,
    int group,
  ) {
    final finish = before == _text
        ? const <SourceSplice>[]
        : [_edit(call, before, _text, selection)];
    _history[group] = (
      before: active.before,
      after: _text,
      edits: [...active.edits, ...finish],
    );
    _publish(finish);
  }

  void beginBoundaryHistory() {
    _boundaryRedoGroups = {
      for (final entry in _editor.history.checkpoint().redo) entry.group,
    };
  }

  void finishBoundaryHistory(int? absorbedGroup) {
    _boundaryRedoGroups = const {};
    _undoGroup = _editor.history.undoTarget?.group;
    _redoGroup = _editor.history.redoTarget?.group;
    if (absorbedGroup != null && absorbedGroup != _undoGroup) {
      final text = _history.remove(absorbedGroup);
      final newline = _history[_undoGroup];
      if (_undoGroup case final kept?
          when text != null &&
              newline != null &&
              newline.after == text.before) {
        _history[kept] = (
          before: newline.before,
          after: text.after,
          edits: [...newline.edits, ...text.edits],
        );
      }
    }
    _trimGroups();
  }

  void _record(String before, List<SourceSplice> edits) {
    final group = _undoGroup;
    if (group == null) return;
    final existing = _history[group];
    if (existing == null && _editor.history.undoTarget?.source == before) {
      _history[group] = (before: before, after: _text, edits: [...edits]);
    } else if (existing != null && existing.after == before) {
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

  static List<SourceSplice> _inverse(List<SourceSplice> edits) => [
    for (final e in edits.reversed)
      (start: e.start, end: e.start + e.length, length: e.end - e.start),
  ];

  void _publish(List<SourceSplice> edits, {bool reset = false}) {
    if (edits.isEmpty && !reset) return;
    _trimGroups();
    for (final listener in _listeners.toList()) {
      listener(edits);
    }
  }

  void _trimGroups() {
    final checkpoint = _editor.history.checkpoint();
    final groups = {
      ..._boundaryRedoGroups,
      for (final entry in checkpoint.undo) entry.group,
      for (final entry in checkpoint.redo) entry.group,
    };
    _history.removeWhere((group, _) => !groups.contains(group));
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
