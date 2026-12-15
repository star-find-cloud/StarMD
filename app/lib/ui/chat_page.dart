import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../ai/chat_session.dart';
import '../ai/clarification_choices.dart';
import '../ai/debug_usage.dart';
import '../ai/document_audit.dart';
import '../l10n/audit_strings.dart';
import 'audit_panel.dart';
import '../ai/ai_scope.dart';
import '../ai/ai_tools.dart';
import '../ai/wiki_tools.dart';
import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_registry.dart';
import 'chat_model_picker.dart';
import 'chat_choice_menu.dart';
import 'chat_reply_view.dart';
import 'chat_scroll_view.dart';
import 'chat_folder_dialog.dart';
import 'fields_dialog.dart';
import '../models/model_config.dart';
import 'prototype_widgets.dart';
import 'token_usage_view.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.session,
    required this.models,
    required this.configure,
    this.enabled = true,
    this.responder = const UnconfiguredChatResponder(),
    this.reviewPatch,
    this.reviewBatchPatches,
    this.reviewGit,
    this.wikiAuthorization,
    this.reviewWiki,
    this.openWiki,
    this.directories = const [],
    this.workspaceName,
    this.contextLabel,
    this.openWorkspace,
    required this.switchFolder,
    this.focusDraft = false,
  });
  final void Function(String? folder, {TextEditingValue? composer})
  switchFolder;
  final bool focusDraft;
  final ChatSession session;
  final ModelRegistry models;
  final VoidCallback configure;
  final ChatResponder responder;
  final bool enabled;
  final Future<void> Function(AiEditProposal)? reviewPatch;
  final Future<void> Function(ChatTurn)? reviewBatchPatches;
  final Future<void> Function(AiGitProposal)? reviewGit;
  final Future<void> Function(WikiProposal)? reviewWiki;
  final Future<String> Function()? wikiAuthorization;
  final VoidCallback? openWiki;
  final List<String> directories;
  final String? workspaceName;
  final String? contextLabel;
  final Future<void> Function()? openWorkspace;
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final inputFocus = FocusNode();
  final suggestions = ScrollController();
  final messages = ScrollController();
  final _messageView = GlobalKey<ChatScrollViewState>();
  int _turnCount = 0;
  String _lastResponse = '';
  ChatTurnState? _lastState;
  bool _scrollScheduled = false;
  bool _reviewingPatch = false;
  MentionQuery? mention;
  List<MentionCandidate> matches = [];
  int selected = 0;
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  String folderName(String folder) =>
      folder.isEmpty ? widget.workspaceName ?? s.get('workspaceRoot') : folder;
  @override
  void initState() {
    super.initState();
    widget.session.draft.addListener(updateMention);
    widget.session.addListener(followMessages);
    updateMention(notify: false);
    followMessages();
  }

  @override
  void dispose() {
    widget.session.draft.removeListener(updateMention);
    widget.session.removeListener(followMessages);
    inputFocus.dispose();
    suggestions.dispose();
    messages.dispose();
    super.dispose();
  }

  void followMessages() {
    final turns = widget.session.turns;
    final response = turns.lastOrNull?.response ?? '';
    final added = turns.length != _turnCount;
    final changed =
        response != _lastResponse || turns.lastOrNull?.state != _lastState;
    _turnCount = turns.length;
    _lastResponse = response;
    _lastState = turns.lastOrNull?.state;
    if ((!added && !changed) ||
        _scrollScheduled ||
        (!added && messages.hasClients && messages.position.extentAfter > 80)) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted &&
          messages.hasClients &&
          _messageView.currentState?.capturing != true) {
        messages.jumpTo(messages.position.maxScrollExtent);
      }
    });
  }

  void updateMention({bool notify = true}) {
    final value = widget.session.draft.value;
    mention = MentionQuery.from(value, references: widget.session.references);
    if (mention == null && value.composing.isCollapsed) {
      mention = MentionQuery.pendingPath(
        value.text,
        widget.directories,
        widget.session.references,
      );
    }
    matches =
        mention?.search(
          widget.session.index,
          directories: widget.directories.where(_inScope),
        ) ??
        [];
    selected = 0;
    if (suggestions.hasClients && suggestions.offset > 0) {
      suggestions.jumpTo(0);
    }
    if (notify && mounted) setState(() {});
  }

  bool _inScope(String path) =>
      path == widget.session.folder ||
      ChatSession.inside(path, widget.session.folder);

  void chooseMention(MentionCandidate candidate) {
    final path = candidate.path;
    final query = mention;
    if (query == null || !matches.contains(candidate)) return;
    final value = widget.session.draft.value;
    // A composing range is never rewritten by the completion UI.
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    if (candidate.folder) {
      if (!widget.enabled ||
          widget.session.sending ||
          !_inScope(path) ||
          !widget.directories.contains(path)) {
        updateMention();
        return;
      }
      if (!query.confirms(path)) {
        final token = ChatSession.referenceToken('$path/');
        widget.session.draft.value = query.replace(
          value,
          token,
          insideQuotes: token.endsWith('"'),
        );
        inputFocus.requestFocus();
        return;
      }
      final composer = query.replace(value, '');
      widget.session.draft.value = composer;
      if (path == widget.session.folder) {
        inputFocus.requestFocus();
      } else {
        widget.switchFolder(path, composer: composer);
      }
      return;
    }
    if (!widget.session.index.contains(path)) {
      updateMention();
      return;
    }
    // Mentioning an existing excerpt must not expand it to the whole file.
    if (!widget.session.references.contains(path)) widget.session.attach(path);
    final suffix = value.text.substring(query.endUtf16);
    final hasSpace = RegExp(r'^\s').hasMatch(suffix);
    final token = ChatSession.referenceToken(path);
    widget.session.draft.value = TextEditingValue(
      text: value.text.replaceRange(
        query.startUtf16,
        query.endUtf16,
        hasSpace ? token : '$token ',
      ),
      selection: TextSelection.collapsed(
        offset: query.startUtf16 + token.length + 1,
      ),
    );
    inputFocus.requestFocus();
  }

  void cancelMention() {
    final query = mention;
    if (query == null) return;
    if (query.navigating) {
      widget.session.draft.value = query.replace(
        widget.session.draft.value,
        '',
      );
    } else {
      setState(() => mention = null);
    }
    inputFocus.requestFocus();
  }

  Widget _mentionTile(MentionCandidate candidate, bool highlighted) {
    final path = candidate.path;
    final confirm = candidate.folder && mention!.confirms(path);
    return Semantics(
      selected: highlighted,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          key: _optionKeys.putIfAbsent(candidate, GlobalKey.new),
          selected: highlighted,
          selectedTileColor: context.panelColor,
          leading: candidate.folder
              ? Icon(Icons.folder_outlined, semanticLabel: s.get('chatFolder'))
              : null,
          title: Text(confirm ? s.get('chatUseFolder') : path.split('/').last),
          subtitle: Text(candidate.folder ? '$path/' : path),
          trailing: confirm
              ? const Icon(Icons.check)
              : candidate.folder
              ? const Icon(Icons.chevron_right)
              : null,
          onTap: () => chooseMention(candidate),
        ),
      ),
    );
  }

  KeyEventResult key(FocusNode node, KeyEvent event) {
    final enter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    final keyboard = HardwareKeyboard.instance;
    final composing = widget.session.draft.value.composing;
    final desktop = switch (defaultTargetPlatform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (enter &&
        desktop &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      if (keyboard.isShiftPressed) {
        final draft = widget.session.draft;
        final selection = draft.selection;
        final start = selection.isValid ? selection.start : draft.text.length;
        final end = selection.isValid ? selection.end : start;
        draft.value = TextEditingValue(
          text: draft.text.replaceRange(start, end, '\n'),
          selection: TextSelection.collapsed(offset: start + 1),
        );
      } else if (event is KeyDownEvent) {
        if (mention != null) {
          if (matches.isNotEmpty) chooseMention(matches[selected]);
        } else {
          submit();
        }
      }
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent || mention == null) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      cancelMention();
      return KeyEventResult.handled;
    }
    if (matches.isEmpty) return KeyEventResult.ignored;
    if ([
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
    ].contains(event.logicalKey)) {
      setState(
        () => selected =
            (selected +
                (event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1)) %
            matches.length,
      );
      final selectedPath = matches[selected];
      if (suggestions.hasClients &&
          (selected == 0 || selected == matches.length - 1)) {
        suggestions.jumpTo(
          selected == 0 ? 0 : suggestions.position.maxScrollExtent,
        );
      }
      // Keep a keyboard-selected row visible, including at large text sizes.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final context = _optionKeys[selectedPath]?.currentContext;
        if (context != null) {
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 100),
          );
        }
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  final _optionKeys = <MentionCandidate, GlobalKey>{};
  ModelConfig? get selectedModel {
    final restoredId = widget.session.restoredModelId;
    final choice =
        widget.session.pickedModel ??
        (restoredId == null
            ? widget.models.selected
            : widget.models.availableModels
                  .where(
                    (m) =>
                        m.id == restoredId &&
                        m.model == widget.session.restoredModelApiId,
                  )
                  .firstOrNull);
    return choice == null ? null : widget.models.resolve(choice);
  }

  String? selectedEffort(ModelConfig model) {
    final effort = widget.session.effortFor(
      model,
      widget.models.value.efforts[model.fingerprint],
    );
    return widget.models.supportsEffort(model, effort) ? effort : null;
  }

  Future<void> chooseEffort(ModelConfig model, String? value) async {
    final session = widget.session;
    await widget.models.rememberEffort(model, value);
    if (mounted && selectedModel?.fingerprint == model.fingerprint) {
      session.chooseModel(model, value);
    }
  }

  Future<void> customEffort(ModelConfig model) async {
    final values = await showPanelDialog<List<String>>(
      context: context,
      builder: (_) => FieldsDialog(
        labels: [s.get('effortValue')],
        initial: [selectedEffort(model) ?? ''],
        cancel: s.get('cancel'),
        confirm: s.get('confirm'),
        validate: (values) => ModelConfig.validEffort(values.single.trim())
            ? null
            : s.get('effortInvalid'),
      ),
    );
    if (values != null && mounted) {
      await chooseEffort(model, values.single.trim());
    }
  }

  bool get canSend {
    final model = selectedModel;
    return ready &&
        (localQuestion || model != null && widget.models.isAuthorized(model));
  }

  bool get ready => localReady && widget.session.draft.text.trim().isNotEmpty;

  bool get localReady {
    final session = widget.session;
    final composing = session.draft.value.composing;
    return widget.enabled &&
        mention == null &&
        !session.sending &&
        session.invalidReferences.isEmpty &&
        (!composing.isValid || composing.isCollapsed);
  }

  Future<void> startAudit({required bool local}) async {
    final model = selectedModel;
    if (!(local ? localReady : ready) ||
        !local && (model == null || !widget.models.isAuthorized(model))) {
      return;
    }
    final session = widget.session;
    final effort = model == null ? null : selectedEffort(model);
    final epoch = model == null
        ? null
        : widget.models.authorizationEpoch(model.id);
    final request = session.prepareRequest(
      model,
      effort: effort,
      epoch: epoch,
      historyAuthorization: widget.responder is ChatHistoryAuthorization
          ? widget.responder as ChatHistoryAuthorization
          : null,
      audit: DocumentAudit(local: local),
    );
    final decision = await confirmAudit(context, request, local: local);
    if (!decision.confirmed || !mounted) return;
    request.audit!.autoContinue = !local && decision.autoContinue;
    if (!identical(widget.session, session) ||
        !(local ? localReady : ready) ||
        selectedModel?.fingerprint != model?.fingerprint ||
        model != null &&
            (selectedEffort(model) != effort ||
                widget.models.authorizationEpoch(model.id) != epoch) ||
        session.references.length != 1 ||
        request.paths.length != 1 ||
        session.references.single != request.paths.single ||
        session.folder != request.folder ||
        session.draft.text.trim() != request.prompt ||
        !identical(
          session.selectionFor(request.paths.single),
          request.selections[request.paths.single],
        )) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    await session.send(
      model,
      widget.responder,
      effort: effort,
      audit: request.audit,
    );
  }

  bool get localQuestion => RegExp(
    r'(全文|整篇|全篇|所有|全部).{0,25}(交叉引用|链接|锚点|断链)|(交叉引用|链接|锚点|断链).{0,25}(全文|整篇|全篇|所有|全部)|(?:check|audit|verify).{0,40}(?:cross[- ]references|internal links)',
    caseSensitive: false,
  ).hasMatch(widget.session.draft.text);

  void submit() {
    if (canSend) {
      if (localQuestion) {
        run(() => startAudit(local: true));
        return;
      }
      final model = selectedModel!;
      run(
        () => widget.session.send(
          model,
          widget.responder,
          effort: selectedEffort(model),
        ),
      );
    }
  }

  Future<void> run(Future<void> Function() action) async {
    try {
      await action();
    } on AppError catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(s.error(e.code))));
      }
    }
  }

  Future<void> reviewPatch(AiEditProposal proposal) async {
    final review = widget.reviewPatch;
    if (_reviewingPatch || review == null || !proposal.pending) return;
    _reviewingPatch = true;
    try {
      await run(() => review(proposal));
    } finally {
      _reviewingPatch = false;
    }
  }

  Future<void> attach() async {
    final path = await showActionPanel<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get('chooseDocument')),
        content: SizedBox(
          width: 480,
          height: 360,
          child: widget.session.index.isEmpty
              ? Text(s.get('chatNoFiles'))
              : ListView.builder(
                  itemCount: widget.session.index.length,
                  itemBuilder: (_, i) => ListTile(
                    title: Text(widget.session.index[i]),
                    onTap: () =>
                        Navigator.pop(context, widget.session.index[i]),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.get('cancel')),
          ),
        ],
      ),
    );
    if (path != null && mounted && !widget.session.references.contains(path)) {
      widget.session.attach(path);
    }
  }

  Future<void> chooseFolder() async {
    var external = false;
    final picked = await showActionPanel<String>(
      context: context,
      builder: (context) => ChatFolderDialog(
        directories: widget.directories,
        selected: widget.session.folder,
        onBrowse: widget.openWorkspace == null
            ? null
            : () {
                external = true;
                Navigator.pop(context);
              },
      ),
    );
    if (!mounted) return;
    if (external) {
      await widget.openWorkspace!();
    } else if (picked != null) {
      widget.switchFolder(picked);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.session, widget.models]),
    builder: (_, _) {
      final model = selectedModel;
      final authorized = model != null && widget.models.isAuthorized(model);
      final turns = widget.session.turns;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (DebugUsage.active case final meter?)
            ValueListenableBuilder<UsageCounts>(
              valueListenable: meter,
              builder: (_, n, _) => Text(
                s.zh
                    ? 'Debug · 请求 ${n.requests} · 输入 ${n.input} · 总量 ${n.total} · 未知 ${n.unknown}'
                    : 'Debug · Requests ${n.requests} · Input ${n.input} · Total ${n.total} · Unknown ${n.unknown}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: widget.contextLabel == null
                    ? const SizedBox.shrink()
                    : Tooltip(
                        message: widget.contextLabel!,
                        child: Text(
                          widget.contextLabel!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
              ),
              if (widget.openWiki != null)
                Flexible(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      onPressed: widget.enabled ? widget.openWiki : null,
                      icon: const Icon(Icons.menu_book_outlined),
                      label: Text(s.get('wikiTitle')),
                    ),
                  ),
                ),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  Expanded(
                    child: ChatScrollView(
                      key: _messageView,
                      controller: messages,
                      slivers: [
                        if (turns.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: context.panelColor,
                                        borderRadius: BorderRadius.all(
                                          Radius.circular(12),
                                        ),
                                      ),
                                      child: Padding(
                                        padding: EdgeInsets.all(10),
                                        child: Icon(
                                          Icons.auto_awesome_outlined,
                                          size: 22,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      s.get('chatWelcome'),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      s.get(
                                        widget.session.folder == null
                                            ? 'chatHint'
                                            : 'chatFolderHint',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: context.secondaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            sliver: SliverList.builder(
                              itemCount: turns.length,
                              itemBuilder: (_, index) => _turn(
                                turns[index],
                                constraints.maxWidth,
                                index == turns.length - 1 &&
                                        authorized &&
                                        widget.enabled
                                    ? model
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .65,
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!authorized)
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xfffff4d5),
                                border: Border.all(
                                  color: const Color(0xfff0dda4),
                                ),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  const Icon(
                                    Icons.warning_amber_rounded,
                                    size: 18,
                                    color: Color(0xff705017),
                                  ),
                                  Text(
                                    s.get('modelUnavailable'),
                                    style: const TextStyle(
                                      color: Color(0xff705017),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: widget.configure,
                                    child: Text(s.get('configure')),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 8),
                          PrototypePanel(
                            radius: 20,
                            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (widget.session.references.isNotEmpty ||
                                    widget.session.folder != null)
                                  Wrap(
                                    spacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      if (widget.session.folder
                                          case final folder?)
                                        InputChip(
                                          avatar: const Icon(
                                            Icons.folder_outlined,
                                            size: 16,
                                          ),
                                          label: Text(
                                            folderName(folder),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          onPressed: widget.session.sending
                                              ? null
                                              : () => run(chooseFolder),
                                          deleteButtonTooltipMessage: s.get(
                                            'chatRemoveFolder',
                                          ),
                                          onDeleted: widget.session.sending
                                              ? null
                                              : () {
                                                  widget.switchFolder(null);
                                                },
                                        ),
                                      for (final path
                                          in widget.session.references)
                                        InputChip(
                                          key: ValueKey('reference:$path'),
                                          backgroundColor: context.surfaceColor,
                                          side: BorderSide(
                                            color: context.ruleColor,
                                          ),
                                          labelStyle: TextStyle(
                                            color: context.foreground,
                                          ),
                                          deleteIconColor:
                                              context.secondaryText,
                                          label: Text(
                                            widget.session.invalidReferences
                                                    .contains(path)
                                                ? s
                                                      .get(
                                                        'chatInvalidReference',
                                                      )
                                                      .replaceAll(
                                                        '{path}',
                                                        path,
                                                      )
                                                : widget.session.selectionFor(
                                                        path,
                                                      ) ==
                                                      null
                                                ? path
                                                : '$path · ${s.get('aiSelection')}',
                                          ),
                                          deleteButtonTooltipMessage: s
                                              .get('chatRemoveReference')
                                              .replaceAll('{path}', path),
                                          onDeleted: () =>
                                              widget.session.detach(path),
                                        ),
                                    ],
                                  ),
                                if (mention != null)
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxHeight: 160,
                                    ),
                                    child: matches.isEmpty
                                        ? Text(s.get('chatNoMatches'))
                                        : ListView.builder(
                                            shrinkWrap: true,
                                            controller: suggestions,
                                            itemCount: matches.length,
                                            itemBuilder: (_, i) => _mentionTile(
                                              matches[i],
                                              i == selected,
                                            ),
                                          ),
                                  ),
                                Focus(
                                  onKeyEvent: key,
                                  child: TextField(
                                    key: const ValueKey('chatInput'),
                                    controller: widget.session.draft,
                                    focusNode: inputFocus,
                                    autofocus: widget.focusDraft,
                                    textInputAction: TextInputAction.newline,
                                    minLines: 2,
                                    maxLines: 4,
                                    decoration: InputDecoration(
                                      suffixIcon: mention?.navigating == true
                                          ? IconButton(
                                              tooltip: s.get('chatCancelPath'),
                                              onPressed: cancelMention,
                                              icon: const Icon(Icons.close),
                                            )
                                          : null,
                                      hintText: s.get('chatPlaceholder'),
                                      border: InputBorder.none,
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: _contextButton(),
                                      ),
                                    ),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: constraints.maxWidth * .44,
                                      ),
                                      child: ChatModelPicker(
                                        models: widget.models.availableModels,
                                        selected: model,
                                        effort: model == null
                                            ? null
                                            : selectedEffort(model),
                                        metadata: model == null
                                            ? null
                                            : widget.models.metadata(model),
                                        onEffort: (value) => run(
                                          () => chooseEffort(model!, value),
                                        ),
                                        onCustom: () =>
                                            run(() => customEffort(model!)),
                                        onSelect: (choice) =>
                                            widget.session.chooseModel(
                                              choice,
                                              selectedEffort(choice),
                                            ),
                                        configure: widget.configure,
                                      ),
                                    ),
                                    if (widget.session.sending)
                                      IconButton(
                                        tooltip: s.get('chatCancel'),
                                        onPressed: widget.session.cancel,
                                        icon: const Icon(
                                          Icons.stop_circle_outlined,
                                        ),
                                      )
                                    else
                                      IconButton(
                                        key: const ValueKey('chatSend'),
                                        tooltip: s.get('send'),
                                        onPressed: canSend ? submit : null,
                                        style: IconButton.styleFrom(
                                          backgroundColor: context.foreground,
                                          foregroundColor: context.surfaceColor,
                                        ),
                                        icon: const Icon(Icons.arrow_upward),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Future<void> chooseContext() async {
    final choice = await showActionPanel<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.get('chatAdd')),
        children: [
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: Text(s.get('chatFolder')),
            onTap: !widget.enabled || widget.session.sending
                ? null
                : () => Navigator.pop(context, 'folder'),
          ),
          ListTile(
            leading: const Icon(Icons.attach_file),
            title: Text(s.get('chooseDocument')),
            onTap: () => Navigator.pop(context, 'attach'),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: Text(localAuditMenuLabel(s)),
            enabled: localReady,
            onTap: localReady
                ? () => Navigator.pop(context, 'localAudit')
                : null,
          ),
          ListTile(
            leading: const Icon(Icons.fact_check_outlined),
            title: Text(auditMenuLabel(s)),
            onTap:
                ready &&
                    selectedModel != null &&
                    widget.models.isAuthorized(selectedModel!)
                ? () => Navigator.pop(context, 'audit')
                : null,
          ),
          if (widget.wikiAuthorization != null)
            CheckboxListTile(
              value: widget.session.wikiScope != null,
              title: Text(s.get('wikiAuthorize')),
              onChanged: widget.session.sending
                  ? null
                  : (_) => Navigator.pop(context, 'wiki'),
            ),
          CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            value: widget.session.includeGit,
            title: Text(s.get('aiIncludeGit')),
            onChanged: (_) => Navigator.pop(context, 'git'),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              s.get('chatScopeNote'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'localAudit':
        await run(() => startAudit(local: true));
      case 'audit':
        await run(() => startAudit(local: false));
      case 'folder':
        await chooseFolder();
      case 'attach':
        await attach();
      case 'wiki':
        final session = widget.session;
        final scope = session.wikiScope == null
            ? await widget.wikiAuthorization!()
            : null;
        if (mounted && identical(session, widget.session)) {
          session.authorizeWiki(scope);
        }
      case 'git':
        widget.session.setIncludeGit(!widget.session.includeGit);
    }
  }

  Widget _contextButton() {
    final git = widget.session.includeGit;
    final wiki = widget.session.wikiScope != null;
    return Tooltip(
      message: s.get(git ? 'chatContextWithGit' : 'chatContext'),
      child: TextButton.icon(
        key: const ValueKey('chatContext'),
        onPressed: () => run(chooseContext),
        style: TextButton.styleFrom(
          foregroundColor: context.secondaryText,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        icon: const Icon(Icons.add),
        label: LayoutBuilder(
          builder: (context, constraints) {
            final label = Text(
              s.get('chatContextLabel'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            );
            if (!git && !wiki) return label;
            final tokens = [if (git) 'Git', if (wiki) 'Wiki'];
            Widget badge(String value) => Badge(
              backgroundColor: context.foreground,
              textColor: context.surfaceColor,
              label: Text(value),
            );
            if (constraints.maxWidth <
                MediaQuery.textScalerOf(context)
                    .scale(48.0 * (1 + tokens.length))) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final token in tokens)
                    FittedBox(fit: BoxFit.scaleDown, child: badge(token)),
                  label,
                ],
              );
            }
            return Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                badge(tokens.join(' · ')),
                Flexible(child: label),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _prompt(ChatTurn turn) {
    const style = TextStyle(fontWeight: FontWeight.w600);
    final session = widget.session;
    if (!widget.enabled || !session.canRecall(turn)) {
      return SelectableText(turn.request.prompt, style: style);
    }
    Future<void> menu(Offset point) async {
      final overlay =
          Navigator.of(context).overlay!.context.findRenderObject()
              as RenderBox;
      final anchor = overlay.globalToLocal(point);
      final confirmed = await showMenu<bool>(
        context: context,
        position: RelativeRect.fromRect(
          anchor & Size.zero,
          Offset.zero & overlay.size,
        ),
        items: [PopupMenuItem(value: true, child: Text(s.get('chatRecall')))],
      );
      if (confirmed == true &&
          mounted &&
          widget.enabled &&
          identical(widget.session, session) &&
          session.recall(turn)) {
        inputFocus.requestFocus();
      }
    }

    return GestureDetector(
      onSecondaryTapUp: (event) => menu(event.globalPosition),
      onLongPressStart: (event) => menu(event.globalPosition),
      child: Text(turn.request.prompt, style: style),
    );
  }

  Future<void> _copyMessage(String text) async {
    final session = widget.session;
    AppErrorCode? error;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      error = AppErrorCode.clipboardWriteFailed;
    } on MissingPluginException {
      error = AppErrorCode.clipboardWriteFailed;
    }
    if (!mounted || !identical(session, widget.session)) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(error == null ? s.get('chatCopied') : s.error(error)),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _editPrompt(ChatTurn turn) {
    if (widget.session.editPrompt(turn)) inputFocus.requestFocus();
  }

  Widget _messageActions(ChatTurn turn, {required bool user}) {
    final time = turn.startedAt;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (user && time != null)
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                TimeOfDay.fromDateTime(time.toLocal()).format(context),
                style: TextStyle(fontSize: 12, color: context.secondaryText),
              ),
            ),
          ),
        IconButton(
          tooltip: s.get(user ? 'chatCopyMessage' : 'chatCopyReply'),
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          color: context.secondaryText,
          icon: const Icon(Icons.copy_outlined),
          onPressed: () =>
              _copyMessage(user ? turn.request.prompt : turn.response),
        ),
        if (user)
          IconButton(
            tooltip: s.get('chatEditMessage'),
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            color: context.secondaryText,
            icon: const Icon(Icons.edit_outlined),
            onPressed: widget.enabled && widget.session.canEditPrompt
                ? () => _editPrompt(turn)
                : null,
          ),
      ],
    );
  }

  ({String question, List<String> options})? _choices(ChatTurn turn) {
    if (turn.state != ChatTurnState.complete ||
        turn.request.audit != null ||
        turn.reply?.reselectHeading == true ||
        // Resolving a proposal must not turn its reply into a new question.
        turn.reviewableProposals.isNotEmpty ||
        turn.historyProposals.isNotEmpty ||
        turn.reviewableGitProposals.isNotEmpty ||
        turn.reply?.wikiProposal != null) {
      return null;
    }
    if (turn.reply?.headingChoices case final choices?) {
      return (
        question: turn.response,
        options: [
          for (final (index, h) in choices.items.indexed)
            s.headingOption(
              index + 1,
              choices.path,
              [...h.parents, h.title].join(' › '),
              h.line,
            ),
        ],
      );
    }
    final parsed = clarificationChoices(turn.response);
    if (parsed == null || parsed.question.isNotEmpty) return parsed;
    return (question: s.get('chatChoiceQuestion'), options: parsed.options);
  }

  void _answerChoice(ChatTurn turn, ModelConfig model, String answer) {
    if (!widget.enabled ||
        selectedModel?.fingerprint != model.fingerprint ||
        !widget.models.isAuthorized(model)) {
      return;
    }
    run(
      () => widget.session.send(
        model,
        widget.responder,
        effort: selectedEffort(model),
        answer: (turn: turn, text: answer),
      ),
    );
  }

  // Offer a shortcut based on the user's request. Only the picker grants access.
  static final _folderTopic = RegExp(
    r'文件夹|目录(?:操作|工具|相关|权限|管理)|(?:创建|新建|新增|移动|重命名|删除|列出)[^。！？\n]{0,80}目录|\b(?:folders?|director(?:y|ies))\b',
    caseSensitive: false,
  );

  Widget _turn(ChatTurn turn, double width, ModelConfig? activeModel) {
    final request = turn.request;
    final reason = turn.reply?.parentAccessReason;
    // The tool reason can also be the reply text. Show it once, as plain text.
    final response = reason != null && turn.response.trim() == reason.trim()
        ? ''
        : turn.response;
    final choices = activeModel == null || reason != null
        ? null
        : _choices(turn);
    final showChoices =
        activeModel != null &&
        choices != null &&
        choices.options.isNotEmpty &&
        widget.session.canAnswerChoice(turn, activeModel, widget.responder);
    final metadata = TextStyle(fontSize: 12, color: context.secondaryText);
    final userContent = [
      if (request.prompt.isNotEmpty) _prompt(turn),
      if (request.folder case final folder?)
        Text(folderName(folder), style: metadata),
      if (request.paths.isNotEmpty)
        Text(request.paths.join('\n'), style: metadata),
      if (request.audit == null && request.selections.isNotEmpty)
        Text(
          s.get('aiSelectionScope'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ];
    final bounds = BoxConstraints(maxWidth: width * .88);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (userContent.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: ConstrainedBox(
                constraints: bounds,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    PrototypePanel(
                      color: context.panelColor,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: userContent,
                      ),
                    ),
                    if (request.prompt.isNotEmpty)
                      _messageActions(turn, user: true),
                  ],
                ),
              ),
            ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _agentBubble(
                turn,
                bounds,
                response: showChoices ? choices.question : response,
                parentAccess: reason == null
                    ? null
                    : _parentAccess(turn, reason, activeModel),
                showFolderAccess:
                    activeModel != null &&
                    turn.state == ChatTurnState.complete &&
                    request.audit == null &&
                    request.folder == null &&
                    widget.session.folder == null &&
                    !widget.session.sending &&
                    _folderTopic.hasMatch(request.prompt),
                menu: showChoices
                    ? ChatChoiceMenu(
                        key: ObjectKey(turn),
                        options: choices.options,
                        strings: s,
                        onSubmit: (answer) =>
                            _answerChoice(turn, activeModel, answer),
                      )
                    : null,
              ),
              Row(
                children: [
                  if (turn.response.isNotEmpty)
                    _messageActions(turn, user: false),
                  if (turn.state != ChatTurnState.pending &&
                      turn.usage.isNotEmpty)
                    Flexible(
                      child: TurnUsageButton(
                        key: ValueKey(('usage-turn', turn)),
                        turn: turn,
                        session: widget.session,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _parentAccess(ChatTurn turn, String reason, ModelConfig? model) {
    final session = widget.session;
    final parent = session.parentFolder;
    final pending =
        model != null &&
        parent != null &&
        session.canAnswerParentAccess(turn, model, widget.responder);
    final (label, icon) = switch (turn.parentAccessDecision) {
      ParentAccessDecision.granted => (
        'chatExpandAccessGranted',
        Icons.check_circle_outline,
      ),
      ParentAccessDecision.denied => (
        'chatExpandAccessDenied',
        Icons.block_outlined,
      ),
      null when pending => (
        'chatExpandAccessTitle',
        Icons.folder_shared_outlined,
      ),
      null => ('chatExpandAccessExpired', Icons.history),
    };
    final style = Theme.of(context).textTheme;
    void answer(ModelConfig model, {required bool grant}) {
      if (!mounted ||
          !identical(widget.session, session) ||
          !widget.enabled ||
          selectedModel?.fingerprint != model.fingerprint ||
          !widget.models.isAuthorized(model)) {
        return;
      }
      session.answerParentAccess(turn, model, widget.responder, grant: grant);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text(reason),
          Row(
            spacing: 8,
            children: [
              Icon(icon, size: 18, color: context.foreground),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.get(label), style: style.titleSmall),
                ),
              ),
            ],
          ),
          if (pending) ...[
            PrototypePanel(
              color: context.panelColor,
              radius: 10,
              child: Text(
                s.chatExpandAccessPaths(
                  turn.request.folder!,
                  parent.isEmpty ? s.get('chatEntireWorkspace') : parent,
                ),
                style: style.bodyMedium,
              ),
            ),
            Text(s.get('chatExpandAccessPermissions'), style: style.bodySmall),
          ],
          if (pending ||
              model != null &&
                  turn.parentAccessDecision == ParentAccessDecision.granted)
            Text(
              s.get('chatExpandAccessNext'),
              style: style.bodySmall?.copyWith(color: context.secondaryText),
            ),
          if (pending)
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  key: const ValueKey('chatDenyExpandAccess'),
                  onPressed: () => answer(model, grant: false),
                  child: Text(s.get('chatDenyExpandAccess')),
                ),
                FilledButton(
                  key: const ValueKey('chatConfirmExpandAccess'),
                  onPressed: () => answer(model, grant: true),
                  child: Text(s.get('chatConfirmExpandAccess')),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _editCard(ChatTurn turn, AiEditProposal proposal) {
    final path = proposal.snapshot.path;
    final name = path.split('/').last;
    final theme = Theme.of(context);
    final (label, icon) = switch (proposal.state) {
      AiEditProposalState.pending => ('aiReviewPatch', Icons.chevron_right),
      AiEditProposalState.applied => (
        'aiProposalApplied',
        Icons.check_circle_outline,
      ),
      AiEditProposalState.rejected => (
        'aiPatchRejected',
        Icons.cancel_outlined,
      ),
    };
    return TextButton(
      key: ValueKey('review-markdown-$path'),
      onPressed:
          widget.enabled &&
              proposal.pending &&
              widget.reviewPatch != null &&
              widget.session.allowsReview(turn, widget.responder)
          ? () => reviewPatch(proposal)
          : null,
      style: TextButton.styleFrom(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.all(12),
        backgroundColor: context.panelColor,
        disabledBackgroundColor: context.panelColor,
        disabledForegroundColor: context.secondaryText,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: context.ruleColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: theme.textTheme.titleSmall),
          if (path != name)
            Text(
              path,
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.secondaryText,
              ),
            ),
          const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(s.get(label))),
              const SizedBox(width: 4),
              Icon(icon, size: 18),
            ],
          ),
        ],
      ),
    );
  }

  Widget _agentBubble(
    ChatTurn turn,
    BoxConstraints bounds, {
    required String response,
    required Widget? parentAccess,
    required bool showFolderAccess,
    required Widget? menu,
  }) => ConstrainedBox(
    constraints: bounds,
    child: PrototypePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              turn.displayModelName ?? s.auditLocal,
              if (turn.restored &&
                  turn.displayModelApiId != null &&
                  turn.displayModelApiId != turn.displayModelName)
                turn.displayModelApiId!,
            ].join(' · '),
            style: TextStyle(fontSize: 12, color: context.secondaryText),
          ),
          if (turn.reply?.reselectHeading == true)
            Text(s.get('aiReselectHeading')),
          if (turn.reply?.headingChoices case final choices?) ...[
            Text(
              s.get(menu == null ? 'aiHeadingChoices' : 'chatChoiceHeading'),
            ),
            if (menu == null)
              for (final (index, h) in choices.items.indexed)
                Text(
                  s.headingOption(
                    index + 1,
                    choices.path,
                    [...h.parents, h.title].join(' › '),
                    h.line,
                  ),
                ),
            if (choices.more) Text(s.get('aiMoreHeadings')),
          ],
          if (turn.reply?.headingOnlyPath != null)
            Text(
              s.get('aiHeadingOnly'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (turn.request.audit case final audit?)
            AuditPanel(
              turn: turn,
              valid: widget.session.auditValid(turn, widget.responder),
              onContinue:
                  widget.enabled &&
                      !widget.session.sending &&
                      audit.canContinue &&
                      widget.session.auditValid(turn, widget.responder)
                  ? () => run(
                      () => widget.session.continueAudit(
                        turn,
                        widget.responder,
                        autoContinue: false,
                      ),
                    )
                  : null,
              onAutoContinue:
                  !audit.local &&
                      widget.enabled &&
                      !widget.session.sending &&
                      audit.canContinue &&
                      widget.session.auditValid(turn, widget.responder)
                  ? () => run(
                      () => widget.session.continueAudit(
                        turn,
                        widget.responder,
                        autoContinue: true,
                      ),
                    )
                  : null,
            ),
          if (response.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: ChatReplyView(
                key: ObjectKey(turn),
                text: response,
                prompt: turn.request.prompt,
                strings: s,
                enabled:
                    turn.state == ChatTurnState.complete &&
                    (turn.request.paths.isNotEmpty ||
                        turn.request.folder != null),
                render: (value) => MarkdownBody(
                  data: value,
                  selectable: true,
                  styleSheet: MarkdownStyleSheet(
                    a: TextStyle(
                      color: context.foreground,
                      decoration: TextDecoration.underline,
                    ),
                    blockquoteDecoration: BoxDecoration(
                      color: context.panelColor,
                      border: Border(
                        left: BorderSide(color: context.ruleColor, width: 3),
                      ),
                    ),
                    codeblockDecoration: BoxDecoration(
                      color: context.panelColor,
                      borderRadius: BorderRadius.all(Radius.circular(8)),
                    ),
                    tableCellsPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                  ),
                  // Model output must not load a local file or make a request.
                  imageBuilder: (_, _, alt) => Text(
                    alt == null || alt.isEmpty
                        ? s.get('chatImagePlaceholder')
                        : alt,
                    style: TextStyle(color: context.secondaryText),
                  ),
                ),
              ),
            ),
          ?menu,
          ?parentAccess,
          if (showFolderAccess) ...[
            const Divider(),
            Text(
              s.get('chatFolderAccessHint'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            TextButton.icon(
              key: const ValueKey('chatChooseParentFolder'),
              onPressed: () => run(chooseFolder),
              icon: const Icon(Icons.folder_open_outlined, size: 18),
              label: Text(s.get('chatFolder')),
            ),
          ],
          if (turn.state == ChatTurnState.pending) ...[
            const LinearProgressIndicator(),
            Text(
              s.get(switch (turn.progress) {
                AgentProgress.reading => 'agentReading',
                AgentProgress.inspectingGit => 'agentGit',
                AgentProgress.preparingReview => 'agentReview',
                AgentProgress.usingTool => 'agentTool',
                AgentProgress.continuing => 'agentContinue',
                AgentProgress.repairing => 'agentRepair',
                AgentProgress.finishing => 'agentFinish',
                null =>
                  turn.compressed
                      ? 'chatCompressed'
                      : turn.response.isEmpty
                      ? 'chatSending'
                      : 'chatStreaming',
              }),
            ),
          ],
          if (turn.state == ChatTurnState.cancelled)
            Text(s.get('chatCancelled')),
          if (turn.state == ChatTurnState.interrupted)
            Text(s.get('chatHistoryInterrupted')),
          for (final proposal in turn.historyProposals)
            if (!(proposal.kind == HistoryProposalKind.markdown &&
                proposal.path != null &&
                turn.reviewableProposals.any(
                  (live) => live.snapshot.path == proposal.path,
                )))
              Text(
                s.get(switch ((proposal.kind, proposal.state)) {
                      (
                        HistoryProposalKind.markdown,
                        AiEditProposalState.rejected,
                      ) =>
                        'aiPatchRejected',
                      (
                        HistoryProposalKind.markdown,
                        AiEditProposalState.applied,
                      ) =>
                        'aiProposalApplied',
                      (HistoryProposalKind.git, AiEditProposalState.applied) =>
                        'aiGitApplied',
                      (HistoryProposalKind.wiki, AiEditProposalState.applied) =>
                        'wikiApplied',
                      _ => 'chatHistoryRegenerate',
                    }) +
                    (proposal.path == null ? '' : ' · ${proposal.path}'),
              ),
          if (turn.state != ChatTurnState.pending)
            for (final entry in turn.unreadRanges.entries)
              for (final range in entry.value)
                Text(
                  '${entry.key} · ${s.auditUnread(s.auditRange(MaterialLocalizations.of(context).formatDecimal(range.$1), MaterialLocalizations.of(context).formatDecimal(range.$2)))}',
                ),
          if (turn.state == ChatTurnState.failed)
            Text(
              turn.error == AppErrorCode.aiToolProtocol
                  ? s.toolProtocolGap(
                      turn.lastReadPage,
                      turn.request.folderPaths.firstOrNull ??
                          turn.request.paths.firstOrNull,
                    )
                  : s.replyError(turn.error!, turn.streamFormat),
            ),
          if (turn.interruptedAfterFileChange) Text(s.get('chatFilesChanged')),
          if (s.toolProtocolMissing(turn.unverifiedToolPaths) case final gaps
              when gaps.isNotEmpty)
            Text(gaps),
          if (turn.reply?.proposalError != null)
            Text(s.error(turn.reply!.proposalError!)),
          if (turn.reviewableProposals.any((p) => p.pending) &&
              !widget.session.allowsReview(turn, widget.responder))
            Text(s.get('chatScopeExpired')),
          if (turn.reviewableProposals.where((p) => p.pending).length >= 2 &&
              widget.reviewBatchPatches != null)
            OutlinedButton.icon(
              key: ValueKey('review-batch-${turn.attempt}'),
              onPressed:
                  !widget.enabled ||
                      !widget.session.allowsReview(turn, widget.responder)
                  ? null
                  : () => run(() => widget.reviewBatchPatches!(turn)),
              icon: const Icon(Icons.checklist, size: 18),
              label: Text(s.get('aiBatchReview')),
            ),
          for (final proposal in turn.reviewableProposals)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _editCard(turn, proposal),
            ),
          if (turn.reply?.wikiProposal case final wiki?)
            TextButton(
              onPressed:
                  !widget.enabled ||
                      wiki.applied ||
                      !widget.session.allowsReview(turn, widget.responder) ||
                      wiki.scope != widget.session.wikiScope ||
                      widget.reviewWiki == null
                  ? null
                  : () => run(() => widget.reviewWiki!(wiki)),
              child: Text(s.get(wiki.applied ? 'wikiApplied' : 'wikiReview')),
            ),
          for (final proposal in turn.reviewableGitProposals)
            TextButton(
              onPressed:
                  !widget.enabled ||
                      proposal.applied ||
                      widget.reviewGit == null ||
                      !widget.session.allowsReview(turn, widget.responder)
                  ? null
                  : () => run(() => widget.reviewGit!(proposal)),
              child: Text(
                s
                    .get(
                      proposal.applied
                          ? 'aiGitApplied'
                          : proposal.kind == AiGitProposalKind.stage
                          ? 'aiStageReview'
                          : 'aiCommitReview',
                    )
                    .replaceAll('{path}', proposal.path ?? ''),
              ),
            ),
          if (turn.request.audit == null &&
              (turn.interruptedAfterFileChange ||
                  (turn.state == ChatTurnState.failed &&
                      (turn.error == AppErrorCode.modelOutputLimit ||
                          turn.error == AppErrorCode.modelStreamInterrupted))))
            TextButton(
              onPressed: widget.enabled && widget.session.canEditPrompt
                  ? () => _editPrompt(turn)
                  : null,
              child: Text(s.get('chatEditRequest')),
            )
          else if (!turn.restored &&
              turn.request.audit == null &&
              widget.session.isLatestAttempt(turn) &&
              turn.retryable)
            if (!widget.session.sending &&
                !widget.session.canRetry(turn, widget.responder))
              Text(s.get('chatScopeExpired'))
            else
              TextButton(
                onPressed: !widget.enabled || widget.session.sending
                    ? null
                    : () => run(
                        () => widget.session.retry(turn, widget.responder),
                      ),
                child: Text(s.get('chatRetry')),
              ),
        ],
      ),
    ),
  );
}
