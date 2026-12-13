import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'wiki_history.dart';
import 'wiki_check.dart';

String wikiId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

const wikiSnapshotPath = DocumentStore.wikiSnapshotPath;

/// Worktrees have independent runtime files even when they share Git objects.
File wikiRuntimeFile(Directory privateRoot, Directory worktree) {
  final canonical = worktree.resolveSymbolicLinksSync();
  final key = sha256.convert(
    utf8.encode(Platform.isWindows ? canonical.toLowerCase() : canonical),
  );
  return File(
    p.join(privateRoot.path, 'wiki', key.toString(), 'runtime.sqlite'),
  );
}

class WikiRelation {
  const WikiRelation(
    this.id,
    this.concept,
    this.path,
    this.digest,
    this.claim, {
    this.facet = 'reference',
    this.headingPath = '[]',
    this.check,
  });
  final String id, concept, path, digest, claim, facet, headingPath;
  final WikiCheck? check;
  WikiRelation checked(WikiCheck value) => WikiRelation(
    id,
    concept,
    path,
    digest,
    claim,
    facet: facet,
    headingPath: headingPath,
    check: value,
  );
  List<String> get fields => [
    id,
    concept,
    path,
    digest,
    claim,
    facet,
    headingPath,
    if (check != null) jsonEncode(check!.json),
  ];

  factory WikiRelation.fromFields(List<Object?> fields) {
    if ((fields.length != 7 && fields.length != 8) ||
        fields.any((v) => v is! String)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    final row = WikiRelation(
      fields[0] as String,
      fields[1] as String,
      fields[2] as String,
      fields[3] as String,
      fields[4] as String,
      facet: fields[5] as String,
      headingPath: fields[6] as String,
      check: fields.length == 8
          ? WikiCheck.decode(jsonDecode(fields[7] as String))
          : null,
    );
    row.validate();
    return row;
  }

  void validate() {
    if (id.isEmpty ||
        concept.trim().isEmpty ||
        facet.trim().isEmpty ||
        (jsonDecode(headingPath) as List).any((v) => v is! String) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
        fields.any((v) => v.contains('\u0000')) ||
        id.length > 256 ||
        !DocumentStore.validRelativePath(path, markdownOnly: true)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
  }
}

class WikiStore {
  WikiStore._(this.database);
  final Database database;
  static const version = 3;

  static Future<WikiStore> open(
    File file, {
    bool create = false,
    bool writable = false,
    WikiStore? checkpoint,
  }) async {
    if (checkpoint != null) {
      if (!create) {
        throw ArgumentError('A checkpoint requires a fresh database');
      }
      await file.create(exclusive: true);
    }
    if (create) file.parent.createSync(recursive: true);
    final db = sqlite3.open(
      file.path,
      mode: create
          ? OpenMode.readWriteCreate
          : writable
          ? OpenMode.readWrite
          : OpenMode.readOnly,
    );
    try {
      db.execute('PRAGMA trusted_schema=OFF');
      db.execute('PRAGMA foreign_keys=ON');
      if (db.select('PRAGMA foreign_keys').single.values.first != 1) {
        throw const AppError(AppErrorCode.storageFailed);
      }
      final schema = db.userVersion;
      if (schema == 0 &&
          create &&
          db.select('SELECT name FROM sqlite_schema').isEmpty) {
        final tables = await Future.wait(
          [
            'wiki_metadata',
            'wiki_relations',
          ].map((name) => rootBundle.loadString('assets/wiki/$name.sql')),
        );
        db.execute('BEGIN IMMEDIATE');
        try {
          for (final sql in tables) {
            db.execute(sql);
          }
          db.execute('INSERT INTO wiki_metadata VALUES (1, ?)', [
            checkpoint?.libraryId ?? wikiId(),
          ]);
          if (checkpoint != null) {
            for (final row in checkpoint.relations.values) {
              db.execute(
                'INSERT INTO wiki_relations VALUES (?,?,?,?,?,?,?)',
                row.fields.take(7).toList(),
              );
            }
          }
          db.userVersion = 1;
          db.execute('COMMIT');
        } catch (_) {
          if (!db.autocommit) db.execute('ROLLBACK');
          rethrow;
        }
      } else if (schema != version && schema != 1 && schema != 2) {
        throw const AppError(AppErrorCode.wikiSchemaUnsupported);
      }
      final store = WikiStore._(db);
      store.libraryId;
      if (writable || create) {
        if (db.userVersion < 3) {
          final sql = await rootBundle.loadString(
            'assets/wiki/wiki_checks.sql',
          );
          db.execute('BEGIN IMMEDIATE');
          try {
            db.execute(sql);
            if (checkpoint != null) {
              for (final row in checkpoint.relations.values) {
                store.writeCheck(row);
              }
            }
            if (db.userVersion == 2) db.userVersion = 3;
            db.execute('COMMIT');
          } catch (_) {
            if (!db.autocommit) db.execute('ROLLBACK');
            rethrow;
          }
          if (db.userVersion == 1) {
            await WikiHistory.initialize(store);
            db.userVersion = 3;
          }
        }
        db.execute('PRAGMA journal_mode=WAL');
      }
      return store;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  String get libraryId =>
      database
              .select('SELECT library_id FROM wiki_metadata WHERE singleton=1')
              .single['library_id']
          as String;

  String get _query {
    const cols =
        'r.relation_id,r.concept,r.document_path,r.excerpt_digest,r.claim,r.facet,r.heading_path';
    if (database.userVersion < 3 &&
        database
            .select("SELECT 1 FROM sqlite_schema WHERE name='wiki_checks'")
            .isEmpty) {
      return 'SELECT $cols FROM wiki_relations r';
    }
    return 'SELECT $cols,c.payload FROM wiki_relations r LEFT JOIN wiki_checks c ON r.relation_id=c.relation_id';
  }

  WikiRelation? relation(String id) {
    final row = database.select('$_query WHERE r.relation_id=?', [
      id,
    ]).firstOrNull;
    return row == null
        ? null
        : WikiRelation.fromFields(row.values.nonNulls.toList());
  }

  void writeCheck(WikiRelation row) {
    if (row.check != null) {
      database.execute('INSERT INTO wiki_checks VALUES (?,?)', [
        row.id,
        jsonEncode(row.check!.json),
      ]);
    }
  }

  Map<String, WikiRelation> get relations => {
    for (final row in database.select(_query))
      row['relation_id'] as String: WikiRelation.fromFields(
        row.values.nonNulls.toList(),
      ),
  };

  /// Writes a fresh standalone file. Callers publish it after rechecking Git.
  Future<void> snapshot(File destination) async {
    await destination.create(exclusive: true);
    try {
      database.execute('VACUUM INTO ?', [destination.path]);
      final copy = await open(destination);
      try {
        if (copy.libraryId != libraryId ||
            copy.database
                    .select('PRAGMA integrity_check')
                    .single
                    .values
                    .first !=
                'ok' ||
            copy.database.select('PRAGMA foreign_key_check').isNotEmpty) {
          throw const AppError(AppErrorCode.storageFailed);
        }
      } finally {
        copy.close();
      }
    } catch (_) {
      await destination.delete();
      rethrow;
    }
  }

  void close() => database.close();
}
