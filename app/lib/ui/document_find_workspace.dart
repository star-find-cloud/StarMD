part of '../main.dart';

/// One active document search. The core owns matches/history; this object
/// owns only field focus, pending UI requests and presentation state.
class _DocumentSearchUi extends ChangeNotifier {
  _DocumentSearchUi() {
    query.addListener(_queryChanged);
    replacement.addListener(_replacementChanged);
    queryFocus.addListener(_rememberInputFocus);
    replacementFocus.addListener(_rememberInputFocus);
  }

  final query = TextEditingController();
  final replacement = TextEditingController();
  final queryFocus = FocusNode(debugLabel: 'Document find');
  final replacementFocus = FocusNode(debugLabel: 'Document replace');
  final resultsFocus = FocusScopeNode(debugLabel: 'Document find results');
  FocusNode? _lastInputFocus;

  FocusNode? get focusedInput => queryFocus.hasFocus
      ? queryFocus
      : replacementFocus.hasFocus
      ? replacementFocus
      : null;

  FocusNode get lastInputFocus =>
      replacing && identical(_lastInputFocus, replacementFocus)
      ? replacementFocus
      : queryFocus;

  void _rememberInputFocus() {
    if (!active) return;
    if (focusedInput case final field?) _lastInputFocus = field;
  }

  final highlights = ValueNotifier(const live.FlarkSearchHighlights());
  LiveDocumentController? document;
  ValueChanged<int>? reveal;
  Timer? _debounce;
  int _request = 0;
  bool _changingFields = false;
  bool _applying = false;
  int? _shortcutGroup;
  final _undoViews = <int, (int?, VoidCallback?)>{};
  bool caseSensitive = false;
  bool regex = false;
  bool replacing = false;
  bool resultsOpen = false;
  bool working = false;
  String Function(Strings)? feedback;
  ({String source, int revision, Object? projection, bool composing})? _view;
  (String, List<int>)? _lineIndex;
  String _queryText = '';
  bool _queryComposing = false;
  String _replacementText = '';
  bool _replacementComposing = false;
  List<DocumentFindMatch>? _paintedMatches;
  List<({int start, int end})> _paintedRanges = const [];
  ({DocumentFindMatch match, String replacement, String? text})? _preview;

  bool get active => document != null;
  bool get fieldComposing =>
      !query.value.composing.isCollapsed ||
      !replacement.value.composing.isCollapsed;
  DocumentFindResult? get result => document?.find.result;
  int? get currentIndex => document?.find.currentIndex;

  ({String source, int revision, Object? projection, bool composing}) _snapshot(
    LiveDocumentController doc,
  ) => (
    source: doc.engine.source,
    revision: doc.source.session.revision,
    projection: switch (doc.engine.snapshot) {
      live.FlarkLiveSnapshot(:final projection) => projection,
      live.FlarkSourceSnapshot() => null,
    },
    composing: doc.input.composing,
  );

  void open(
    LiveDocumentController doc, {
    required bool showResults,
    required bool showReplacement,
    required ValueChanged<int> onReveal,
    required bool seedSelection,
  }) {
    final newSearch = !identical(document, doc);
    if (newSearch) {
      close(notify: false);
      document = doc;
      reveal = onReveal;
      _view = _snapshot(doc);
      doc.input.addListener(_documentChanged);
      doc.source.addListener(_documentChanged);
      resultsOpen = showResults;
    }
    if (showReplacement) replacing = true;
    final selection = seedSelection ? doc.input.selectedText : '';
    final seed = selection.isNotEmpty && !selection.contains('\n');
    if (!newSearch && !seed) return;
    if (seed) {
      _changingFields = true;
      query.text = selection;
      _changingFields = false;
      _shortcutGroup = null;
      feedback = null;
    }
    _rememberQuery();
    _schedule(jump: true, immediate: true, from: doc.engine.selection.start);
  }

  void close({bool notify = true}) {
    final doc = document;
    if (doc == null) return;
    _request++;
    _debounce?.cancel();
    doc.input.removeListener(_documentChanged);
    doc.source.removeListener(_documentChanged);
    doc.find.cancel();
    document = null;
    reveal = null;
    _view = null;
    _lineIndex = null;
    _lastInputFocus = null;
    _undoViews.clear();
    _currentOffset = null;
    working = false;
    replacing = false;
    resultsOpen = false;
    caseSensitive = false;
    regex = false;
    feedback = null;
    _shortcutGroup = null;
    _changingFields = true;
    // Retain the last query when closing on the same document, as in the
    // prototype. Navigation calls resetQuery before showing another file.
    replacement.clear();
    _replacementText = '';
    _replacementComposing = false;
    _changingFields = false;
    queryFocus.unfocus();
    replacementFocus.unfocus();
    _paintedMatches = null;
    _preview = null;
    _paintedRanges = const [];
    highlights.value = const live.FlarkSearchHighlights();
    if (notify) notifyListeners();
  }

