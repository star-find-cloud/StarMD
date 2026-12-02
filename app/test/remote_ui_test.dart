import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ui/remote_access_dialog.dart';

void main() {
  testWidgets('import form switches HTTP HTTPS SSH and rejects unsafe URL', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<RemoteRequest>(
                context: context,
                builder: (_) => const RemoteAccessDialog(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final url = find.byType(TextField).first;
    for (final field in [url, find.byType(TextField).at(1)]) {
      await tester.showKeyboard(field);
      final config = tester.testTextInput.setClientArgs!;
      expect(config['inputType'], TextInputType.text.toJson());
      expect(config['enableSuggestions'], isTrue);
      expect(config['obscureText'], isFalse);
      expect(config['autocorrect'], isFalse);
    }
    await tester.enterText(url, 'http://example.invalid/project.git');
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('Unencrypted HTTP'), findsOneWidget);
    await tester.enterText(url, 'ssh://git@example.invalid/project.git');
    await tester.pumpAndSettle();
    expect(find.text('Select SSH public key'), findsOneWidget);
    expect(find.text('Select SSH private key'), findsOneWidget);
    await tester.tap(find.text('Clone and open'));
    await tester.pumpAndSettle();
    expect(find.byType(RemoteAccessDialog), findsOneWidget);
    await tester.enterText(
      url,
      'https://user:secret@example.invalid/project.git',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clone and open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter a valid HTTP(S)'), findsOneWidget);
    final secret = tester.widgetList<TextField>(find.byType(TextField)).last;
    expect(secret.obscureText, true);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(RemoteAccessDialog), findsNothing);
  });
}
