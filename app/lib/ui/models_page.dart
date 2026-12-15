import 'dart:io';

import 'package:flutter/material.dart';

import '../ai/chat_session.dart';
import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../models/model_registry.dart';
import 'prototype_widgets.dart';
import 'chatgpt_sign_in_dialog.dart';
import 'token_usage_view.dart';

class ModelsPage extends StatefulWidget {
  const ModelsPage({
    super.key,
    required this.registry,
    this.sessions = const [],
  });
  final ModelRegistry registry;

  /// Borrowed local conversations, including retained history.
  final List<ChatSession> sessions;
  @override
  State<ModelsPage> createState() => _ModelsPageState();
}

class _ModelsPageState extends State<ModelsPage> {
  bool busy = false;
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.error(
                e is AppError ? e.code : AppErrorCode.preferencesStorageFailed,
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit([ModelConfig? config]) async {
    await showPanelDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ModelForm(config: config, save: widget.registry.put),
    );
  }

  Future<void> presets() async {
    final connect = await showActionPanel<Future<void> Function()>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get('connect')),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (Platform.isWindows || Platform.isAndroid)
                  ListTile(
                    title: Text(s.get('chatGptSubscription')),
                    onTap: () => Navigator.pop(context, () => signIn()),
                  ),
                for (final p in ModelProvider.values.where(
                  (p) => p != ModelProvider.custom,
                ))
                  ListTile(
                    title: Text(
                      p == ModelProvider.openai ? s.get('chatGptApi') : p.label,
                    ),
                    onTap: () => Navigator.pop(context, () => connectPreset(p)),
                  ),
              ],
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
    if (mounted) await connect?.call();
  }

  Future<void> connectPreset(ModelProvider provider) async {
    final id = await widget.registry.addPreset(provider);
    if (!mounted) return;
    final config = widget.registry.value.models.firstWhere((m) => m.id == id);
    await authorize(config);
  }

  Future<void> remove(ModelConfig config) async {
    final confirmed = await showPanelDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        content: Text(
          s.get('modelDeletePrompt').replaceAll('{name}', config.name),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.get('delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) await widget.registry.remove(config.id);
  }

  Future<void> authorize(ModelConfig config) => config.chatGptSubscription
      ? signIn(config: config)
      : showPanelDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ModelAuthorizationDialog(
            registry: widget.registry,
            config: config,
          ),
        );

  Future<void> signIn({ModelConfig? config}) => showPanelDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        ChatGptSignInDialog(registry: widget.registry, config: config),
  );

  Future<bool> ensureAuthorized(ModelConfig config) async {
    if (!widget.registry.isAuthorized(config)) {
      await authorize(config);
    }
    return mounted && widget.registry.isAuthorized(config);
  }

  Future<void> refreshCatalog(ModelConfig config) async {
    if (config.chatGptSubscription && !widget.registry.isAuthorized(config)) {
      await signIn(config: config);
      return;
    }
    if (!await ensureAuthorized(config)) return;
    final entries = await widget.registry.refreshCatalog(config);
    if (mounted && entries.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s.get('catalogEmpty'))));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.registry,
    builder: (_, _) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (busy) const LinearProgressIndicator(),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton.icon(
              key: const ValueKey('usage-summary'),
              onPressed: () => showTokenUsage(context, widget.sessions),
              icon: const Icon(Icons.bar_chart_outlined),
              label: Text(s.get('usageSummary')),
            ),
            TextButton(
              onPressed: busy ? null : () => run(edit),
              child: Text(s.get('manualAdd')),
            ),
            FilledButton.icon(
              onPressed: busy ? null : () => run(presets),
              icon: const Icon(Icons.add),
              label: Text(s.get('connect')),
            ),
          ],
        ),
        if (widget.registry.value.models.isEmpty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(s.get('modelsEmpty'), textAlign: TextAlign.center),
          ),
        for (final config in widget.registry.value.models)
          Padding(
            key: ValueKey(config.id),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: PrototypePanel(
              padding: EdgeInsets.zero,
              child: ExpansionTile(
                key: PageStorageKey(config.id),
                shape: const Border(),
                title: Text(
                  config.chatGptSubscription
                      ? '${s.get('chatGptSubscription')} · ${config.id.substring(6, 14)}'
                      : config.provider == ModelProvider.custom
                      ? s.get('chatCustomProvider')
                      : config.provider == ModelProvider.openai
                      ? s.get('chatGptApi')
                      : config.provider.label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(_modelName(config)),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.registry.catalogFor(config).isNotEmpty)
                    DropdownButton<String>(
                      key: ValueKey('catalog:${config.id}'),
                      dropdownColor: Colors.white,
                      selectedItemBuilder: (_) => [
                        for (final entry in widget.registry.catalogFor(config))
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              entry.name == entry.id
                                  ? entry.id
                                  : '${entry.name} · ${entry.id}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      hint: Text(s.get('chatChooseModel')),
                      isExpanded: true,
                      value:
                          widget.registry
                              .catalogFor(config)
                              .any((e) => e.id == config.model)
                          ? config.model
                          : null,
                      items: [
                        for (final entry in widget.registry.catalogFor(config))
                          DropdownMenuItem(
                            value: entry.id,
                            child: Text(
                              entry.name == entry.id
                                  ? entry.id
                                  : '${entry.name} · ${entry.id}',
                              style: const TextStyle(color: ink),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: busy
                          ? null
                          : (id) => run(() {
                              final entry = widget.registry
                                  .catalogFor(config)
                                  .firstWhere((e) => e.id == id);
                              return widget.registry.put(
                                config.withModel(entry.id, entry.name),
                              );
                            }),
                    ),
                  SelectableText(
                    config.endpoint,
                    key: const PageStorageKey('endpoint'),
                    style: TextStyle(
                      fontSize: 12,
                      color: context.secondaryText,
                    ),
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(_verificationText(config)),
                  ),
                  if (widget.registry.hasSavedCredential(config))
                    Text(
                      s.get(
                        widget.registry.isAuthorized(config)
                            ? 'modelRememberedCredential'
                            : 'modelSavedCredential',
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.secondaryText,
                      ),
                    ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      TextButton(
                        onPressed:
                            busy ||
                                widget.registry.value.defaultModel == config.id
                            ? null
                            : () => run(
                                () => widget.registry.setDefault(config.id),
                              ),
                        child: Text(
                          s.get(
                            widget.registry.value.defaultModel == config.id
                                ? 'modelDefault'
                                : 'modelSetDefault',
                          ),
                        ),
                      ),
                      if (!config.chatGptSubscription)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => run(() => edit(config)),
                          child: Text(s.get('modelEdit')),
                        ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(() => refreshCatalog(config)),
                        child: Text(
                          s.get(
                            !widget.registry.isAuthorized(config)
                                ? 'catalogConnect'
                                : 'catalogRefresh',
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => authorize(config),
                        child: Text(s.get('modelAuthorize')),
                      ),
                      if (config.chatGptSubscription &&
                          widget.registry.isAuthorized(config))
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => run(() async {
                                  final confirmed = await widget.registry
                                      .signOutChatGpt(config);
                                  if (!confirmed && mounted) {
                                    ScaffoldMessenger.of(this.context)
                                        .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              s.get('chatGptRevokeUnconfirmed'),
                                            ),
                                          ),
                                        );
                                  }
                                }),
                          child: Text(s.get('chatGptSignOut')),
                        ),
                      TextButton(
                        onPressed:
                            busy ||
                                widget.registry.verification(config)?.pending ==
                                    true
                            ? null
                            : () => run(() async {
                                if (await ensureAuthorized(config)) {
                                  final current = widget.registry.value.models
                                      .firstWhere(
                                        (item) => item.id == config.id,
                                      );
                                  await widget.registry.verify(current);
                                }
                              }),
                        child: Text(s.get('modelVerify')),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(() => remove(config)),
                        child: Text(s.get('delete')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  String _modelName(ModelConfig config) {
    final name = widget.registry.metadata(config).name;
    return name == config.provider.label ? config.model : name;
  }

  String _verificationText(ModelConfig config) {
    final check = widget.registry.verification(config);
    if (check == null) {
      return s.get('model_${widget.registry.connection(config).name}');
    }
    if (check.pending) return s.get('modelVerifying');
    if (check.error case final error?) {
      return s.replyError(error, check.streamFormat);
    }
    final identity = check.identity!;
    final id = identity.model;
    if (id == null) return s.get('modelIdMissing');
    if (id != config.model) {
      return s
          .get('modelIdMismatch')
          .replaceAll('{expected}', config.model)
          .replaceAll('{actual}', id);
    }
    final matched = s.get('modelIdMatched').replaceAll('{id}', id);
    final fingerprint = identity.fingerprint;
    if (fingerprint == null) {
      return '$matched\n${s.get('modelFingerprintMissing')}';
    }
    final previous = check.previousFingerprint;
    final label = previous == null
        ? 'modelFingerprintFirst'
        : previous == fingerprint
        ? 'modelFingerprintMatched'
        : 'modelFingerprintChanged';
    return '$matched\n${s.get(label).replaceAll('{previous}', previous ?? '').replaceAll('{value}', fingerprint)}';
  }
}

class _ModelForm extends StatefulWidget {
  const _ModelForm({this.config, required this.save});
  final ModelConfig? config;
  final Future<void> Function(ModelConfig) save;
  @override
  State<_ModelForm> createState() => _ModelFormState();
}

class _ModelFormState extends State<_ModelForm> {
  late final name = TextEditingController(text: widget.config?.name);
  late final model = TextEditingController(text: widget.config?.model);
  late final endpoint = TextEditingController(text: widget.config?.endpoint);
  late ModelProtocol protocol =
      widget.config?.protocol ?? ModelProtocol.chatCompletions;
  AppErrorCode? error;
  bool saving = false;
  late final id = widget.config?.id ?? ModelConfig.newId();
  @override
  void dispose() {
    name.dispose();
    model.dispose();
    endpoint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    return PopScope(
      canPop: !saving,
      child: AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get(widget.config == null ? 'manualAdd' : 'modelEdit')),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (key, controller) in [
                  ('modelName', name),
                  ('modelId', model),
                  ('modelEndpoint', endpoint),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: TextField(
                      key: ValueKey(key),
                      controller: controller,
                      enabled: !saving,
                      autocorrect: false,
                      decoration: InputDecoration(labelText: s.get(key)),
                      maxLength: key == 'modelName'
                          ? 120
                          : (key == 'modelId' ? 256 : 1024),
                    ),
                  ),
                DropdownButtonFormField<ModelProtocol>(
                  initialValue: protocol,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: s.get('modelProtocol'),
                  ),
                  items: [
                    for (final value in ModelProtocol.values)
                      DropdownMenuItem(
                        value: value,
                        child: Text(
                          value.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: saving
                      ? null
                      : (value) => setState(() => protocol = value!),
                ),
                Text(s.get('modelEndpointNote')),
                if (saving) const LinearProgressIndicator(),
                if (error != null)
                  Text(
                    s.error(error!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    setState(() {
                      saving = true;
                      error = null;
                    });
                    try {
                      await widget.save(
                        ModelConfig(
                          id: id,
                          provider:
                              widget.config?.provider ?? ModelProvider.custom,
                          name: name.text,
                          model: model.text,
                          endpoint: endpoint.text,
                          protocol: protocol,
                        ),
                      );
                      if (context.mounted) Navigator.pop(context);
                    } catch (e, stack) {
                      if (mounted) {
                        DiagnosticScope.recordAction(this.context, e, stack);
                        setState(
                          () => error = e is AppError
                              ? e.code
                              : AppErrorCode.preferencesStorageFailed,
                        );
                      }
                    } finally {
                      if (mounted) setState(() => saving = false);
                    }
                  },
            child: Text(s.get('save')),
          ),
        ],
      ),
    );
  }
}

class ModelAuthorizationDialog extends StatefulWidget {
  const ModelAuthorizationDialog({
    super.key,
    required this.registry,
    required this.config,
  });
  final ModelRegistry registry;
  final ModelConfig config;
  @override
  State<ModelAuthorizationDialog> createState() =>
      _ModelAuthorizationDialogState();
}

class _ModelAuthorizationDialogState extends State<ModelAuthorizationDialog> {
  final keyInput = TextEditingController();
  late bool remember = widget.registry.hasSavedCredential(widget.config);
  bool busy = false;
  AppErrorCode? error;
  @override
  void dispose() {
    keyInput.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      if (mounted) Navigator.pop(context);
    } catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        setState(
          () => error = e is AppError
              ? e.code
              : AppErrorCode.credentialStorageUnavailable,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(s.get('modelAuthorize')),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.config.provider == ModelProvider.openai
                      ? s.get('chatGptApi')
                      : widget.config.name,
                ),
                SelectableText(widget.config.endpoint),
                if (widget.config.provider != ModelProvider.custom)
                  Text(s.get('provider_${widget.config.provider.wire}')),
                Text(s.get('modelPersonalKey')),
                TextField(
                  key: const ValueKey('modelApiKey'),
                  autofocus: true,
                  controller: keyInput,
                  enabled: !busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(labelText: s.get('modelApiKey')),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: remember,
                  title: Text(s.get('rememberCredential')),
                  onChanged: busy ? null : (v) => setState(() => remember = v!),
                ),
                if (error != null)
                  Text(
                    s.error(error!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (busy) const LinearProgressIndicator(),
                if (widget.registry.hasSavedCredential(widget.config))
                  Wrap(
                    children: [
                      if (widget.registry.canLoadSavedCredential(widget.config))
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => run(
                                  () => widget.registry.loadCredential(
                                    widget.config,
                                  ),
                                ),
                          child: Text(s.get('loadCredential')),
                        ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(
                                () => widget.registry.forgetCredential(
                                  widget.config,
                                ),
                              ),
                        child: Text(s.get('deleteCredential')),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () => run(
                    () => widget.registry.authorize(
                      widget.config,
                      keyInput.text.trim(),
                      remember: remember,
                    ),
                  ),
            child: Text(s.get('confirm')),
          ),
        ],
      ),
    );
  }
}