  void resetQuery() {
    close(notify: false);
    _changingFields = true;
    query.clear();
    _changingFields = false;
    _rememberQuery();
  }

  void _rememberQuery() {
    _queryText = query.text;
    _queryComposing = !query.value.composing.isCollapsed;
  }

  void _queryChanged() {
    if (!active || _changingFields) return;
    if (_queryText == query.text &&
        _queryComposing == !query.value.composing.isCollapsed) {
      return;
    }
    _rememberQuery();
    feedback = null;
    _shortcutGroup = null;
    _schedule(jump: true);
  }

  void _replacementChanged() {
    if (!active || _changingFields) return;
    final composing = !replacement.value.composing.isCollapsed;
    if (_replacementText == replacement.text &&
        _replacementComposing == composing) {
      return;
    }
    _replacementText = replacement.text;
    _replacementComposing = composing;
    _shortcutGroup = null;
    notifyListeners();
  }

  void _documentChanged() {
    final doc = document;
    if (doc == null) return;
    final view = _snapshot(doc);
    if (view == _view) return;
    _view = view;
    if (_applying) return;
    final offset = _currentOffset;
    feedback = null;
    _schedule(jump: false, from: offset);
  }

  int? _currentOffset;

  void _schedule({required bool jump, bool immediate = false, int? from}) {
    final doc = document;
    if (doc == null) return;
    _debounce?.cancel();
    final request = ++_request;
    doc.find.cancel();
    highlights.value = const live.FlarkSearchHighlights();
    final search = query.text;
    working = !_queryComposing && !doc.input.composing && search.isNotEmpty;
    notifyListeners();
    if (!working) return;

    Future<void> scan() async {
      final found = await doc.find.scan(
        search,
        caseSensitive: caseSensitive,
        regex: regex,
        from: from,
      );
      if (request != _request || !identical(document, doc)) return;
      working = false;
      if (found != null) _publish(jump: jump);
      notifyListeners();
    }

    if (immediate) {
      unawaited(scan());
    } else {
      _debounce = Timer(const Duration(milliseconds: 130), scan);
    }
  }

  void _publish({required bool jump}) {
    final doc = document;
    final entries = doc?.find.result?.matches;
    final match = doc?.find.current;
    _currentOffset = match?.start;
    if (!identical(entries, _paintedMatches)) {
      _paintedMatches = entries;
      _paintedRanges = entries == null
          ? const []
          : [for (final entry in entries) (start: entry.start, end: entry.end)];
    }
    highlights.value = _paintedRanges.isEmpty
        ? const live.FlarkSearchHighlights()
        : live.FlarkSearchHighlights(
            ranges: _paintedRanges,
            active: doc!.find.currentIndex,
          );
    if (jump && match != null) reveal?.call(match.start);
  }

  void toggleCase() {
    caseSensitive = !caseSensitive;
    feedback = null;
    _schedule(jump: true);
  }

  void toggleRegex() {
    regex = !regex;
    feedback = null;
    _schedule(jump: true);
  }

  void move(int delta) {
    if (fieldComposing || document?.input.composing != false) return;
    if (document?.find.move(delta) == null) return;
    _publish(jump: true);
    notifyListeners();
  }

  void selectResult(int index) {
    final current = currentIndex;
    if (current != null) move(index - current);
  }

  bool get canReplace {
    final doc = document;
    final match = doc?.find.current;
    return !fieldComposing &&
        doc?.input.composing == false &&
        match != null &&
        _previewOf(match) != match.text;
  }

  bool get canReplaceAll =>
      !fieldComposing &&
      document?.input.composing == false &&
      result?.matches.isNotEmpty == true;

  bool get canUndo =>
      !fieldComposing && document?.find.canUndoReplacement == true;
  bool get replacementUndoShortcut {
    final group = _shortcutGroup;
    if (group == null ||
        !canUndo ||
        group != document?.engine.history.undoTarget?.group ||
        resultsFocus.hasFocus) {
      return false;
    }
    final focused = FocusManager.instance.primaryFocus;
    return queryFocus.hasFocus ||
        replacementFocus.hasFocus ||
        focused?.context?.findAncestorWidgetOfExactType<EditableText>() == null;
  }

