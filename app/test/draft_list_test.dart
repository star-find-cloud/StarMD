import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/ui/draft_list.dart';
import 'package:starmd/ui/prototype_widgets.dart';

// Pure in-memory access probes, including unavailable and delayed responses.
class _Draft extends DocumentDraft {
  _Draft(String path, {this.access = DraftAccess.unchanged, super.editedAt})
    : super(p.absolute('draft-list-fixture'), path, const [], 'draft', 1);

  final DraftAccess access;
  int probes = 0;
  Completer<DraftAccess>? delay;

  @override
  Future<DraftAccess> inspect() {
    probes++;
    return delay?.future ?? Future.value(access);
  }
}

Future<Future<DocumentDraft?> Function()> _open(
  WidgetTester tester,
  List<_Draft> drafts, {
  bool dark = false,
  bool narrow = false,
  _Draft? detached,
}) async {
  await tester.binding.setSurfaceSize(
    narrow ? const Size(320, 740) : const Size(900, 1100),
  );
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      locale: Locale(narrow ? 'zh' : 'en'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: const SizedBox.shrink(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
        child: child!,
      ),
    ),
  );
  await tester.pumpAndSettle();
  final result = navigator.currentState!.push<DocumentDraft>(
    MaterialPageRoute(
      builder: (_) => DraftListPage(
        drafts: drafts,
        workspaceLabel: (_) => narrow ? '中文项目名称很长' * 6 : 'Project',
        canOpen: (draft) => draft != detached,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return () => result;
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'Chinese paths and 200% text remain usable at 320px, dark=$dark',
      (tester) async {
        final draft = _Draft(
          '${'长目录名称/' * 18}${'超长文档名' * 10}.md',
          editedAt: DateTime.utc(2026, 12, 1, 4, 9),
          access: DraftAccess.changed,
        );
        final result = await _open(tester, [draft], dark: dark, narrow: true);
        expect(find.text('草稿'), findsOneWidget);
        expect(find.text(p.basename(draft.localPath!)), findsOneWidget);
        expect(find.text('中文项目名称很长' * 6), findsOneWidget);
        expect(find.byTooltip(draft.localPath!), findsOneWidget);
        final edited = find.textContaining('编辑于');
        final context = tester.element(edited);
        final date = MaterialLocalizations.of(context)
            .formatCompactDate(draft.editedAt!.toLocal());
        expect(tester.widget<Text>(edited).data, contains(date));
        expect(tester.widget<Text>(edited).style!.color, context.secondaryText);
        final status = find.text('可访问 · 外部已修改');
        expect(
          tester.widget<Text>(status).style!.color,
          Theme.of(context).colorScheme.error,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(ValueKey('draft-row:${draft.key}')));
        await tester.pumpAndSettle();
        expect(await result(), same(draft));
      },
    );
  }

  testWidgets(
    'same names stay distinct and detached rows return a preview target',
    (tester) async {
      final drafts = [
        for (final access in DraftAccess.values)
          _Draft('${access.name}/same.md', access: access),
        _Draft('detached/same.md'),
      ];
      final result = await _open(tester, drafts, detached: drafts.last);
      expect(find.text('Unknown edit time'), findsNWidgets(drafts.length));
      for (final label in [
        'Available · Unchanged',
        'Available · Changed externally',
        'Available · Matches draft',
        'File missing',
        'File unavailable',
        'Workspace unavailable',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(drafts.last.probes, 0);
      final detached = find.byKey(ValueKey('draft-row:${drafts.last.key}'));
      await tester.ensureVisible(detached);
      await tester.tap(detached);
      await tester.pumpAndSettle();
      expect(await result(), same(drafts.last));
    },
  );

  testWidgets(
    'only visible rows inspect their files and late results are harmless',
    (tester) async {
      final drafts = List.generate(200, (i) => _Draft('$i.md'));
      final pending = Completer<DraftAccess>();
      drafts.first.delay = pending;
      final result = await _open(tester, drafts);
      expect(find.text('Checking file…'), findsOneWidget);
      expect(drafts.first.probes, 1);
      expect(drafts.last.probes, 0);
      await tester.tap(find.byKey(ValueKey('draft-row:${drafts.first.key}')));
      await tester.pumpAndSettle();
      expect(await result(), same(drafts.first));
      pending.complete(DraftAccess.changed);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty journal has a localized empty state', (tester) async {
    await _open(tester, []);
    expect(find.text('No drafts'), findsOneWidget);
  });
}
