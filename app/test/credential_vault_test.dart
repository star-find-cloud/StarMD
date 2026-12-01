import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/git/remote_access.dart';

class MemoryCredentialStore implements SecureCredentialStore {
  final values = <String, Uint8List>{};
  int writes = 0;
  final deletes = <String>[];
  @override
  Future<Uint8List?> read(String reference) async => values[reference];
  @override
  Future<void> write(String reference, Uint8List bytes) async {
    values[reference] = bytes;
    writes++;
  }

  @override
  Future<void> delete(String reference) async {
    deletes.add(reference);
    values.remove(reference);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final scope = CredentialScope(
    CredentialPurpose.git,
    'https://example.invalid/repo',
    'alice',
  );
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);

  test('purpose, account, full path and port isolate credentials', () async {
    final store = MemoryCredentialStore();
    final vault = CredentialVault(store);
    await vault.remember(scope, {'password': 'synthetic'});
    expect((await vault.read(scope))!['password'], 'synthetic');
    for (final other in [
      CredentialScope(CredentialPurpose.model, scope.endpoint, scope.account),
      CredentialScope(CredentialPurpose.git, scope.endpoint, 'bob'),
      CredentialScope(
        CredentialPurpose.git,
        'https://example.invalid/other',
        scope.account,
      ),
      CredentialScope(
        CredentialPurpose.git,
        'https://example.invalid:9443/repo',
        scope.account,
      ),
      CredentialScope(
        CredentialPurpose.git,
        'https://other.invalid/repo',
        scope.account,
      ),
    ]) {
      expect(await vault.read(other), isNull);
      expect(
        () => scope.authorize(other.purpose, other.endpoint, other.account),
        throwsA(failure(AppErrorCode.credentialScopeChanged)),
      );
    }
    final access = RemoteAccess(
      username: 'alice',
      password: 'synthetic',
      scope: scope,
    );
    expect(
      () =>
          access.validate(RemoteAddress.parse('https://example.invalid/other')),
      throwsA(failure(AppErrorCode.credentialScopeChanged)),
    );
    await vault.forget(scope);
    expect(await vault.read(scope), isNull);
  });
  test(
    'corrupt, future, swapped and oversize records are preserved and rejected',
    () async {
      final store = MemoryCredentialStore();
      final vault = CredentialVault(store);
      for (final data in [
        '{broken',
        jsonEncode({'version': 2}),
        jsonEncode({'version': 1, 'scope': 'other', 'values': {}}),
      ]) {
        final bytes = Uint8List.fromList(utf8.encode(data));
        store.values[scope.reference] = bytes;
        await expectLater(
          vault.read(scope),
          throwsA(failure(AppErrorCode.credentialInvalid)),
        );
        expect(store.values[scope.reference], bytes);
      }
      await expectLater(
        vault.remember(scope, {'privateKey': 'x' * 3000}),
        throwsA(failure(AppErrorCode.credentialTooLarge)),
      );
      expect(store.writes, 0);
    },
  );
  test(
    'platform failures do not expose native payloads; missing bridge is safe',
    () async {
      const adapter = WindowsCredentialStore();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(WindowsCredentialStore.channel, (
        _,
      ) async {
        throw PlatformException(
          code: 'broken',
          message: 'SYNTHETIC_SECRET_SENTINEL',
        );
      });
      try {
        await adapter.read(scope.reference);
        fail('Expected unavailable');
      } on AppError catch (error) {
        expect(error.code, AppErrorCode.credentialStorageUnavailable);
        expect(error.toString(), isNot(contains('SYNTHETIC_SECRET_SENTINEL')));
      }
      messenger.setMockMethodCallHandler(WindowsCredentialStore.channel, null);
      await expectLater(
        adapter.read(scope.reference),
        throwsA(failure(AppErrorCode.credentialStorageUnavailable)),
      );
    },
  );
  test('insecure and credential-bearing endpoint references are rejected', () {
    for (final endpoint in [
      'http://example.invalid/v1',
      'https://u:p@example.invalid/v1',
      'https://example.invalid/v1?key=bad',
    ]) {
      expect(
        () => CredentialScope(CredentialPurpose.model, endpoint, 'a'),
        throwsA(isA<AppError>()),
      );
    }
  });
}
