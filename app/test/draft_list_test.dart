import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/ui/backup_list.dart';

import 'support/isolated_workspace.dart';

void main() {
  test(
    'same-name linked targets include the location without URI secrets',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final catalog = DocumentBackups(
        Directory('${fixture.container.path}/managed'),
      );
      final labels = <String>{};
      for (final folder in ['north', 'south']) {
        final link = LinkedDocument.fromMap({
          'name': 'same.md',
          'uri': 'content://provider/$folder/same.md?token=private#secret',
        });
        await catalog.protect(
          fixture.store.root.path,
          link.key,
          [],
          name: link.name,
        );
        final entry = (await catalog.list()).singleWhere(
          (e) => e.path == link.key,
        );
        final label = backupPath(entry, link);
        expect(label, contains('provider/$folder/same.md'));
        expect(label, isNot(contains('private')));
        expect(label, isNot(contains('secret')));
        labels.add(label);
      }
      expect(labels, hasLength(2));
    },
  );
  for (final dark in [false, true]) {
    testWidgets('Long paths at 320px and 200% type, dark=$dark', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final root = fixture.store.root.absolute.path;
      final path = '${'长目录名称/' * 18}中文文档.md';
      final entries = (await tester.runAsync(() async {
        final catalog = DocumentBackups(
          Directory('${fixture.container.path}/managed'),
        );
        await catalog.protect(root, path, [1], previous: true);
        await catalog.protect(root, path, [], previous: true);
        return catalog.list();
      }))!;
      DocumentBackup? selected;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: ThemeData(
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
          locale: const Locale('zh'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh')],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: const SizedBox(),
        ),
      );
      navigator.currentState!
          .push<DocumentBackup>(
            MaterialPageRoute(
              builder: (_) =>
                  BackupListPage(entries: entries, project: '中文项目名称很长' * 6),
            ),
          )
          .then((value) => selected = value);
      await tester.pumpAndSettle();
      expect(find.text('备份与恢复'), findsOneWidget);
      final row = find.byKey(ValueKey('backup-$path-previous'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: row, matching: find.text(path)),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(selected?.id, entries.first.id);
      expect(tester.takeException(), isNull);
    });
  }
}