  void replace({required bool all, VoidCallback? restoreViewport}) {
    final doc = document;
    if (doc == null || fieldComposing || doc.input.composing) return;
    final before = _currentOffset;
    final value = replacement.text;
    final choose = all ? doc.find.replaceAll : doc.find.replaceOne;
    _applying = true;
    final applied = choose(value);
    _applying = false;
    if (applied.issue case final error?) {
      feedback = (s) => switch (error) {
        DocumentReplaceIssue.composing => s.findComposing,
        DocumentReplaceIssue.stale => s.findDocumentChanged,
        DocumentReplaceIssue.structure => s.findStructure,
        DocumentReplaceIssue.grapheme => s.findGrapheme,
        DocumentReplaceIssue.tooLarge => s.findTooLarge,
      };
      notifyListeners();
      return;
    }
    if (applied.count == 0) {
      if (!all) move(1);
      return;
    }
    final group = doc.engine.history.undoTarget?.group;
    _shortcutGroup = group;
    if (group != null) {
      final history = doc.engine.history.checkpoint();
      final pending = {for (final entry in history.undo) entry.group};
      _undoViews.removeWhere((key, _) => !pending.contains(key));
      _undoViews[group] = (before, restoreViewport);
    }
    feedback = (s) => s.findApplied(applied.count);
    _schedule(
      jump: !all,
      immediate: true,
      from: all ? before : applied.nextOffset,
    );
  }

  void undo() {
    if (!canUndo) return;
    _applying = true;
    final doc = document!;
    final target = doc.engine.history.undoTarget?.group;
    final view = _undoViews[target];
    final restored = doc.find.undoReplacement();
    _applying = false;
    if (!restored) return;
    // A contiguous replacement may take the next Ctrl+Z too. Do not
    // reinstate interception after an input field was edited, or skip over
    // a regular document edit.
    final previous = doc.engine.history.undoTarget?.group;
    _shortcutGroup =
        _shortcutGroup == target &&
            doc.find.canUndoReplacement &&
            _undoViews.containsKey(previous)
        ? previous
        : null;
    feedback = (s) => s.findUndone;
    _undoViews.remove(target);
    _schedule(jump: false, immediate: true, from: view?.$1 ?? _currentOffset);
    view?.$2?.call();
  }

  String? notice(Strings strings) {
    if (feedback case final translate?) return translate(strings);
    return switch (result?.issue) {
      DocumentFindIssue.invalidPattern => strings.findInvalidPattern,
      DocumentFindIssue.timeout => strings.findTimeout,
      DocumentFindIssue.tooManyMatches => strings.findTooManyMatches,
      DocumentFindIssue.unavailable => strings.findUnavailable,
      null => result?.skippedEmpty == true ? strings.findSkippedEmpty : null,
    };
  }

  String? _previewOf(DocumentFindMatch match) {
    final cached = _preview;
    final value = replacement.text;
    if (cached != null &&
        cached.match == match &&
        cached.replacement == value) {
      return cached.text;
    }
    final text = document!.find.preview(value);
    _preview = (match: match, replacement: value, text: text);
    return text;
  }

  String? preview(Strings strings) {
    if (!replacing || !regex || fieldComposing || currentIndex == null) {
      return null;
    }
    final match = document!.find.current!;
    final value = _previewOf(match);
    if (value == null) return null;
    return '${_documentFindExcerpt(match.text, 100)} → '
        '${value.isEmpty ? strings.findDeleted : _documentFindExcerpt(value, 100)}';
  }

  DocumentFindResultRow rowAt(int index) {
    final doc = document!;
    final match = doc.find.result!.matches[index];
    final source = doc.engine.source;
    if (_lineIndex == null || _lineIndex!.$1 != source) {
      final starts = [0];
      var end = source.indexOf('\n');
      while (end >= 0) {
        starts.add(end + 1);
        end = source.indexOf('\n', end + 1);
      }
      _lineIndex = (source, starts);
    }
    final starts = _lineIndex!.$2;
    var low = 0, high = starts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (starts[mid] <= match.start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final headings = doc.outlineRows;
    var left = 0, right = headings.length;
    while (left < right) {
      final mid = (left + right) ~/ 2;
      if (headings[mid].sourceStart <= match.start) {
        left = mid + 1;
      } else {
        right = mid;
      }
    }
    return DocumentFindResultRow(
      before: match.before,
      match: _documentFindExcerpt(match.text, 100),
      after: match.after,
      line: low,
      section: left > 0 && headings[left - 1].kind == live.RowKind.heading
          ? _documentFindExcerpt(headings[left - 1].text, 50)
          : null,
    );
  }

  @override
  void dispose() {
    close(notify: false);
    query.dispose();
    replacement.dispose();
    queryFocus.dispose();
    replacementFocus.dispose();
    resultsFocus.dispose();
    highlights.dispose();
    super.dispose();
  }
}

String _documentFindExcerpt(String text, int length) {
  if (text.length <= length) return text;
  final last = text.codeUnitAt(length - 1);
  final end = last >= 0xd800 && last <= 0xdbff ? length - 1 : length;
  return '${text.substring(0, end)}…';
}

extension _DocumentFindWorkspace on _HomeState {
  bool get documentFindActive =>
      _documentSearch.active &&
      identical(_documentSearch.document, liveControllers[selected]);

