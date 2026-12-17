import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import '../credentials/git_accounts.dart';
import '../files/platform_files.dart';
import '../git/remote_access.dart';
import '../l10n/git_accounts_strings.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

Strings _strings(BuildContext context) =>
    Strings(Localizations.localeOf(context).languageCode == 'zh');

class GitAccountFrame extends StatelessWidget {
  const GitAccountFrame({
    super.key,
    required this.title,
    required this.children,
    this.footer,
    this.busy = false,
  });
  final String title;
  final List<Widget> children;
  final Widget? footer;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final gutter = MediaQuery.sizeOf(context).width <= 365 ? 12.0 : 18.0;
    Widget panel(Widget child) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: child,
      ),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: colors.page,
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: busy,
            child: Column(
              children: [
                Material(
                  color: colors.paper,
                  child: panel(
                    SizedBox(
                      height: 62,
                      child: Row(
                        children: [
                          const SizedBox(width: 4),
                          BackButton(color: colors.ink),
                          Expanded(
                            child: Text(
                              title,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 21,
                                color: colors.ink,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (busy)
                  const LinearProgressIndicator(minHeight: 2)
                else
                  Divider(height: 1, color: colors.rule),
                Expanded(
                  child: panel(
                    SingleChildScrollView(
                      padding: EdgeInsets.all(gutter),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children,
                      ),
                    ),
                  ),
                ),
                if (footer != null) ...[
                  Divider(height: 1, color: colors.rule),
                  Material(
                    color: colors.paper,
                    child: panel(
                      Padding(
                        padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 14),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: 48,
                            minWidth: double.infinity,
                          ),
                          child: FilledButtonTheme(
                            data: FilledButtonThemeData(
                              style: FilledButton.styleFrom(
                                backgroundColor: colors.accent,
                                foregroundColor: colors.onAccent,
                                minimumSize: const Size(0, 48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                textStyle: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            child: footer!,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class GitAccountCard extends StatelessWidget {
  const GitAccountCard({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    return Material(
      color: colors.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.rule),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.heading = false, this.icon});
  final String text;
  final bool heading;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(2, heading ? 20 : 10, 2, 12),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: colors.secondary),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: heading ? 15 : 14,
                height: 1.5,
                color: heading ? colors.ink : colors.secondary,
                fontWeight: heading ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.label,
    required this.onTap,
    this.details,
    this.invalid = false,
    this.icon,
    this.selected,
    this.trailing,
  });
  final String label;
  final String? details;
  final bool invalid;
  final VoidCallback onTap;
  final IconData? icon;
  final bool? selected;
  final String? trailing;
  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: Ink(
          color: selected == true ? colors.soft : null,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          child: Row(
            children: [
              CircleAvatar(
                radius: 19,
                backgroundColor: colors.quiet,
                foregroundColor: colors.ink,
                child: icon != null
                    ? Icon(icon, size: 20)
                    : Text(label.characters.first.toUpperCase()),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                    if (details != null)
                      Text(
                        details!,
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.secondary,
                          height: 1.5,
                        ),
                      ),
                    if (invalid)
                      Text(
                        _strings(context).gitAccountInvalid,
                        style: TextStyle(color: colors.red),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (trailing != null)
                Text(
                  trailing!,
                  style: TextStyle(fontSize: 13, color: colors.secondary),
                )
              else
                Icon(
                  selected == null
                      ? Icons.chevron_right
                      : selected!
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: selected == true ? colors.ink : colors.muted,
                  size: 21,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _entries(BuildContext context, List<Widget> entries) => GitAccountCard(
  children: ListTile.divideTiles(
    context: context,
    color: GitDiffPalette.of(context).hairline,
    tiles: entries,
  ).toList(),
);

List<GitBinding> _links(GitAccounts accounts, GitAccount account) => accounts
    .bindings
    .where((binding) => binding.accountId == account.id)
    .toList();

class GitAccountsPage extends StatelessWidget {
  const GitAccountsPage({
    super.key,
    required this.accounts,
    required this.projectLabel,
  });
  final GitAccounts accounts;
  final String Function(String) projectLabel;
  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    void edit([GitAccount? account]) => Navigator.of(context).push(
      MaterialPageRoute<GitAccount>(
        builder: (_) => GitAccountEditor(
          accounts: accounts,
          projectLabel: projectLabel,
          account: account,
        ),
      ),
    );
    return ListenableBuilder(
      listenable: accounts,
      builder: (context, _) {
        final rows = <Widget>[];
        for (final account in accounts.accounts) {
          final links = _links(accounts, account);
          final count = MaterialLocalizations.of(context)
              .formatDecimal(links.length);
          rows.add(
            _Entry(
              label: account.name,
              details:
                  '${account.user} · ${account.host}\n${account.protocol.name.toUpperCase()} · ${s.gitAccountLinks(count)}',
              invalid: links.any((e) => e.invalid),
              onTap: () => edit(account),
            ),
          );
        }
        return GitAccountFrame(
          title: s.gitAccountsTitle,
          footer: FilledButton.icon(
            onPressed: () => edit(),
            icon: const Icon(Icons.add),
            label: Text(s.gitAccountAdd),
          ),
          children: [
            _Note(s.gitAccountIntro),
            if (rows.isEmpty)
              _Note(s.gitAccountsEmpty)
            else
              _entries(context, rows),
            _Note(s.gitAccountDeleteHint),
          ],
        );
      },
    );
  }
}

/// Returns a record with a nullable id for explicit anonymous access. Back cancels.
class GitAccountPicker extends StatelessWidget {
  const GitAccountPicker({
    super.key,
    required this.accounts,
    required this.projectLabel,
    required this.url,
    this.selectedId,
  });
  final GitAccounts accounts;
  final String Function(String) projectLabel;
  final String url;

  /// Empty for anonymous access, null when nothing has been chosen.
  final String? selectedId;
  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final protocol = RemoteAddress.parse(url).protocol;
    final secure = protocol != RemoteProtocol.http;
    final options = secure ? accounts.candidates(url) : <GitAccount>[];
    final active =
        selectedId ?? (options.length == 1 ? options.single.id : null);
    void choose(String? id) => Navigator.of(context).pop((accountId: id));
    Future<void> add({bool legacy = false}) async {
      final result = await Navigator.of(context).push(
        MaterialPageRoute<GitAccount>(
          builder: (_) => GitAccountEditor(
            accounts: accounts,
            projectLabel: projectLabel,
            url: url,
            importLegacy: legacy,
          ),
        ),
      );
      if (context.mounted && result != null) choose(result.id);
    }

    return GitAccountFrame(
      title: s.gitAccountPick,
      children: [
        _Note(
          '${secure ? GitAccounts.hostFor(url) : RemoteAddress.parse(url).host} · ${protocol.name.toUpperCase()}',
          icon: secure ? Icons.lock_outline : Icons.lock_open,
        ),
        if (options.isNotEmpty)
          _entries(context, [
            for (final a in options)
              _Entry(
                label: a.name,
                details: a.user,
                selected: active == a.id,
                invalid: _links(accounts, a).any((b) => b.invalid),
                onTap: () => choose(a.id),
              ),
          ])
        else if (secure)
          _Note(s.gitAccountNoMatches),
        if (secure) _Note(s.gitAccountOther, heading: true),
        _entries(context, [
          if (secure)
            _Entry(label: s.gitAccountAdd, icon: Icons.add, onTap: () => add()),
          if (protocol != RemoteProtocol.ssh)
            _Entry(
              label: s.gitAccountAnonymous,
              icon: Icons.person_outline,
              details: s.gitAccountAnonymousHint,
              selected: active == '',
              onTap: () => choose(null),
            ),
          if (secure)
            _Entry(
              label: s.gitAccountImport,
              icon: Icons.key_outlined,
              onTap: () => add(legacy: true),
            ),
        ]),
        _Note(secure ? s.gitAccountPickHint : s.get('httpAnonymous')),
      ],
    );
  }
}

class GitAccountEditor extends StatefulWidget {
  const GitAccountEditor({
    super.key,
    required this.accounts,
    required this.projectLabel,
    this.account,
    this.url,
    this.importLegacy = false,
  });
  final GitAccounts accounts;
  final String Function(String) projectLabel;
  final GitAccount? account;
  final String? url;
  final bool importLegacy;
  @override
  State<GitAccountEditor> createState() => _GitAccountEditorState();
}

class _GitAccountEditorState extends State<GitAccountEditor> {
  late final address = widget.url == null
      ? null
      : RemoteAddress.parse(widget.url!);
  late RemoteProtocol protocol =
      widget.account?.protocol ?? address?.protocol ?? RemoteProtocol.https;
  late final name = TextEditingController(text: widget.account?.name);
  late final host = TextEditingController(
    text:
        widget.account?.host ??
        (address == null ? null : GitAccounts.hostFor(address!.url)),
  );
  late final user = TextEditingController(
    text: widget.account?.user ?? address?.sshUser,
  );
  final password = TextEditingController();
  final passphrase = TextEditingController();
  final fingerprint = TextEditingController();
  String publicKey = '', privateKey = '';
  bool busy = false;
  String? error;
  bool get ssh => protocol == RemoteProtocol.ssh;
  Strings get s => _strings(context);
  List<GitBinding> get links =>
      widget.account == null ? [] : _links(widget.accounts, widget.account!);
  bool get invalid => links.any((b) => b.invalid);

  @override
  void dispose() {
    for (final c in [name, host, user, password, passphrase, fingerprint]) {
      c.dispose();
    }
    super.dispose();
  }

  void clearSecret() {
    password.clear();
    passphrase.clear();
    fingerprint.clear();
    publicKey = privateKey = '';
    error = null;
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on AppError catch (e) {
      if (!mounted) return;
      error = switch (e.code) {
        AppErrorCode.invalidInput when widget.importLegacy =>
          s.gitAccountInvalidImport,
        AppErrorCode.invalidInput || AppErrorCode.invalidRemoteUrl =>
          ssh ? s.gitAccountInvalidSsh : s.gitAccountInvalidInput,
        _ => s.error(e.code),
      };
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pickKey(bool private) => run(() async {
    try {
      final result = await pickDocument();
      if (result == null || !mounted) return;
      final value = utf8.decode(result['bytes'] as Uint8List);
      if (private) {
        privateKey = value;
      } else {
        publicKey = value;
      }
    } on FormatException {
      throw const AppError(AppErrorCode.invalidInput);
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    } on PlatformException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  });

  Future<void> save() => run(() async {
    final title = name.text.trim();
    final username = user.text.trim();
    if (title.isEmpty || username.isEmpty) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    if (widget.accounts.accounts.any(
      (a) => a.id != widget.account?.id && a.name == title,
    )) {
      error = s.gitAccountDuplicate;
      return;
    }
    final replacement = ssh
        ? (publicKey.isNotEmpty ||
              privateKey.isNotEmpty ||
              passphrase.text.isNotEmpty ||
              fingerprint.text.isNotEmpty)
        : password.text.isNotEmpty;
    if (!widget.importLegacy && invalid && !replacement) {
      error = s.gitAccountReplace;
      return;
    }
    final result = widget.importLegacy
        ? await widget.accounts.importLegacy(widget.url!, username, title)
        : await widget.accounts.save(
            id: widget.account?.id,
            name: title,
            user: username,
            host: host.text.trim(),
            protocol: protocol,
            secret: replacement || widget.account == null
                ? RemoteAccess(
                    username: username,
                    password: password.text,
                    publicKey: publicKey,
                    privateKey: privateKey,
                    passphrase: passphrase.text,
                    hostFingerprint: fingerprint.text.trim(),
                  )
                : null,
          );
    if (mounted) Navigator.pop(context, result);
  });

  Future<void> remove([GitBinding? binding]) async {
    final account = widget.account!;
    final affected = binding == null ? links : [binding];
    final count = MaterialLocalizations.of(context)
        .formatDecimal(affected.length);
    final confirmed = await showPanelDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          binding == null
              ? s.gitAccountDeleteTitle(account.name)
              : s.gitAccountUnlinkTitle,
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              binding == null
                  ? s.gitAccountDeleteBody(count)
                  : s.gitAccountUnlinkHint(account.name),
            ),
            for (final b in affected)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '${widget.projectLabel(b.project)} / ${b.remote}\n${b.url}',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: GitDiffPalette.panel.red,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              binding == null ? s.gitAccountConfirmDelete : s.gitAccountUnlink,
            ),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await run(() async {
      if (binding != null) {
        await widget.accounts.unbind(binding);
      } else {
        await widget.accounts.delete(account.id);
        if (mounted) Navigator.pop(context);
      }
    });
  }

  Widget field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool hidden = false,
    bool readOnly = false,
  }) {
    return TextField(
      controller: controller,
      readOnly: readOnly,
      enabled: !busy,
      obscureText: hidden,
      autocorrect: false,
      enableSuggestions: !hidden,
      keyboardType: hidden ? TextInputType.visiblePassword : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 14,
          horizontal: 16,
        ),
        border: InputBorder.none,
      ),
      onChanged: controller == host || controller == user
          ? (_) => setState(clearSecret)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final old = widget.account != null;
    final locked = old || address != null;
    final linked = links;
    final count = MaterialLocalizations.of(context)
        .formatDecimal(linked.map((b) => b.project).toSet().length);
    return GitAccountFrame(
      title: old
          ? s.gitAccountEdit
          : widget.importLegacy
          ? s.gitAccountImport
          : s.gitAccountAdd,
      busy: busy,
      footer: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                error!,
                semanticsLabel: error,
                style: TextStyle(color: colors.red),
              ),
            ),
          FilledButton(
            onPressed: busy ? null : save,
            child: Text(
              old
                  ? s.gitAccountSaveChanges
                  : widget.importLegacy
                  ? s.gitAccountImport
                  : locked
                  ? s.gitAccountSavePick
                  : s.gitAccountSave,
            ),
          ),
        ],
      ),
      children: [
        if (locked)
          _Note(
            '${host.text} · ${protocol.name.toUpperCase()}',
            icon: Icons.lock_outline,
          )
        else ...[
          SegmentedButton<RemoteProtocol>(
            segments: const [
              ButtonSegment(value: RemoteProtocol.https, label: Text('HTTPS')),
              ButtonSegment(value: RemoteProtocol.ssh, label: Text('SSH')),
            ],
            selected: {protocol},
            onSelectionChanged: (selected) => setState(() {
              protocol = selected.single;
              clearSecret();
            }),
          ),
          const SizedBox(height: 16),
        ],
        if (widget.importLegacy) ...[
          _Note(s.gitAccountImportHint),
          Text(widget.url!),
          const SizedBox(height: 12),
        ],
        GitAccountCard(
          children: [
            field(name, s.gitAccountName),
            if (!locked) ...[
              Divider(height: 1, color: colors.hairline),
              field(host, s.gitAccountHost, hint: s.gitAccountHostHint),
            ],
            Divider(height: 1, color: colors.hairline),
            field(
              user,
              ssh ? s.gitAccountSshUser : s.gitAccountUser,
              hint: ssh ? 'git' : null,
              readOnly: address?.sshUser != null,
            ),
          ],
        ),
        if (!widget.importLegacy) ...[
          _Note(s.gitAccountAuth, heading: true),
          if (old) _Note(invalid ? s.gitAccountReplace : s.gitAccountKeep),
          GitAccountCard(
            children: [
              if (!ssh)
                field(password, s.gitAccountSecret, hidden: true)
              else ...[
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => pickKey(false),
                        icon: const Icon(Icons.key_outlined),
                        label: Text(
                          s.get(
                            publicKey.isEmpty
                                ? 'selectPublicKey'
                                : 'publicKeySelected',
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => pickKey(true),
                        icon: const Icon(Icons.lock_outline),
                        label: Text(
                          s.get(
                            privateKey.isEmpty
                                ? 'selectPrivateKey'
                                : 'privateKeySelected',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                field(passphrase, s.get('keyPassphrase'), hidden: true),
                Divider(height: 1, color: colors.hairline),
                field(fingerprint, s.get('hostFingerprint')),
              ],
            ],
          ),
          if (ssh) _Note(s.get('hostFingerprintHint')),
          _Note(s.gitAccountSecure),
        ],
        if (old) ...[
          _Note(s.gitAccountProjects(count), heading: true),
          if (linked.isEmpty)
            _Note(s.gitAccountUnused)
          else ...[
            _entries(context, [
              for (final b in linked)
                _Entry(
                  label: widget.projectLabel(b.project),
                  details: '${b.remote} · ${b.url}',
                  icon: Icons.folder_outlined,
                  trailing: s.gitAccountUnlink,
                  invalid: b.invalid,
                  onTap: () => remove(b),
                ),
            ]),
            _Note(s.gitAccountShared),
          ],
          TextButton(
            onPressed: () => remove(),
            style: TextButton.styleFrom(foregroundColor: colors.red),
            child: Text(s.get('deleteCredential')),
          ),
        ],
      ],
    );
  }
}
