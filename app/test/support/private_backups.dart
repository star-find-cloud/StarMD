import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Read the published catalog without starting another app session, which
/// would promote active editing copies to recovery versions.
Future<List<({String path, String text, String kind})>> privateBackups(
  Directory managed,
) async {
  final directory = p.join(managed.path, 'backups');
  final index = File(p.join(directory, 'index.json'));
  if (!await index.exists()) return [];
  final data = jsonDecode(await index.readAsString()) as Map<String, dynamic>;
  final rows = (data['documents'] as List).cast<Map<String, dynamic>>();
  return [
    for (final row in rows)
      (
        path: row['path'] as String,
        kind: row['kind'] as String,
        text: await File(
          p.join(
            directory,
            row['id'] as String,
            '${p.basenameWithoutExtension(row['name'] as String)}.bak.md',
          ),
        ).readAsString(),
      ),
  ];
}
