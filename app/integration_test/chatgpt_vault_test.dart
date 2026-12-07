import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/oauth/chatgpt_session.dart';
import 'package:starmd/oauth/chatgpt_types.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows generic credential capacity, atomic replacement and subscription restore',
    (_) async {
      const store = WindowsCredentialStore();
      final suffix = '${pid}_${DateTime.now().microsecondsSinceEpoch}';
      final raw = 'v1.oauth.capacity.$suffix'.replaceAll('_', '-');
      final temp = await Directory.systemTemp.createTemp('starmd-vault-probe-');
      final session = ChatGptSession(lockDirectory: temp);
      final identity = ChatGptRegistration(
        issuer: 'https://auth.openai.com',
        subject: 'synthetic',
        clientId: 'client-$suffix',
        hostId: 'host-$suffix',
      );
      try {
        final boundary = Uint8List(2560)..fillRange(0, 2560, 42);
        await store.write(raw, boundary);
        expect(await store.read(raw), boundary);
        await expectLater(
          store.write(raw, Uint8List(2561)),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.credentialTooLarge,
            ),
          ),
        );
        expect(await store.read(raw), boundary);
        await session.activate(
          ChatGptTokens(
            registration: identity,
            accessToken: 'A' * 2560,
            refreshToken: 'R' * 1800,
            idToken: 'I' * 2200,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            scopes: {'chatgpt.tokens.use.direct'},
          ),
          remember: true,
        );
        final restored = ChatGptSession(
          lockDirectory: temp,
          revoke: (tokens) async => tokens.refreshToken == 'R' * 1800,
        );
        expect(await restored.restore(identity), true);
        expect(await restored.accessToken(identity), 'A' * 2560);
        expect(restored.idTokenHint, 'I' * 2200);
        expect(await restored.signOut(), true);
        expect(await restored.restore(identity), false);
      } finally {
        await store.delete(raw);
        await session.forget(identity);
        await temp.delete(recursive: true);
      }
    },
  );
  const phase = String.fromEnvironment('STARMDCG_VAULT_PHASE');
  const run = String.fromEnvironment('STARMDCG_VAULT_RUN');
  if (phase.isNotEmpty) {
    testWidgets(
      'independent process remembers and rotates synthetic credentials ($phase)',
      (_) async {
        expect(['write', 'read'], contains(phase));
        expect(RegExp(r'^[a-zA-Z0-9-]{1,40}$').hasMatch(run), true);
        final dir = Directory(
          '${Directory.systemTemp.path}/starmd-cg-probe-$run',
        );
        final writer = File('${dir.path}/writer.pid');
        final identity = ChatGptRegistration(
          issuer: 'https://auth.openai.com',
          subject: 'synthetic-restart',
          clientId: 'probe-$run',
          hostId: 'probe-$run',
        );
        var rotations = 0;
        ChatGptTokens value(String label, int hours) => ChatGptTokens(
          registration: identity,
          accessToken: 'probe-access-$label',
          refreshToken: 'probe-refresh-$label',
          idToken: 'probe-id',
          scopes: {'chatgpt.tokens.use.direct'},
          expiresAt: DateTime.now().add(Duration(hours: hours)),
        );
        final session = ChatGptSession(
          lockDirectory: dir,
          refresh: (old) async {
            expect(old.refreshToken, 'probe-refresh-first');
            rotations++;
            return value('rotated', 1);
          },
        );
        if (phase == 'write') {
          await dir.create(recursive: true);
          await session.activate(value('first', -1), remember: true);
          try {
            await writer.writeAsString(pid.toString(), flush: true);
          } catch (_) {
            await session.forget(identity);
            rethrow;
          }
          return;
        }
        try {
          expect(int.parse(await writer.readAsString()), isNot(pid));
          expect(await session.restore(identity), true);
          expect(await session.accessToken(identity), 'probe-access-rotated');
          expect(rotations, 1);
          final check = ChatGptSession(lockDirectory: dir);
          expect(await check.restore(identity), true);
          expect(await check.accessToken(identity), 'probe-access-rotated');
        } finally {
          await session.forget(identity);
          if (await writer.exists()) await writer.delete();
          // The test-created directory contains only a PID and an empty lock.
          // Keep the lock file if another probe is still using this run.
          if (await dir.exists()) {
            await for (final file in dir.list()) {
              if (file is File &&
                  file.path.endsWith('.lock') &&
                  await file.length() == 0) {
                await file.delete();
              }
            }
            if (await dir.list().isEmpty) await dir.delete();
          }
        }
      },
    );
  }
}
