import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/ui/remote_access_dialog.dart';

import 'credential_vault_test.dart' show MemoryCredentialStore;

void main() {
  testWidgets(
    'storage failure keeps secret and permits explicit operation-only retry',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(WindowsCredentialStore.channel, (
        _,
      ) async {
        throw PlatformException(
          code: 'unavailable',
          message: 'SYNTHETIC_SENTINEL',
        );
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          WindowsCredentialStore.channel,
          null,
        ),
      );
      RemoteRequest? request;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  request = await showDialog<RemoteRequest>(
                    context: context,
                    builder: (_) => const RemoteAccessDialog(
                      url: 'https://example.invalid/repo',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'alice');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'synthetic');
      await tester.ensureVisible(find.text('Remember on this device'));
      await tester.tap(find.text('Remember on this device'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pull').last);
      await tester.pumpAndSettle();
      expect(request, isNull);
      expect(
        find.textContaining('System credential storage is unavailable'),
        findsOneWidget,
      );
      expect(find.textContaining('SYNTHETIC_SENTINEL'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'synthetic',
      );
      await tester.ensureVisible(find.text('Remember on this device'));
      await tester.tap(find.text('Remember on this device'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pull').last);
      await tester.pumpAndSettle();
      expect(request!.access.password, 'synthetic');
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'default is operation-only; explicit remember, load, endpoint change and delete',
    (tester) async {
      final memory = MemoryCredentialStore();
      final vault = CredentialVault(memory);
      RemoteRequest? request;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  request = await showDialog<RemoteRequest>(
                    context: context,
                    builder: (_) => RemoteAccessDialog(credentials: vault),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final finder = find.text(label).last;
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(finder);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> form() async {
        await tap('open');
        await tester.enterText(
          find.byType(TextField).at(0),
          'https://example.invalid/repo',
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).at(1), 'alice');
        await tester.pumpAndSettle();
      }

      await form();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('remember-credential')),
            )
            .value,
        false,
      );
      await tester.enterText(find.byType(TextField).at(2), 'synthetic');
      await tap('Clone and open');
      expect(request!.access.password, 'synthetic');
      expect(memory.writes, 0);
      await form();
      await tester.enterText(find.byType(TextField).at(2), 'synthetic');
      await tap('Remember on this device');
      await tap('Clone and open');
      expect(memory.writes, 1);
      await form();
      await tap('Use saved credential');
      expect(
        tester.widget<TextField>(find.byType(TextField).at(2)).controller!.text,
        'synthetic',
      );
      await tester.enterText(
        find.byType(TextField).first,
        'https://other.invalid/repo',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).at(2)).controller!.text,
        '',
      );
      await tap('Use saved credential');
      expect(find.textContaining('No saved credential exists'), findsOneWidget);
      // Bring the address back into view before synthetic Windows text input.
      await tester.ensureVisible(find.byType(TextField).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField).first);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(
        find.byType(TextField).first,
        'https://example.invalid/repo',
      );
      await tester.pumpAndSettle();
      await tap('Delete local credential');
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'https://example.invalid/repo',
      );
      expect(memory.deletes, [
        CredentialScope(
          CredentialPurpose.git,
          'https://example.invalid/repo',
          'alice',
        ).reference,
      ]);
      expect(memory.values, isEmpty);
      expect(find.textContaining('does not revoke'), findsOneWidget);
      await tap('Cancel');
      await tester.pumpWidget(const SizedBox());
    },
  );
}
