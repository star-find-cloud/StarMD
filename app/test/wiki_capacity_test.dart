import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_store.dart';

import 'wiki_history_test.dart' show rule;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('SQLITE_FULL during a transaction preserves prior rows and history on reopen', () async {
    final dir = await Directory.systemTemp.createTemp('wiki-quota');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/runtime');
    final initial = await WikiStore.open(file, create: true);
    late String tip;
    try {
      final history = WikiHistory(initial);
      tip = history.write(history.head, {'first': rule('first', 'original')});
      final pages =
          initial.database.select('PRAGMA page_count').single.values.first
              as int;
      initial.database.execute('PRAGMA max_page_count=$pages');
      expect(
        () => history.write(tip, {
          'first': rule('first', 'intermediate'),
          'large': rule('large', 'x' * 1048576),
        }),
        throwsA(
          isA<SqliteException>().having((e) => e.resultCode, 'SQLITE_FULL', 13),
        ),
      );
    } finally {
      initial.close();
    }
    final reopened = await WikiStore.open(file, writable: true);
    try {
      final history = WikiHistory(reopened);
      expect(history.head, tip);
      expect(reopened.relations.values.single.claim, 'original');
      history.write(tip, {'first': rule('first', 'retried')});
      expect(reopened.relations.values.single.claim, 'retried');
    } finally {
      reopened.close();
    }
  });
}
