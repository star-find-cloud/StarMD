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
  testWidgets('directory menus and recycle bin on Windows', (tester) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final root = fixture.store.root;
    for (final name in ['Remove me', 'Restore me', 'Erase me']) {
      await fixture.store.createDirectory(name);
      await fixture.store.import('$name/file.md', [65]);
    }
    await tester.pumpWidget(StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    final strings = Strings(
      Localizations.localeOf(tester.element(find.byType(Home))).languageCode ==
          'zh',
    );
    Future<void> tapKey(String key) async {
      await tester.tap(find.text(strings.get(key)).last);
      if (const {'delete', 'purgeDirectory', 'emptyTrash'}.contains(key)) {
        // The progress indicator stays active until the user answers the dialog.
        for (
          var frame = 0;
          frame < 40 && find.text(strings.get('confirm')).evaluate().isEmpty;
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 300));
      } else {
        await tester.pumpAndSettle();
      }
    }

    Future<void> recycle(String name) async {
      await tester.longPress(find.text(name));
      await tester.pumpAndSettle();
      await tapKey('delete');
      expect(find.textContaining('30'), findsOneWidget);
      await tapKey('confirm');
      expect(find.text(name), findsNothing);
    }

    Future<void> openBin() async {
      await tapKey('me');
      await tapKey('trash');
    }

    Future<void> toTree() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('MD'));
      await tester.pumpAndSettle();
    }

    await tester.tap(
      find.text('Remove me'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tapKey('removeDirectory');
    expect(find.text('Remove me'), findsNothing);
    expect(await Directory(p.join(root.path, 'Remove me')).exists(), isTrue);
    await recycle('Restore me');
    await recycle('Erase me');
    await openBin();
    Future<void> itemMenu(String name) async {
      await tester.tap(
        find.byKey(ValueKey('trash-actions:${p.join(root.path, name)}')),
      );
      await tester.pumpAndSettle();
    }

    await itemMenu('Restore me');
    await tapKey('restoreDirectory');
    expect(
      await File(p.join(root.path, 'Restore me', 'file.md')).readAsBytes(),
      [65],
    );
    await itemMenu('Erase me');
    await tapKey('purgeDirectory');
    await tapKey('confirm');
    expect(find.text(strings.get('trashEmpty')), findsOneWidget);
    await toTree();
    await recycle('Restore me');
    await openBin();
    await tapKey('emptyTrash');
    await tapKey('confirm');
    expect(find.text(strings.get('trashEmpty')), findsOneWidget);
    expect(await Directory(p.join(root.path, 'Restore me')).exists(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
