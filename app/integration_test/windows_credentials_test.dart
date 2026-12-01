import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/credentials/credential_vault.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows credential store persists only exact synthetic scopes across processes',
    (tester) async {
      final folder = Platform.environment['STARMDS_EVIDENCE']!;
      final marker = File('$folder/credential-restart.json');
      const vault = CredentialVault();
      const values = {'apiKey': 'SYNTHETIC-ONLY-W05-中文'};
      if (Platform.environment['STARMDS_CREDENTIAL_PHASE'] == 'read') {
        final data =
            jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
        final endpoint = data['endpoint'] as String;
        expect(endpoint.startsWith('https://starmd-synthetic.invalid/'), true);
        expect(data['pid'], isNot(pid));
        final scope = CredentialScope(
          CredentialPurpose.model,
          endpoint,
          'synthetic',
        );
        try {
          expect(await vault.read(scope), values);
          await vault.forget(scope);
          expect(await vault.read(scope), isNull);
          await File('$folder/credential-restart-result.json').writeAsString(
            jsonEncode({
              'writerPid': data['pid'],
              'readerPid': pid,
              'readAfterRestart': true,
              'deleted': true,
            }),
          );
        } finally {
          await vault.forget(scope);
        }
        return;
      }
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final scope = CredentialScope(
        CredentialPurpose.model,
        'https://starmd-synthetic.invalid/$id',
        'synthetic',
      );
      final other = CredentialScope(
        CredentialPurpose.git,
        scope.endpoint,
        'synthetic',
      );
      var retained = false;
      try {
        expect(await vault.read(scope), isNull);
        await vault.remember(scope, values);
        expect(await vault.read(scope), values);
        expect(await vault.read(other), isNull);
        const adapter = WindowsCredentialStore();
        await adapter.write(other.reference, Uint8List.fromList([1, 2, 255]));
        await expectLater(
          vault.read(other),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.credentialInvalid,
            ),
          ),
        );
        expect(await adapter.read(other.reference), [1, 2, 255]);
        await expectLater(
          adapter.write(other.reference, Uint8List(2561)),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.credentialTooLarge,
            ),
          ),
        );
        await vault.forget(other);
        expect(await vault.read(other), isNull);
        await marker.writeAsString(
          jsonEncode({'endpoint': scope.endpoint, 'pid': pid}),
        );
        retained = true;
      } finally {
        await vault.forget(other);
        if (!retained) await vault.forget(scope);
      }
    },
  );
}
