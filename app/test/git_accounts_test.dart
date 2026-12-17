import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/credentials/git_accounts.dart';
import 'package:starmd/git/remote_access.dart';

class _Store implements SecureCredentialStore {
  final values = <String, Uint8List>{};
  int reads = 0;
  bool failDelete = false;
  int? failPart;

  @override
  Future<Uint8List?> read(String reference) async {
    reads++;
    return values[reference];
  }

  @override
  Future<void> write(String reference, Uint8List bytes) async {
    expect(reference, matches(r'^v1\.[A-Za-z0-9._-]+$'));
    expect(bytes.length, lessThanOrEqualTo(2560));
    if (reference.endsWith('.$failPart')) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    values[reference] = bytes;
  }

  @override
  Future<void> delete(String reference) async {
    if (failDelete) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    values.remove(reference);
  }
}

void main() {
  late Directory managed;
  late File catalog;
  late _Store store;
  late CredentialVault vault;
  late GitAccounts service;
  const host = 'example.invalid';
  const url = 'https://$host/team/fetch.git';
  const push = 'https://$host/team/push.git';
  const http = 'http://$host/team/fetch.git';
  const ssh = 'git@$host:team/fetch.git';
  const sentinel = 'synthetic-SENSITIVE-未授权';
  final key = RemoteAccess(
    username: 'git',
    publicKey: 'public-$sentinel',
    privateKey: 'private-$sentinel${'密钥' * 2300}',
    passphrase: 'pass-$sentinel',
    hostFingerprint: 'SHA256:${'A' * 43}',
  );
  Matcher fails(AppErrorCode code) =>
      throwsA(isA<AppError>().having((e) => e.code, 'code', code));

  Future<GitAccounts> start() async {
    final next = GitAccounts(managed, vault);
    addTearDown(next.dispose);
    await next.load();
    return next;
  }

  Future<GitAccount> save(
    String name, {
    String? id,
    String password = sentinel,
  }) => service.save(
    id: id,
    name: name,
    host: host,
    protocol: RemoteProtocol.https,
    user: 'alice',
    secret: RemoteAccess(password: password),
  );

  Future<GitAccount> saveKey({String? id}) => service.save(
    id: id,
    name: 'ssh',
    host: host,
    protocol: RemoteProtocol.ssh,
    user: 'git',
    secret: key,
  );

  setUp(() async {
    managed = await Directory.systemTemp.createTemp('starmd-git-accounts-');
    addTearDown(() => managed.delete(recursive: true));
    catalog = File(p.join(managed.path, 'git_accounts.json'));
    store = _Store();
    vault = CredentialVault(store);
    service = await start();
  });

  test(
    'candidates do not authorize a project, remote or sibling repository',
    () async {
      final first = await save('工作');
      expect(service.candidates(url), [first]);
      expect(service.bindings, isEmpty);
      expect((await service.selectedAccess(url, first.id)).password, sentinel);
      expect(service.bindings, isEmpty);
      final second = await save('个人', password: 'other');
      expect(service.candidates(url), [first, second]);
      expect(service.candidates(ssh), isEmpty);
      expect(service.candidates('https://$host:8443/team/fetch.git'), isEmpty);
      await service.bind('a', 'origin', url, first.id);
      final reads = store.reads;
      service = await start();
      expect(service.binding('a', 'origin', push), isNull);
      expect(service.binding('b', 'origin', url), isNull);
      expect(service.binding('a', 'mirror', url), isNull);
      expect(service.binding('a', 'origin', '$url/'), isNull);
      expect(store.reads, reads);
      final access = await service.access(service.binding('a', 'origin', url)!);
      expect(access.password, sentinel);
      expect(access.username, 'alice');
      expect(
        () => access.validate(RemoteAddress.parse(push)),
        fails(AppErrorCode.credentialScopeChanged),
      );
      expect(await catalog.readAsString(), isNot(contains('SENSITIVE')));
      expect(store.values.keys.join(), isNot(contains('SENSITIVE')));
    },
  );

  test(
    'independent fetch and push, explicit anonymity, atomic change',
    () async {
      final a = await save('first');
      final b = await save('second', password: 'b');
      var updates = 0;
      service.addListener(() => updates++);
      await service.bindAll('p', 'origin', {url: a.id, push: b.id});
      expect(updates, 1);
      final before = await catalog.readAsBytes();
      await expectLater(
        service.bindAll(
          'p',
          'origin',
          {url: null, http: b.id},
          removeUrls: [push],
        ),
        fails(AppErrorCode.insecureCredentials),
      );
      expect(await catalog.readAsBytes(), before);
      expect(updates, 1);
      expect(
        (await service.access(service.binding('p', 'origin', push)!)).password,
        'b',
      );
      await service.bind('p', 'backup', push, a.id);
      await service.bindAll(
        'p',
        'origin',
        {url: null, http: null},
        removeUrls: [push],
      );
      service = await start();
      expect(service.binding('p', 'backup', push)!.accountId, a.id);
      expect(service.binding('p', 'origin', push), isNull);
      final reads = store.reads;
      for (final endpoint in [url, http]) {
        final link = service.binding('p', 'origin', endpoint)!;
        expect(link.accountId, isNull);
        expect((await service.access(link)).password, isEmpty);
      }
      expect(store.reads, reads);
      await expectLater(
        service.selectedAccess(ssh, null),
        fails(AppErrorCode.invalidInput),
      );
    },
  );

  test(
    'stale requests cannot revoke or use an edited or replaced account',
    () async {
      final a = await save('shared');
      final b = await save('other');
      await Future.wait([
        service.bind('a', 'origin', url, a.id),
        service.bind('b', 'origin', url, a.id),
      ]);
      final old = service.binding('a', 'origin', url)!;
      await service.markInvalid(old);
      service = await start();
      final bad = service.binding('a', 'origin', url)!;
      expect(bad.invalid, isTrue);
      expect(service.binding('b', 'origin', url)!.invalid, isFalse);
      await expectLater(
        service.access(bad),
        fails(AppErrorCode.remoteAuthenticationFailed),
      );
      await save('renamed', id: a.id, password: 'new');
      await service.markInvalid(bad);
      await service.unbind(bad);
      for (final project in ['a', 'b']) {
        final link = service.binding(project, 'origin', url)!;
        expect(link.invalid, isFalse);
        expect((await service.access(link)).password, 'new');
      }
      final previous = service.binding('a', 'origin', url)!;
      await service.bind('a', 'origin', url, b.id);
      await service.markInvalid(previous);
      await expectLater(
        service.access(previous),
        fails(AppErrorCode.credentialScopeChanged),
      );
      expect(service.binding('a', 'origin', url)!.invalid, isFalse);
      await service.unbind(service.binding('a', 'origin', url)!);
      expect(service.accounts, hasLength(2));
      expect(service.binding('b', 'origin', url)!.accountId, a.id);
      await service.bind('c', 'mirror', push, a.id);
      await service.delete(a.id);
      service = await start();
      expect(service.accounts.single.id, b.id);
      expect(service.bindings, isEmpty);
      expect(store.values, hasLength(1));
    },
  );

  test(
    'SSH keys survive chunking and retain host, user and endpoint checks',
    () async {
      final a = await saveKey();
      expect(store.values.length, greaterThan(4));
      await service.bind('p', 'origin', ssh, a.id);
      service = await start();
      final recovered = await service.access(service.bindings.single);
      expect(recovered.protectedValues, key.protectedValues);
      final callbacks = RemoteCallbacks(RemoteAddress.parse(ssh), recovered);
      expect(callbacks.acceptsHostKey(host, List.filled(32, 0)), isTrue);
      expect(callbacks.acceptsHostKey(host, List.filled(32, 1)), isFalse);
      expect(
        callbacks.acceptsHostKey('other.invalid', List.filled(32, 0)),
        isFalse,
      );
      for (final dest in [
        url,
        'ssh://git@$host:2222/team/fetch.git',
        'other@$host:team/fetch.git',
      ]) {
        expect(service.candidates(dest), isEmpty);
        await expectLater(
          service.selectedAccess(dest, a.id),
          fails(AppErrorCode.credentialScopeChanged),
        );
      }
      expect(
        GitAccounts.hostFor('ssh://git@EXAMPLE.invalid:2222/repo'),
        'example.invalid:2222',
      );
      expect(await catalog.readAsString(), isNot(contains('SENSITIVE')));
      final part = store.values.values.elementAt(1);
      part[42] ^= 1;
      await expectLater(
        service.access(service.bindings.single),
        fails(AppErrorCode.credentialInvalid),
      );
      store.values.remove(store.values.keys.first);
      await expectLater(
        service.access(service.bindings.single),
        fails(AppErrorCode.credentialMissing),
      );
      await service.delete(a.id);
      expect(store.values, isEmpty);
    },
  );

  test(
    'failed chunk update and failed cleanup recover previous complete secret',
    () async {
      final a = await saveKey();
      await service.bind('p', 'origin', ssh, a.id);
      final previous = Map.of(store.values);
      store.failPart = 2;
      store.failDelete = true;
      await expectLater(
        saveKey(id: a.id),
        fails(AppErrorCode.credentialStorageUnavailable),
      );
      expect(store.values.length, previous.length + 2);
      store.failPart = null;
      store.failDelete = false;
      service = await start();
      expect(store.values, previous);
      expect(
        (await service.access(service.bindings.single)).privateKey,
        key.privateKey,
      );
      store.failDelete = true;
      await expectLater(
        service.delete(a.id),
        fails(AppErrorCode.credentialStorageUnavailable),
      );
      expect(service.bindings, isEmpty);
      store.failDelete = false;
      service = await start();
      expect(service.accounts, isEmpty);
      expect(store.values, isEmpty);
    },
  );

  test(
    'legacy import requires exact user and URL and never authorizes by itself',
    () async {
      final legacy = CredentialScope(CredentialPurpose.git, url, 'alice');
      await vault.remember(
        legacy,
        const RemoteAccess(password: sentinel).protectedValues,
      );
      await expectLater(
        service.importLegacy(push, 'alice', 'old'),
        fails(AppErrorCode.credentialMissing),
      );
      await expectLater(
        service.importLegacy(url, 'bob', 'old'),
        fails(AppErrorCode.credentialMissing),
      );
      final account = await service.importLegacy(url, 'alice', 'old');
      expect(service.bindings, isEmpty);
      expect(
        (await service.selectedAccess(url, account.id)).password,
        sentinel,
      );
      expect((await vault.read(legacy))!['password'], sentinel);
      await expectLater(save('old'), fails(AppErrorCode.invalidInput));
    },
  );

  test(
    'editing labels and users keeps the secret on the same service',
    () async {
      final account = await save('original');
      await service.bind('p', 'origin', url, account.id);
      final before = Map.of(store.values);
      Future<GitAccount> edit(String username, String serviceHost) =>
          service.save(
            id: account.id,
            name: 'after',
            host: serviceHost,
            protocol: RemoteProtocol.https,
            user: username,
          );
      await edit('alice', host);
      expect(store.values, before);
      await expectLater(
        edit('alice', 'other.invalid'),
        fails(AppErrorCode.credentialScopeChanged),
      );
      await edit('bob', host);
      service = await start();
      expect(service.accounts.single.name, 'after');
      final access = await service.access(service.bindings.single);
      expect(access.username, 'bob');
      expect(access.password, sentinel);
      expect(store.values, hasLength(1));
      expect(store.values.keys.single, isNot(before.keys.single));
    },
  );

  test(
    'rejects unsafe URL, missing fingerprint and mismatched credential purpose',
    () async {
      final account = await save('original');
      final before = await catalog.readAsBytes();
      for (final dest in [
        'https://alice:$sentinel@$host/x',
        '$url?token=$sentinel',
      ]) {
        await expectLater(
          service.bind('p', 'origin', dest, account.id),
          fails(AppErrorCode.invalidRemoteUrl),
        );
      }
      await expectLater(
        service.save(
          name: 'bad',
          host: host,
          protocol: RemoteProtocol.https,
          user: 'alice',
          secret: RemoteAccess(
            password: sentinel,
            scope: CredentialScope(CredentialPurpose.model, url, 'alice'),
          ),
        ),
        fails(AppErrorCode.credentialScopeChanged),
      );
      await expectLater(
        service.save(
          name: 'bad',
          host: host,
          protocol: RemoteProtocol.ssh,
          user: 'git',
          secret: const RemoteAccess(
            publicKey: 'public',
            privateKey: 'private',
          ),
        ),
        fails(AppErrorCode.invalidInput),
      );
      expect(await catalog.readAsBytes(), before);
      expect(store.values, hasLength(1));
    },
  );

  test(
    'another instance revoking access blocks stale reads and edits',
    () async {
      final a = await save('a');
      await service.bind('p', 'origin', url, a.id);
      final other = await start();
      await other.unbind(other.bindings.single);
      await expectLater(
        service.access(service.bindings.single),
        fails(AppErrorCode.preferencesChanged),
      );
      await expectLater(
        service.delete(a.id),
        fails(AppErrorCode.preferencesChanged),
      );
      await service.load();
      expect(service.bindings, isEmpty);
      expect(service.accounts.single.id, a.id);
    },
  );

  test(
    'unknown schema and protocols are preserved and never authorize access',
    () async {
      await save('first');
      final record = jsonDecode(await catalog.readAsString()) as Map;
      for (final text in [
        jsonEncode({...record, 'version': 2}),
        jsonEncode(record).replaceFirst('"https"', '"future"'),
      ]) {
        await catalog.writeAsString(text);
        final fresh = GitAccounts(managed, vault);
        addTearDown(fresh.dispose);
        await expectLater(fresh.load(), fails(AppErrorCode.credentialInvalid));
        await expectLater(
          fresh.bind('p', 'origin', url, null),
          fails(AppErrorCode.credentialInvalid),
        );
        expect(await catalog.readAsString(), text);
        expect(store.reads, 0);
      }
    },
  );
}
