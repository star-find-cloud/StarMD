import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/oauth/chatgpt_session.dart';
import 'package:starmd/oauth/chatgpt_types.dart';

class _Store implements SecureCredentialStore {
  final records = <String, Uint8List>{};
  bool rejectWrite = false;
  String? rejectKey;
  String get root =>
      records.keys.singleWhere((key) => key.split('.').length == 3);
  @override
  Future<Uint8List?> read(String key) async => records[key];
  @override
  Future<void> write(String key, Uint8List data) async {
    if (rejectWrite || rejectKey == key) {
      throw const AppError(AppErrorCode.credentialStorageUnavailable);
    }
    records[key] = data;
  }

  @override
  Future<void> delete(String key) async => records.remove(key);
}

ChatGptRegistration identity(String client) => ChatGptRegistration(
  issuer: 'https://auth.openai.com',
  subject: 'synthetic-user',
  clientId: client,
  hostId: 'synthetic-host',
);
ChatGptTokens tokens(
  ChatGptRegistration who, {
  String secret = 'A',
  bool expired = false,
}) => ChatGptTokens(
  registration: who,
  accessToken: secret,
  refreshToken: 'refresh-$secret',
  idToken: 'hint',
  expiresAt: DateTime.now().add(Duration(hours: expired ? -1 : 1)),
  scopes: {'chatgpt.tokens.use.direct'},
);

Matcher fails(AppErrorCode code) =>
    throwsA(isA<AppError>().having((e) => e.code, 'code', code));