  bool get documentFindCanEdit =>
      selected != null && !busy && !documentLocked(selected!);

  bool findResultsInSidebar(_DocumentWorkspaceLayout layout) =>
      Theme.of(context).platform == TargetPlatform.windows &&
      !layout.usesOutlineDrawer &&
      !desktopFocusActive(layout);

  bool documentFindSheetOpen(_DocumentWorkspaceLayout layout) =>
      documentFindActive &&
      _documentSearch.resultsOpen &&
      !findResultsInSidebar(layout);

  void replaceDocumentMatch({required bool all}) {
    if (!documentFindCanEdit) return;
    _documentSearch.replace(
      all: all,
      restoreViewport: editorKey.currentState?.captureSearchViewport(),
    );
  }

  void focusDocumentFindAfterLayout(
    _DocumentWorkspaceLayout layout,
    FocusNode focus, {
    bool selectAll = false,
  }) {
    final doc = _documentSearch.document;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !documentFindActive ||
          !identical(doc, _documentSearch.document) ||
          documentFindSheetOpen(layout) ||
          !focus.canRequestFocus) {
        return;
      }
      if (selectAll) {
        final field = identical(focus, _documentSearch.replacementFocus)
            ? _documentSearch.replacement
            : _documentSearch.query;
        if (!field.value.composing.isCollapsed) return;
        field.selection = TextSelection(
          baseOffset: 0,
          extentOffset: field.text.length,
        );
      }
      focus.requestFocus();
    });
  }

  void openDocumentFind(
    _DocumentWorkspaceLayout layout, {
    bool replace = false,
    bool seedSelection = true,
  }) {
    final doc = liveControllers[selected];
    if (doc == null ||
        !documentFindCanEdit ||
        doc.input.composing ||
        _documentSearch.fieldComposing) {
      return;
    }
    homeScaffold.currentState?.closeDrawer();
    _desktopFiles.currentState?.closeIfOpen();
    _desktopOutline.currentState?.closeIfOpen();
    final fromEditor =
        editorKey.currentState?.widget.focusNode?.hasFocus == true;
    final shouldSeed =
        seedSelection && (documentFindActive ? !replace && fromEditor : true);
    rebuild(() {
      if (documentFindSheetOpen(layout)) _documentSearch.resultsOpen = false;
      _documentSearch.open(
        doc,
        showResults: findResultsInSidebar(layout),
        showReplacement: replace,
        seedSelection: shouldSeed,
        onReveal: (offset) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                !documentFindActive ||
                !identical(doc, _documentSearch.document)) {
              return;
            }
            final match = doc.find.current;
            if (match == null || match.start != offset) return;
            editorKey.currentState?.revealSearchMatch(
              offset,
              endOffset: match.end,
            );
          });
        },
      );
    });
    focusDocumentFindAfterLayout(
      layout,
      replace ? _documentSearch.replacementFocus : _documentSearch.queryFocus,
      selectAll: true,
    );
  }

  void closeDocumentFind() {
    final doc = _documentSearch.document;
    editorKey.currentState?.clearSearchPreview();
    rebuild(_documentSearch.close);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(doc, liveControllers[selected]) &&
          !documentFindActive &&
          documentFindCanEdit) {
        doc?.returnEditorFocus?.call();
      }
    });
  }

  void toggleFindReplacement() {
    if (!documentFindActive) return;
    rebuild(() => _documentSearch.replacing = !_documentSearch.replacing);
    if (_documentSearch.replacing) {
      _documentSearch.replacementFocus.requestFocus();
    } else {
      _documentSearch.queryFocus.requestFocus();
    }
  }

  void toggleFindResults(_DocumentWorkspaceLayout layout) {
    if (!documentFindActive) return;
    if (!_documentSearch.resultsOpen && !findResultsInSidebar(layout)) {
      _documentSearch.queryFocus.unfocus();
      _documentSearch.replacementFocus.unfocus();
    }
    final closing = _documentSearch.resultsOpen;
    rebuild(() => _documentSearch.resultsOpen = !closing);
    if (closing && Theme.of(context).platform == TargetPlatform.windows) {
      focusDocumentFindAfterLayout(layout, _documentSearch.lastInputFocus);
    }
  }

  Widget documentFindPanel(_DocumentWorkspaceLayout layout) =>
      ListenableBuilder(
        listenable: _documentSearch,
        builder: (context, _) => DocumentFindPanel(
          query: _documentSearch.query,
          replacement: _documentSearch.replacement,
          queryFocus: _documentSearch.queryFocus,
          replacementFocus: _documentSearch.replacementFocus,
          compact: layout.usesOutlineDrawer,
          caseSensitive: _documentSearch.caseSensitive,
          regex: _documentSearch.regex,
          replacing: _documentSearch.replacing,
          resultsOpen: _documentSearch.resultsOpen,
          working: _documentSearch.working,
          count: _documentSearch.result?.matches.length ?? 0,
          index: _documentSearch.currentIndex,
          notice: _documentSearch.notice(s),
          preview: _documentSearch.preview(s),
          canReplace: documentFindCanEdit && _documentSearch.canReplace,
          canReplaceAll: documentFindCanEdit && _documentSearch.canReplaceAll,
          canUndo: documentFindCanEdit && _documentSearch.canUndo,
          onClose: closeDocumentFind,
          onToggleCase: _documentSearch.toggleCase,
          onToggleRegex: _documentSearch.toggleRegex,
          onToggleReplace: toggleFindReplacement,
          onToggleResults: () => toggleFindResults(layout),
          onPrevious: () => _documentSearch.move(-1),
          onNext: () => _documentSearch.move(1),
          onReplace: () => replaceDocumentMatch(all: false),
          onReplaceAll: () => replaceDocumentMatch(all: true),
          onUndo: () {
            if (documentFindCanEdit) _documentSearch.undo();
          },
        ),
      );

  Widget documentFindResults(_DocumentWorkspaceLayout layout) =>
      ListenableBuilder(
        listenable: _documentSearch,
        builder: (_, _) => DocumentFindResults(
          count: _documentSearch.result?.matches.length ?? 0,
          index: _documentSearch.currentIndex,
          working: _documentSearch.working,
          hasQuery: _documentSearch.query.text.isNotEmpty,
          rowAt: _documentSearch.rowAt,
          onSelect: (index) {
            if (!findResultsInSidebar(layout)) toggleFindResults(layout);
            _documentSearch.selectResult(index);
          },
          onClose: () => toggleFindResults(layout),
        ),
      );

  Widget documentFindSheet(_DocumentWorkspaceLayout layout) => FocusScope(
    node: _documentSearch.resultsFocus,
    autofocus: true,
    child: Stack(
      children: [
        ModalBarrier(
          dismissible: true,
          onDismiss: () => toggleFindResults(layout),
          semanticsLabel: s.findCloseResults,
          color: Theme.of(context).colorScheme.scrim.withValues(alpha: .26),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: FractionallySizedBox(
            heightFactor: .58,
            widthFactor: 1,
            child: Theme(
              data: panelTheme(context),
              child: Material(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(top: false, child: documentFindResults(layout)),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  bool documentFindDismiss(_DocumentWorkspaceLayout layout) {
    if (!documentFindActive) return false;
    if (_documentSearch.resultsOpen && !findResultsInSidebar(layout)) {
      toggleFindResults(layout);
    } else {
      closeDocumentFind();
    }
    return true;
  }

  KeyEventResult documentFindKey(
    _DocumentWorkspaceLayout layout,
    KeyEvent event,
  ) {
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed || keys.isMetaPressed) return KeyEventResult.ignored;
    final doc = liveControllers[selected];
    if (doc == null || doc.input.composing || _documentSearch.fieldComposing) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (keys.isControlPressed &&
        !keys.isShiftPressed &&
        (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.keyH)) {
      if (!documentFindCanEdit) return KeyEventResult.ignored;
      openDocumentFind(layout, replace: key == LogicalKeyboardKey.keyH);
      return KeyEventResult.handled;
    }
    if (!documentFindActive || keys.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.f3 ||
        (key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter) &&
            _documentSearch.queryFocus.hasFocus) {
      _documentSearch.move(keys.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        !keys.isShiftPressed &&
        _documentSearch.replacementFocus.hasFocus) {
      if (_documentSearch.replacement.text.isNotEmpty) {
        replaceDocumentMatch(all: false);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}
