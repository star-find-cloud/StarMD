import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../core/errors/app_error.dart';
import 'wiki_store.dart';

typedef WikiChange = ({WikiRelation? before, WikiRelation? after});

bool sameRelation(WikiRelation? a, WikiRelation? b) =>
    jsonEncode(a?.fields) == jsonEncode(b?.fields);

class WikiRevision {
  WikiRevision(
    this.nonce,
    this.first,
    this.second,
    Map<String, WikiChange> changes,
  ) : changes = Map.unmodifiable(changes);
  final String nonce;
  final String? first, second;
  final Map<String, WikiChange> changes;

  String get payload => jsonEncode({
    for (final id in changes.keys.toList()..sort())
      id: [changes[id]!.before?.fields, changes[id]!.after?.fields],
  });
  String identity(String library) => sha256
      .convert(
        utf8.encode(jsonEncode([library, nonce, first, second, payload])),
      )
      .toString();

  static WikiRevision decode(
    String nonce,
    String? first,
    String? second,
    String payload,
  ) {
    final raw = jsonDecode(payload) as Map<String, dynamic>;
    WikiRelation? parse(String id, dynamic value) {
      if (value == null) return null;
      final row = WikiRelation.fromFields(value as List);
      if (row.id != id) {
        throw const AppError(AppErrorCode.mergeDraftIncompatible);
      }
      return row;
    }

    return WikiRevision(nonce, first, second, {
      for (final e in raw.entries)
        e.key: (
          before: parse(e.key, e.value[0]),
          after: parse(e.key, e.value[1]),
        ),
    });
  }
}

class WikiHistory {
  WikiHistory(this.store);
  final WikiStore store;

  /// An absent event or parent prevents replay, even if current rows are readable.
  bool get hasHistoryGap {
    final db = store.database;
    final tables = db.select(
      "SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('wiki_revisions','wiki_head')",
    );
    return tables.length != 2 ||
        db.select('SELECT 1 FROM wiki_head WHERE singleton=1').isEmpty ||
        db.select('PRAGMA foreign_key_check').isNotEmpty;
  }

  String get head =>
      store.database
              .select('SELECT revision_id FROM wiki_head WHERE singleton=1')
              .single
              .values
              .first
          as String;

  // Migration is invoked only on an owned writable file, including disposable
  // copies of old Git inputs. Equal v1 snapshots derive the same root.
  static Future<void> initialize(WikiStore store) async {
    final db = store.database;
    final tables = await Future.wait(
      [
        'wiki_revisions',
        'wiki_head',
      ].map((name) => rootBundle.loadString('assets/wiki/$name.sql')),
    );
    db.execute('BEGIN IMMEDIATE');
    try {
      if (db.userVersion == 1) {
        for (final sql in tables) {
          db.execute(sql);
        }
        final initial = WikiRevision('baseline', null, null, {
          for (final row in store.relations.values)
            row.id: (before: null, after: row),
        });
        final history = WikiHistory(store);
        final id = history._insert(initial);
        db.execute('INSERT INTO wiki_head VALUES (1,?)', [id]);
        db.userVersion = 2;
      }
      db.execute('COMMIT');
    } catch (_) {
      if (!db.autocommit) db.execute('ROLLBACK');
      rethrow;
    }
  }

  WikiRevision revision(String id) {
    final row = store.database.select(
      'SELECT * FROM wiki_revisions WHERE revision_id=?',
      [id],
    ).single;
    final revision = WikiRevision.decode(
      row['nonce'] as String,
      row['first_parent'] as String?,
      row['second_parent'] as String?,
      row['changes'] as String,
    );
    if (revision.identity(store.libraryId) != id) {
      throw const AppError(AppErrorCode.mergeDraftIncompatible);
    }
    return revision;
  }