void main() {
  final a = identity('a'), b = identity('b');
  late _Store store;
  late Directory temp;
  setUp(() async {
    store = _Store();
    temp = await Directory.systemTemp.createTemp('starmd-oauth-test-');
  });
  tearDown(() => temp.delete(recursive: true));
  ChatGptSession session({ChatGptRefresh? refresh, ChatGptRevoke? revoke}) =>
      ChatGptSession(
        store: store,
        lockDirectory: temp,
        refresh: refresh,
        revoke: revoke,
      );

  test(
    'session-only is usable without vault and expired requests coalesce',
    () async {
      var count = 0;
      final s = session(
        refresh: (old) async {
          count++;
          return tokens(a, secret: 'new');
        },
      );
      await s.activate(tokens(a, expired: true));
      expect(await Future.wait([s.accessToken(a), s.accessToken(a)]), [
        'new',
        'new',
      ]);
      expect(count, 1);
      expect(store.records, isEmpty);
      expect(await temp.list().isEmpty, true);
    },
  );
  test('multiple clients re-read serialized rotating registration; other profiles remain isolated', () async {
    var count = 0;
    Future<ChatGptTokens> rotate(ChatGptTokens old) async {
      count++;
      expect(old.refreshToken, 'refresh-A');
      return tokens(a, secret: 'rotated');
    }

    final first = session(refresh: rotate), second = session(refresh: rotate);
    await first.activate(tokens(a, expired: true), remember: true);
    expect(await second.restore(a), true);
    expect(await Future.wait([first.accessToken(a), second.accessToken(a)]), [
      'rotated',
      'rotated',
    ]);
    expect(count, 1);
    final fresh = session();
    expect(await fresh.restore(b), false);
    expect(await fresh.restore(a), true);
    expect(await fresh.accessToken(a), 'rotated');
    await fresh.activate(tokens(b, secret: 'B'), remember: true);
    await expectLater(
      fresh.accessToken(a),
      fails(AppErrorCode.credentialScopeChanged),
    );
    await fresh.forget(a);
    expect(await fresh.accessToken(b), 'B');
    expect(await first.restore(a), false);
  });
  test(
    'late rotation after account switch never releases old bearer',
    () async {
      final start = Completer<void>(), finish = Completer<void>();
      final s = session(
        refresh: (old) async {
          start.complete();
          await finish.future;
          return tokens(a, secret: 'rotated');
        },
      );
      await s.activate(tokens(a, expired: true), remember: true);
      final rejected = expectLater(
        s.accessToken(a),
        fails(AppErrorCode.credentialScopeChanged),
      );
      await start.future;
      final switched = s.activate(tokens(b, secret: 'B'));
      finish.complete();
      await Future.wait([switched, rejected]);
      expect(await s.accessToken(b), 'B');
      final fresh = session();
      expect(await fresh.restore(a), true);
      expect(await fresh.accessToken(a), 'rotated');
    },
  );
  test('oversize record preserves existing protected envelope until explicit session-only choice', () async {
    final s = session();
    await s.activate(tokens(a), remember: true);
    final before = Map.of(store.records);
    await expectLater(
      s.activate(tokens(a, secret: 'X' * 2600), remember: true),
      fails(AppErrorCode.credentialTooLarge),
    );
    expect(store.records, before);
    await s.activate(tokens(a, secret: 'X' * 2600));
    expect(store.records, isEmpty);
    expect((await s.accessToken(a)).length, 2600);
  });
  test('split vault publishes all parts together and preserves legacy data on failure', () async {
    final s = session();
    await s.activate(tokens(a), remember: true);
    final key = store.root;
    await s.forget(a);
    final legacy = utf8.encode(
      jsonEncode({
        'version': 1,
        'registration': a.toJson(),
        'access': 'old',
        'refresh': 'old-refresh',
        'id': 'old-hint',
        'scopes': ['chatgpt.tokens.use.direct'],
        'expiresAt': DateTime.now()
            .toUtc()
            .add(const Duration(hours: 1))
            .toIso8601String(),
      }),
    );
    store.records[key] = legacy;
    expect(await s.restore(a), true);
    expect(await s.accessToken(a), 'old');
    for (final failure in ['$key.0.refresh', key]) {
      store.rejectKey = failure;
      await expectLater(
        s.activate(tokens(a), remember: true),
        fails(AppErrorCode.credentialStorageUnavailable),
      );
      expect(store.records, {key: legacy});
    }
    store.rejectKey = null;
    await s.activate(tokens(a, secret: 'B' * 2400), remember: true);
    final published = Map.of(store.records);
    store.rejectKey = key;
    await expectLater(
      s.activate(tokens(a), remember: true),
      fails(AppErrorCode.credentialStorageUnavailable),
    );
    expect(store.records, published);
    final fresh = session();
    expect(await fresh.restore(a), true);
    expect(await fresh.accessToken(a), 'B' * 2400);
    // Simulate leftovers from a terminated writer in the unpublished slot.
    store.records['$key.1.id'] = utf8.encode('unfinished');
    expect(await fresh.accessToken(a), 'B' * 2400);
    store.records.remove('$key.0.id');
    await expectLater(fresh.restore(a), fails(AppErrorCode.credentialInvalid));
    expect(await fresh.signOut(), false);
    expect(store.records, isEmpty);
  }, skip: !Platform.isWindows);

  test('transient error retains profile, terminal grant failure clears only affected identity', () async {
    var terminal = false;
    final s = session(
      refresh: (_) async => throw AppError(
        terminal
            ? AppErrorCode.modelAuthenticationFailed
            : AppErrorCode.modelTimeout,
      ),
    );
    await s.activate(tokens(b), remember: true);
    await s.activate(tokens(a, expired: true), remember: true);
    await expectLater(s.accessToken(a), fails(AppErrorCode.modelTimeout));
    expect(await session().restore(a), true);
    expect(await session().restore(b), true);
    terminal = true;
    await expectLater(
      s.accessToken(a),
      fails(AppErrorCode.modelAuthenticationFailed),
    );
    expect(s.registration, isNull);
    expect(await s.restore(a), false);
    expect(await s.restore(b), true);
    await s.activate(tokens(a), remember: true);
    expect(await s.accessToken(a), 'A');
  });
  test(
    'failed rotation publication never retries consumed token locally',
    () async {
      var count = 0;
      final s = session(
        refresh: (_) async {
          count++;
          return tokens(a, secret: 'new');
        },
      );
      await s.activate(tokens(a, expired: true), remember: true);
      store.rejectWrite = true;
      await expectLater(
        s.accessToken(a),
        fails(AppErrorCode.credentialStorageUnavailable),
      );
      expect(await s.accessToken(a), 'new');
      expect(count, 1);
      expect(store.records, isEmpty);
    },
  );
  test(
    'corrupt record preserved until deletion; signout reports remote failure',
    () async {
      final s = session(revoke: (_) async => false);
      await s.activate(tokens(a), remember: true);
      final key = store.root;
      store.records[key] = Uint8List.fromList([255]);
      await expectLater(s.restore(a), fails(AppErrorCode.credentialInvalid));
      expect(store.records[key], [255]);
      await s.forget(a);
      await s.activate(tokens(a), remember: true);
      expect(await s.signOut(), false);
      expect(s.registration, isNull);
      expect(store.records, isEmpty);
    },
  );
  test(
    'signing out during memory-only rotation revokes the replacement token',
    () async {
      final started = Completer<void>(), finish = Completer<void>();
      String? revoked;
      final s = session(
        refresh: (_) async {
          started.complete();
          await finish.future;
          return tokens(a, secret: 'rotated');
        },
        revoke: (value) async {
          revoked = value.refreshToken;
          return true;
        },
      );
      await s.activate(tokens(a, expired: true));
      final request = expectLater(
        s.accessToken(a),
        fails(AppErrorCode.credentialScopeChanged),
      );
      await started.future;
      final signedOut = s.signOut();
      finish.complete();
      await request;
      expect(await signedOut, true);
      expect(revoked, 'refresh-rotated');
      expect(s.registration, isNull);
    },
  );
  test(
    'attempting to restore a missing registration preserves active account',
    () async {
      final s = session();
      await s.activate(tokens(a, secret: 'active'), remember: true);
      expect(await s.restore(b), false);
      expect(s.registration, a);
      expect(await s.accessToken(a), 'active');
    },
  );

  test(
    'external process lock blocks remembered refresh until released',
    () async {
      final reached = Completer<void>();
      final s = session(
        refresh: (_) async {
          reached.complete();
          return tokens(a, secret: 'rotated');
        },
      );
      await s.activate(tokens(a, expired: true), remember: true);
      final file = await temp.list().single;
      // Independent process holds the same Win32 byte-range lock as the app.
      const script = r'''
$ErrorActionPreference='Stop'
$stream=[IO.File]::Open($env:STARMDCG_SYNTHETIC_LOCK,'Open','ReadWrite','ReadWrite')
try {
  $stream.Lock(0,1)
  [Console]::WriteLine('locked')
  [Console]::Out.Flush()
  Start-Sleep -Milliseconds 1500
} finally { $stream.Dispose() }
''';
      final child = await Process.start(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        environment: {'STARMDCG_SYNTHETIC_LOCK': file.path},
      );
      try {
        final ready = await child.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 10));
        expect(ready, 'locked');
        final access = s.accessToken(a);
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(reached.isCompleted, false);

        expect(await access.timeout(const Duration(seconds: 8)), 'rotated');
        expect(await child.exitCode, 0);
      } finally {
        child.kill();
        await child.exitCode;
      }
    },
    skip: !Platform.isWindows,
  );
}
