import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('right click opens the selected folder in Windows File Explorer', (
    tester,
  ) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    const name = '目录 & notes';
    await fixture.store.createDirectory(name);
    await fixture.store.import('$name/item.md', [65]);
    await tester.pumpWidget(StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    final strings = Strings(
      Localizations.localeOf(tester.element(find.byType(Home))).languageCode ==
          'zh',
    );
    await tester.tap(
      find.text(name),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    void expectWhiteSurface(Finder label) {
      final surface = tester
          .widgetList(
            find.ancestor(
              of: label,
              matching: find.byWidgetPredicate(
                (w) => w is PhysicalShape || w is PhysicalModel,
              ),
            ),
          )
          .first;
      final color = surface is PhysicalShape
          ? surface.color
          : (surface as PhysicalModel).color;
      expect(color, const Color(0xffffffff));
    }

    final openInExplorer = find.text(strings.get('openInExplorer'));
    expectWhiteSurface(openInExplorer);
    await tester.tap(openInExplorer);
    await tester.pumpAndSettle();

    // Verify Explorer actually navigated and close only this fixture's window.
    final result = await Process.run(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"""
      $shell = New-Object -ComObject Shell.Application
      $deadline = [DateTime]::UtcNow.AddSeconds(15)
      do {
        foreach ($window in $shell.Windows()) {
          if ($window.Document.Folder.Self.Path -eq $env:STARMDS_SELECTED_FOLDER) {
            $window.Quit()
            exit 0
          }
        }
        Start-Sleep -Milliseconds 200
      } while ([DateTime]::UtcNow -lt $deadline)
      exit 1
    """,
      ],
      environment: {
        'STARMDS_SELECTED_FOLDER': p.join(fixture.store.root.path, name),
      },
    );
    expect(
      result.exitCode,
      0,
      reason: 'Explorer did not show the selected directory.',
    );
    expect(find.text(name), findsOneWidget);
    await tester.tap(find.text('AI'));
    await tester.pumpAndSettle();
    for (final key in ['chooseDocument', 'chatFolder']) {
      await tester.tap(find.byKey(const ValueKey('chatContext')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.get(key)));
      await tester.pumpAndSettle();
      expectWhiteSurface(find.text(strings.get(key)));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
  });
}
