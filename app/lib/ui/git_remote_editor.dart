part of 'git_remote_settings.dart';

/// One draft for either configuring an existing remote or importing a project.
/// Only the save action changes the repository or persists a binding.
class GitRemoteEditor extends StatefulWidget {
  const GitRemoteEditor({
    super.key,
    required this.session,
    this.settings,
    this.resume = false,
    this.names = const {},
    this.previous,
    this.error,
  });
  final GitRemoteSession session;
  final GitRemoteSettings? settings;
  final bool resume;
  final Set<String> names;
  final GitCloneRequest? previous;
  final AppErrorCode? error;
  @override
  State<GitRemoteEditor> createState() => _GitRemoteEditorState();
}

class _GitRemoteEditorState extends State<GitRemoteEditor> {
  final _url = TextEditingController();
  final _pushUrl = TextEditingController();
  final _name = TextEditingController();
  final _choices = <String, _Choice>{};
  GitRemoteInfo? _selected;
  bool _busy = false;
  bool _tested = false;
  bool _named = false;
  bool _bindingFailed = false;
  String? _rejected;
  AppErrorCode? _error;
  Strings get s => _strings(context);
  GitDiffPalette get colors => GitDiffPalette.of(context);
  GitRemoteSession get session => widget.session;
  GitAccounts get accounts => session.accounts;
  bool get clone => widget.settings == null;
  String get remote => _selected?.name ?? 'origin';
  String get url => _url.text.trim();
  String get push => _pushUrl.text.trim();
  bool get separate => push.isNotEmpty && push != url;