  String _insert(WikiRevision revision) {
    final id = revision.identity(store.libraryId);
    store.database.execute(
      'INSERT INTO wiki_revisions VALUES (?,?,?,?,?) ON CONFLICT(revision_id) DO NOTHING',
      [id, revision.first, revision.second, revision.payload, revision.nonce],
    );
    return id;
  }

  /// Newest first, retaining both parents. The traversal is iterative for
  /// long offline histories. Shared ancestors can terminate a traversal.
  Map<String, WikiRevision> ancestors(
    String tip, {
    Set<String> stop = const {},
  }) {
    final out = <String, WikiRevision>{};
    final pending = [tip];
    while (pending.isNotEmpty) {
      final id = pending.removeLast();
      if (stop.contains(id) || out.containsKey(id)) continue;
      final r = revision(id);
      out[id] = r;
      if (r.first != null) pending.add(r.first!);
      if (r.second != null) pending.add(r.second!);
    }
    return out;
  }

  /// Copy missing ancestors in foreign-key order inside the caller's transaction.
  void _receive(WikiHistory other, String tip) {
    final stack = [(tip, false)];
    while (stack.isNotEmpty) {
      final (id, parentsReady) = stack.removeLast();
      if (store.database.select(
        'SELECT 1 FROM wiki_revisions WHERE revision_id=?',
        [id],
      ).isNotEmpty) {
        continue;
      }
      final r = other.revision(id);
      if (parentsReady) {
        _insert(r);
        continue;
      }
      stack.add((id, true));
      if (r.first != null) stack.add((r.first!, false));
      if (r.second != null) stack.add((r.second!, false));
    }
  }

  String write(
    String expected,
    Map<String, WikiRelation?> updates, {
    WikiHistory? merged,
    String? otherHead,
    bool fastForward = false,
    bool reviewTogether = false,
  }) {
    final db = store.database;
    db.execute('BEGIN IMMEDIATE');
    try {
      if (head != expected ||
          merged?.head != otherHead ||
          merged != null && merged.store.libraryId != store.libraryId) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      if (merged != null) _receive(merged, otherHead!);
      final changes = <String, WikiChange>{};
      for (final e in updates.entries) {
        final row = db.select(
          'SELECT relation_id,concept,document_path,excerpt_digest,claim,facet,heading_path FROM wiki_relations WHERE relation_id=?',
          [e.key],
        ).firstOrNull;
        final before = row == null
            ? null
            : WikiRelation.fromFields(row.values.toList());
        final after = e.value;
        if (sameRelation(before, after)) continue;
        if (after == null) {
          db.execute('DELETE FROM wiki_relations WHERE relation_id=?', [e.key]);
        } else {
          after.validate();
          if (e.key != after.id) {
            throw const AppError(AppErrorCode.invalidInput);
          }
          db.execute(
            'INSERT OR REPLACE INTO wiki_relations VALUES (?,?,?,?,?,?,?)',
            after.fields,
          );
        }
        changes[e.key] = (before: before, after: after);
      }
      var tip = expected;
      if (fastForward) {
        if (merged == null ||
            !merged.ancestors(otherHead!).containsKey(expected)) {
          throw const AppError(AppErrorCode.mergeStale);
        }
        final target = merged.store.relations;
        final actual = store.relations;
        if (target.length != actual.length ||
            !target.entries.every(
              (e) => sameRelation(e.value, actual[e.key]),
            )) {
          throw const AppError(AppErrorCode.mergeStale);
        }
        tip = otherHead;
        db.execute('UPDATE wiki_head SET revision_id=?', [tip]);
      } else if (changes.isNotEmpty ||
          otherHead != null && otherHead != expected) {
        tip = _insert(
          WikiRevision(
            reviewTogether ? 'group:${wikiId()}' : wikiId(),
            expected,
            otherHead,
            changes,
          ),
        );
        db.execute('UPDATE wiki_head SET revision_id=?', [tip]);
      }
      db.execute('COMMIT');
      return tip;
    } catch (_) {
      if (!db.autocommit) db.execute('ROLLBACK');
      rethrow;
    }
  }
}
