import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import '../credentials/credential_vault.dart';
import '../git/remote_access.dart';
import '../l10n/strings.dart';
import '../files/platform_files.dart';

class RemoteRequest {
  const RemoteRequest(this.url, this.access);
  final String url;
  final RemoteAccess access;
}

class RemoteAccessDialog extends StatefulWidget {
  const RemoteAccessDialog({
    super.key,
    this.url,
    this.credentials,
    this.pushing = false,
  });
  final String? url;
  final CredentialVault? credentials;
  final bool pushing;
  @override
  State<RemoteAccessDialog> createState() => _RemoteAccessDialogState();
}

class _RemoteAccessDialogState extends State<RemoteAccessDialog> {
  late final url = TextEditingController(text: widget.url ?? 'https://');
  final user = TextEditingController();
  final password = TextEditingController();
  final passphrase = TextEditingController();
  final fingerprint = TextEditingController();
  String publicKey = '';
  String privateKey = '';
  AppErrorCode? error;
  bool picking = false;
  bool submitted = false;
  bool remember = false;
  String? status;
  late final vault = widget.credentials ?? const CredentialVault();

  CredentialScope scope(RemoteAddress address) => CredentialScope(
    CredentialPurpose.git,
    address.url,
    user.text.trim().isEmpty ? address.sshUser ?? '' : user.text.trim(),
  );

  void clearInput() {
    password.clear();
    passphrase.clear();
    fingerprint.clear();
    publicKey = '';
    privateKey = '';
    remember = false;
    status = null;
  }

  Future<void> savedCredential({bool delete = false}) async {
    setState(() {
      picking = true;
      error = null;
      status = null;
    });
    try {
      final key = scope(RemoteAddress.parse(url.text));
      if (delete) {
        await vault.forget(key);
        if (!mounted) return;
        clearInput();
        status = 'credentialDeleted';
      } else {
        final values = await vault.read(key);
        if (!mounted) return;
        if (values == null) {
          throw const AppError(AppErrorCode.credentialMissing);
        }
        password.text = values['password'] ?? '';
        passphrase.text = values['passphrase'] ?? '';
        fingerprint.text = values['hostFingerprint'] ?? '';
        publicKey = values['publicKey'] ?? '';
        privateKey = values['privateKey'] ?? '';
        remember = true;
        status = 'credentialLoaded';
      }
    } on AppError catch (e) {
      if (mounted) error = e.code;
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  RemoteProtocol get protocol {
    try {
      return RemoteAddress.parse(url.text).protocol;
    } catch (_) {
      if (url.text.startsWith('https:')) return RemoteProtocol.https;
      if (url.text.startsWith('http:')) return RemoteProtocol.http;
      return url.text.startsWith('ssh:') || url.text.contains('@')
          ? RemoteProtocol.ssh
          : RemoteProtocol.https;
    }
  }

  @override
  void dispose() {
    for (final c in [url, user, password, passphrase, fingerprint]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> pickKey(bool private) async {
    setState(() => picking = true);
    try {
      final result = await pickDocument();
      if (result != null && mounted) {
        final bytes = result['bytes'] as Uint8List;
        if (bytes.length > 128 * 1024) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        final text = utf8.decode(bytes);
        setState(() {
          if (private) {
            privateKey = text;
          } else {
            publicKey = text;
          }
          error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = AppErrorCode.storageFailed);
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> submit() async {
    if (picking || submitted) return;
    setState(() {
      picking = true;
      error = null;
    });
    try {
      final address = RemoteAddress.parse(url.text);
      final access = RemoteAccess(
        username: user.text.trim(),
        password: password.text,
        publicKey: publicKey,
        privateKey: privateKey,
        passphrase: passphrase.text,
        hostFingerprint: fingerprint.text.trim(),
        scope: address.protocol == RemoteProtocol.http ? null : scope(address),
      );
      access.validate(address);
      if (remember && access.scope != null) {
        await vault.remember(access.scope!, access.protectedValues);
      }
      if (!mounted) return;
      submitted = true;
      Navigator.pop(context, RemoteRequest(address.url, access));
    } on AppError catch (e) {
      if (mounted) setState(() => error = e.code);
    } finally {
      if (mounted && !submitted) setState(() => picking = false);
    }
  }

  Widget field(
    TextEditingController controller,
    String label, {
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      enabled: !picking,
      obscureText: secret,
      autocorrect: false,
      // Android adds a password input flag when suggestions are disabled.
      enableSuggestions: controller == url || controller == user,
      keyboardType: secret ? TextInputType.visiblePassword : TextInputType.text,
      decoration: InputDecoration(
        labelText: s.get(label),
        border: const OutlineInputBorder(),
      ),
      onChanged: controller == url || controller == user
          ? (_) => setState(() {
              clearInput();
              error = null;
            })
          : null,
    ),
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    title: Text(
      s.get(
        widget.url == null
            ? 'gitImport'
            : widget.pushing
            ? 'pushCredentials'
            : 'pull',
      ),
    ),
    content: SizedBox(
      width: 360,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.url == null)
              field(url, 'remoteUrl')
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  widget.pushing
                      ? RemoteAddress.parse(widget.url!).host
                      : widget.url!,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            Text(
              s.get('remoteSupported'),
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (protocol != RemoteProtocol.http) field(user, 'remoteUsername'),
            if (protocol == RemoteProtocol.https)
              field(password, 'remotePassword', secret: true),
            if (protocol == RemoteProtocol.ssh) ...[
              OutlinedButton.icon(
                onPressed: picking ? null : () => pickKey(false),
                icon: const Icon(Icons.key),
                label: Text(
                  s.get(
                    publicKey.isEmpty ? 'selectPublicKey' : 'publicKeySelected',
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: picking ? null : () => pickKey(true),
                icon: const Icon(Icons.lock_outline),
                label: Text(
                  s.get(
                    privateKey.isEmpty
                        ? 'selectPrivateKey'
                        : 'privateKeySelected',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              field(passphrase, 'keyPassphrase', secret: true),
              field(fingerprint, 'hostFingerprint'),
              Text(
                s.get('hostFingerprintHint'),
                style: const TextStyle(fontSize: 13),
              ),
            ],
            if (protocol != RemoteProtocol.http) ...[
              CheckboxListTile(
                key: const ValueKey('remember-credential'),
                contentPadding: EdgeInsets.zero,
                value: remember,
                onChanged: picking
                    ? null
                    : (value) => setState(() => remember = value!),
                title: Text(s.get('rememberCredential')),
              ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: picking ? null : savedCredential,
                    child: Text(s.get('loadCredential')),
                  ),
                  TextButton(
                    onPressed: picking
                        ? null
                        : () => savedCredential(delete: true),
                    child: Text(s.get('deleteCredential')),
                  ),
                ],
              ),
              if (status != null) Text(s.get(status!)),
            ],
            Text(
              s.get(
                protocol == RemoteProtocol.http
                    ? 'httpAnonymous'
                    : remember
                    ? 'credentialRememberHint'
                    : 'credentialsThisTime',
              ),
              style: const TextStyle(fontSize: 13),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  s.error(error!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: picking ? null : () => Navigator.pop(context),
        child: Text(s.get('cancel')),
      ),
      FilledButton(
        onPressed: picking ? null : submit,
        child: Text(
          s.get(
            widget.url == null
                ? 'clone'
                : widget.pushing
                ? 'pushPreview'
                : 'pull',
          ),
        ),
      ),
    ],
  );
}