  @override
  void initState() {
    super.initState();
    final settings = widget.settings;
    if (settings != null) {
      _select(
        settings.selected ??
            settings.remotes.where((r) => r.name == 'origin').firstOrNull ??
            settings.remotes.firstOrNull,
      );
    } else if (widget.previous case final previous?) {
      _url.text = previous.url;
      _choices[previous.url] = (accountId: previous.accountId);
      _name.text = previous.name;
      _named = true;
      _error = widget.error;
      if (_error == AppErrorCode.remoteAuthenticationFailed) {
        _rejected = previous.url;
      }
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _pushUrl.dispose();
    _name.dispose();
    super.dispose();
  }

  void _reset() {
    _tested = false;
    _rejected = null;
    _error = null;
  }

  void _select(GitRemoteInfo? info) {
    _selected = info;
    _url.text = info?.url ?? '';
    _pushUrl.text = info?.separatePushUrl == true ? info!.pushUrl : '';
    _choices.clear();
    _reset();
  }

  void _changed(String value) => setState(() {
    _reset();
    _choices.removeWhere((key, _) => key != url && key != push);
    if (clone && !_named) {
      _name.text = url
          .replaceFirst(RegExp(r'/+$'), '')
          .split(RegExp('[/:]'))
          .last
          .replaceFirst(RegExp(r'\.git$'), '');
    }
  });

  GitBinding? _link(String endpoint) =>
      clone ? null : session.binding(remote, endpoint);

  _Choice? _confirmed(RemoteAddress address) {
    if (address.protocol == RemoteProtocol.http) return (accountId: null);
    final choice = _choices[address.url];
    if (choice != null) return choice;
    final link = _link(address.url);
    if (link == null || link.invalid) return null;
    return (accountId: link.accountId);
  }

  Future<_Choice?> _pick(String endpoint, _Choice? selected) async {
    final result = await Navigator.of(context).push<_Choice>(
      MaterialPageRoute(
        builder: (_) => GitAccountPicker(
          accounts: accounts,
          projectLabel: session.projectLabel,
          url: endpoint,
          selectedId: selected == null ? null : selected.accountId ?? '',
        ),
      ),
    );
    if (mounted && result != null) {
      setState(() {
        _choices[endpoint] = result;
        _reset();
      });
    }
    return result;
  }

  Future<void> _manage() async {
    await session.manage(context);
    if (mounted) {
      setState(() {
        _choices.removeWhere(
          (url, choice) =>
              choice.accountId != null &&
              !accounts.candidates(url).any((a) => a.id == choice.accountId),
        );
        _reset();
      });
    }
  }

  Future<void> _update(GitAccount account) async {
    final updated = await Navigator.of(context).push<GitAccount>(
      MaterialPageRoute(
        builder: (_) => GitAccountEditor(
          accounts: accounts,
          projectLabel: session.projectLabel,
          account: account,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {
      if (updated != null) _reset();
      _choices.removeWhere(
        (_, choice) =>
            choice.accountId != null &&
            session.account(choice.accountId) == null,
      );
    });
  }

  Future<void> _switchRemote() async {
    final chosen = await Navigator.of(context).push<GitRemoteInfo>(
      MaterialPageRoute(
        builder: (context) => GitAccountFrame(
          title: s.get('gitChooseRemote'),
          children: [
            _note(s.get('gitSwitchHint')),
            GitAccountCard(
              children: [
                for (final info in widget.settings!.remotes) ...[
                  ListTile(
                    leading: const Icon(Icons.cloud_outlined),
                    title: Text(session.description(s, info)),
                    subtitle: Text(
                      info.url.isEmpty
                          ? s.error(AppErrorCode.invalidRemoteUrl)
                          : GitAccounts.hostFor(info.url),
                    ),
                    trailing: info == _selected
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(info),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
    if (mounted && chosen != null && chosen != _selected) {
      setState(() => _select(chosen));
    }
  }

  Future<void> _submit({bool test = false}) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final name = _name.text.trim();
    if (!test &&
        clone &&
        (!DocumentStore.validRelativePath(name) ||
            name.contains('/') ||
            widget.names.any((n) => n.toLowerCase() == name.toLowerCase()))) {
      setState(() => _error = AppErrorCode.invalidInput);
      return;
    }
    final endpoints = [url, if (separate) push];
    final selections = <String, String?>{};
    try {
      for (final endpoint in endpoints) {
        final address = RemoteAddress.parse(endpoint);
        var choice = _confirmed(address);
        if (choice == null) {
          final matches = accounts.candidates(endpoint);
          // The labelled save/clone action confirms the visible suggestion.
          // A connection test must never transmit an implicit suggestion.
          choice =
              !test && matches.length == 1 && _link(endpoint)?.invalid != true
              ? (accountId: matches.single.id)
              : await _pick(endpoint, null);
          if (choice == null || !mounted) return;
        }
        selections[endpoint] = choice.accountId;
      }
      if (clone && !test) {
        Navigator.of(context)
            .pop((name: name, url: url, accountId: selections[url]));
        return;
      }
      setState(() {
        _busy = true;
        _reset();
      });
      if (test) {
        for (final endpoint in endpoints) {
          final access = await accounts.selectedAccess(
            endpoint,
            selections[endpoint],
          );
          try {
            await RemoteRepositoryService.testConnection(endpoint, access);
          } on AppError catch (error) {
            final link = _link(endpoint);
            if (error.code == AppErrorCode.remoteAuthenticationFailed) {
              _rejected = endpoint;
              if (link != null && link.accountId == selections[endpoint]) {
                await accounts.markInvalid(link);
              }
            }
            rethrow;
          }
        }
        if (mounted) setState(() => _tested = true);
      } else {
        await session.remote.saveSettings(
          widget.settings!,
          name: remote,
          url: url,
          pushUrl: push,
        );
        // Git configuration and the app-private catalog have different
        // lifetimes. Report a partial save and require a fresh snapshot.
        _bindingFailed = true;
        await accounts.bindAll(
          session.project,
          remote,
          selections,
          removeUrls: [
            if (_selected case final info?) ...[info.url, info.pushUrl],
          ],
        );
        _bindingFailed = false;
        if (mounted) Navigator.of(context).pop(true);
      }
    } catch (error, stack) {
      if (!mounted) return;
      DiagnosticScope.recordAction(context, error, stack);
      setState(
        () => _error = error is AppError ? error.code : AppErrorCode.gitFailed,
      );
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 10, 6, 14),
    child: Text(text, style: TextStyle(color: colors.secondary, height: 1.45)),
  );

  Widget _heading(String text, [Widget? action]) => Padding(
    padding: const EdgeInsets.fromLTRB(5, 12, 2, 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15,
              color: colors.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );

  Widget _access(String endpoint, String? original) {
    final RemoteAddress address;
    try {
      address = RemoteAddress.parse(endpoint);
    } on AppError {
      return _note(s.error(AppErrorCode.invalidRemoteUrl));
    }
    final http = address.protocol == RemoteProtocol.http;
    final matches = accounts.candidates(address.url);
    final choice = _confirmed(address);
    final invalid = choice == null && _link(endpoint)?.invalid == true;
    final suggested = !invalid && choice == null && matches.length == 1;
    final account = suggested
        ? matches.single
        : session.account(choice?.accountId);
    final rejected = invalid || endpoint == _rejected
        ? session.account(choice?.accountId ?? _link(endpoint)?.accountId)
        : null;
    final anon = choice != null && choice.accountId == null;
    final title = invalid
        ? s.get('gitBindingInvalid')
        : account?.name ??
              (anon
                  ? s.gitAccountAnonymous
                  : matches.isEmpty
                  ? s.gitAccountAdd
                  : s.gitAccountPick);
    final subtitle = http
        ? s.get('httpAnonymous')
        : invalid
        ? s.get('gitUpdateAuth')
        : account != null
        ? '${account.user} · ${account.protocol.name.toUpperCase()}'
        : anon
        ? s.get('gitAnonymousHint')
        : matches.isEmpty
        ? s.get('gitNoMatches')
        : s.gitAccountMatches(
            matches.length,
            MaterialLocalizations.of(context).formatDecimal(matches.length),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GitAccountCard(
          children: [
            ListTile(
              key: ValueKey(
                endpoint == url
                    ? 'remote-fetch-account'
                    : 'remote-push-account',
              ),
              title: Text(
                title,
                style: TextStyle(
                  color: invalid ? colors.red : colors.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(subtitle),
              leading: Icon(
                http
                    ? Icons.lock_open
                    : account == null
                    ? Icons.key
                    : Icons.person_outline,
              ),
              trailing: http ? null : const Icon(Icons.chevron_right),
              onTap: http ? null : () => _pick(endpoint, choice),
            ),
            if (rejected != null)
              TextButton.icon(
                onPressed: () => _update(rejected),
                icon: const Icon(Icons.edit_outlined),
                label: Text('${s.get("gitUpdateAuth")} · ${rejected.name}'),
              ),
          ],
        ),
        if (!http)
          _note(
            s.get(
              suggested
                  ? 'gitSuggested'
                  : original != null && endpoint != original
                  ? 'gitEndpointChanged'
                  : clone
                  ? 'gitLinkedOnClone'
                  : 'gitAutoAccess',
            ),
          ),
      ],
    );
  }

  Widget _field(
    TextEditingController controller,
    String key, {
    bool address = true,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    child: TextField(
      key: ValueKey(key),
      controller: controller,
      readOnly: _busy,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: address ? TextInputType.url : TextInputType.text,
      minLines: address ? 2 : 1,
      maxLines: address ? 4 : 1,
      onChanged: address
          ? _changed
          : (_) => setState(() {
              _named = true;
              _reset();
            }),
      decoration: InputDecoration(
        label: Text(s.get(key), maxLines: 2),
        border: InputBorder.none,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        hintText: key == 'remoteUrl'
            ? 'https://example.com/team/project.git'
            : null,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final error = _error;
    return GitAccountFrame(
      title: s.get(clone ? 'gitClone' : 'gitRemoteSettings'),
      busy: _busy,
      footer: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_bindingFailed || error != null || _tested)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _bindingFailed
                      ? s.get('gitRemoteUnbound')
                      : error == null
                      ? s.get('gitTestOK')
                      : clone && error == AppErrorCode.invalidInput
                      ? s.get('gitProjectNameError')
                      : s.error(error),
                  style: TextStyle(
                    color: !_bindingFailed && error == null
                        ? colors.green
                        : colors.red,
                  ),
                ),
              ),
            ),
          Row(
            children: [
              Flexible(
                fit: FlexFit.tight,
                child: OutlinedButton.icon(
                  key: const ValueKey('remote-test'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _busy ? null : () => _submit(test: true),
                  icon: const Icon(Icons.link),
                  label: Text(s.get('gitTest'), textAlign: TextAlign.center),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('remote-save'),
                  onPressed: _busy || _bindingFailed ? null : _submit,
                  child: Text(
                    s.get(
                      clone
                          ? 'gitCloneStart'
                          : widget.resume
                          ? 'gitSaveContinue'
                          : 'gitSaveRemote',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      children: [
        if (settings != null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  s.gitProjectCaption(session.projectLabel(session.project)),
                  style: TextStyle(color: colors.secondary),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const ValueKey('remote-switch'),
                onPressed: settings.remotes.isEmpty ? null : _switchRemote,
                icon: const Icon(Icons.swap_horiz),
                label: Text(s.get('gitChooseRemote')),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.remoteSwitch,
                  foregroundColor: colors.onRemoteSwitch,
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GitAccountCard(
            children: [
              ListTile(
                leading: const Icon(Icons.account_tree_outlined),
                title: Text(remote),
                subtitle: Text(s.gitBranchCaption(settings.branch)),
                trailing: settings.current == remote
                    ? Text(
                        s.get('gitCurrentRemote'),
                        style: TextStyle(color: colors.muted, fontSize: 12),
                      )
                    : null,
                onTap: settings.remotes.isEmpty ? null : _switchRemote,
              ),
            ],
          ),
        ],
        _heading(s.get(clone ? 'gitProjectInfo' : 'gitRemoteAddress')),
        GitAccountCard(
          children: [
            _field(_url, 'remoteUrl'),
            if (_selected?.separatePushUrl == true) ...[
              Divider(height: 1, color: colors.rule),
              _field(_pushUrl, 'gitPushAddress'),
            ],
            if (clone) ...[
              Divider(height: 1, color: colors.rule),
              _field(_name, 'gitProjectName', address: false),
            ],
          ],
        ),
        _heading(
          s.get('gitAccess'),
          TextButton(
            onPressed: _manage,
            child: Text(s.get('gitManageAccounts')),
          ),
        ),
        _access(url, _selected?.url),
        if (separate) ...[
          _heading(s.get('gitPushAccess')),
          _access(push, _selected?.pushUrl),
        ],
      ],
    );
  }
}
