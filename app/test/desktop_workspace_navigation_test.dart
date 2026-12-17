import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ui/desktop_workspace_navigation.dart';

void main() {
  testWidgets('rail marks the current destination in both themes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      const rail = ValueKey('desktop-navigation');
      const ai = ValueKey('desktop-tab:2');
      const account = ValueKey('desktop-tab:3');
      var selected = 0;
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  height: 420,
                  child: StatefulBuilder(
                    builder: (context, setState) => DesktopWorkspaceNavigation(
                      labels: const ['MD', 'Git', 'AI', 'Me'],
                      selected: selected,
                      onSelect: (index) => setState(() => selected = index),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(rail)).width, 62);
        expect(
          tester.getBottomLeft(find.byKey(rail)).dy -
              tester.getBottomLeft(find.byKey(account)).dy,
          12,
        );
        await tester.tap(find.byKey(ai));
        await tester.pumpAndSettle();
        expect(selected, 2);
        expect(
          tester
              .getSemantics(find.byKey(ai))
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          Tristate.isTrue,
        );
        expect(tester.takeException(), isNull);
      }
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('short windows can scroll to the account destination', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              height: 110,
              child: DesktopWorkspaceNavigation(
                labels: const ['MD', 'Git', 'AI', 'Me'],
                selected: 0,
                onSelect: (index) => selected = index,
              ),
            ),
          ),
        ),
      ),
    );
    final account = find.byKey(const ValueKey('desktop-tab:3'));
    expect(account.hitTestable(), findsNothing);
    await tester.ensureVisible(account);
    await tester.pumpAndSettle();
    expect(account.hitTestable(), findsOneWidget);
    await tester.tap(account);
    expect(selected, 3);
    expect(tester.takeException(), isNull);
  });
}
