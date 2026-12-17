import 'package:flutter/material.dart';

import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../credentials/git_accounts.dart';
import '../files/document_store.dart';
import '../git/remote_access.dart';
import '../git/remote_repository_service.dart';
import '../l10n/git_accounts_strings.dart';
import '../l10n/strings.dart';
import 'git_accounts_page.dart';
import 'prototype_widgets.dart';

part 'git_remote_editor.dart';

Strings _strings(BuildContext context) =>
    Strings(Localizations.localeOf(context).languageCode == 'zh');

typedef GitCloneRequest = ({String url, String name, String? accountId});
typedef _Choice = ({String? accountId});

extension ActiveRemote on GitRemoteSettings {
  GitRemoteInfo? get selected =>
      remotes.where((r) => r.name == current).firstOrNull;
}

/// Captured when opening a Git operation. Never infer authorization from host
/// matches or from the project that happens to be active after an await.
class GitRemoteSession {
  const GitRemoteSession({
    required this.project,
    required this.projectLabel,
    required this.remote,
    required this.accounts,
  });

  final String project;
  final String Function(String id) projectLabel;
  final RemoteRepositoryService remote;
  final GitAccounts accounts;

  GitBinding? binding(String name, String url) =>
      accounts.binding(project, name, url);

  GitAccount? account(String? id) =>
      accounts.accounts.where((a) => a.id == id).firstOrNull;

  String description(Strings s, GitRemoteInfo? info) {
    if (info == null) return s.get('gitNoRemote');
    String label(String url) {
      final link = binding(info.name, url);
      if (link == null) {
        return url.startsWith('http://')
            ? s.gitAccountAnonymous
            : s.get('gitNoBinding');
      }
      if (link.invalid) return s.get('gitBindingInvalid');
      return account(link.accountId)?.name ?? s.gitAccountAnonymous;
    }

    final fetch = label(info.url);
    final push = label(info.pushUrl);
    return '${info.name} · $fetch${push == fetch ? "" : " / $push"}';
  }

  Future<void> manage(BuildContext context) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) =>
          GitAccountsPage(accounts: accounts, projectLabel: projectLabel),
    ),
  );

  Future<bool> configure(BuildContext context, {bool resume = false}) async {
    final settings = await remote.settings();
    if (!context.mounted) return false;
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => GitRemoteEditor(
              session: this,
              settings: settings,
              resume: resume,
            ),
          ),
        ) ==
        true;
  }

  Future<GitCloneRequest?> clone(
    BuildContext context,
    Set<String> names, {
    GitCloneRequest? previous,
    AppErrorCode? error,
  }) => Navigator.of(context).push<GitCloneRequest>(
    MaterialPageRoute(
      builder: (_) => GitRemoteEditor(
        session: this,
        names: names,
        previous: previous,
        error: error,
      ),
    ),
  );

  /// A null result means explicit selection is still required.
  Future<RemoteAccess?> access(String url, GitBinding? link) async {
    final address = RemoteAddress.parse(url);
    if (address.protocol == RemoteProtocol.http) {
      return const RemoteAccess();
    }
    if (link == null) return null;
    if (link.project != project || link.url != address.url) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    return accounts.access(link);
  }

  bool canRecover(AppErrorCode code, GitBinding? link) =>
      link != null &&
      RemoteAddress.parse(link.url).protocol != RemoteProtocol.http &&
      (code == AppErrorCode.remoteAuthenticationFailed ||
          code == AppErrorCode.credentialMissing ||
          code == AppErrorCode.credentialInvalid);

  Future<bool> recover(
    BuildContext context,
    GitBinding link,
    AppErrorCode code,
  ) async {
    if (code == AppErrorCode.remoteAuthenticationFailed) {
      await accounts.markInvalid(link);
    }
    if (!context.mounted) return false;
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) =>
                _AuthenticationFailure(session: this, link: link, code: code),
          ),
        ) ==
        true;
  }
}

class _AuthenticationFailure extends StatelessWidget {
  const _AuthenticationFailure({
    required this.session,
    required this.link,
    required this.code,
  });
  final GitRemoteSession session;
  final GitBinding link;
  final AppErrorCode code;

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final colors = GitDiffPalette.of(context);
    Future<void> switchAccount() async {
      try {
        if (await session.configure(context, resume: true) && context.mounted) {
          Navigator.pop(context, true);
        }
      } on AppError catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(s.error(error.code))));
        }
      }
    }

    return ListenableBuilder(
      listenable: session.accounts,
      builder: (context, _) {
        final current = session.binding(link.remote, link.url);
        final account = session.account(current?.accountId);
        return GitAccountFrame(
          title: s.get('gitCheckAuth'),
          footer: FilledButton(
            onPressed: current == null || current.invalid
                ? switchAccount
                : () => Navigator.pop(context, true),
            child: Text(s.get('gitRetry')),
          ),
          children: [
            const SizedBox(height: 24),
            Icon(Icons.warning_amber_rounded, color: colors.red, size: 42),
            const SizedBox(height: 12),
            Text(
              code == AppErrorCode.remoteAuthenticationFailed
                  ? s.get('gitInvalidAuth')
                  : s.error(code),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '${session.projectLabel(link.project)} / ${link.remote} · ${GitAccounts.hostFor(link.url)}',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.secondary),
              ),
            ),
            GitAccountCard(
              children: [
                if (account != null) ...[
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text(account.name),
                    subtitle: Text(
                      '${account.user} · ${s.get("gitUpdateAuth")}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push<GitAccount>(
                      MaterialPageRoute(
                        builder: (_) => GitAccountEditor(
                          accounts: session.accounts,
                          projectLabel: session.projectLabel,
                          account: account,
                        ),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: colors.rule),
                ],
                ListTile(
                  leading: const Icon(Icons.key),
                  title: Text(s.get('gitChangeAuth')),
                  subtitle: Text(s.get('gitChangeAuthHint')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: switchAccount,
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                s.get('gitAuthHint'),
                style: TextStyle(color: colors.secondary),
              ),
            ),
          ],
        );
      },
    );
  }
}
