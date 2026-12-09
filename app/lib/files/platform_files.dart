import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const filesChannel = MethodChannel('dev.starmd/files');

/// Android may expose the private files directory through a system path alias.
/// Resolve only that trusted parent; the workspace itself still gets checked.
Future<Directory> platformWorkspaceRoot() async {
  final root = Directory((await filesChannel.invokeMethod<String>('root'))!);
  if (defaultTargetPlatform != TargetPlatform.android) return root;
  final parent = await root.parent.resolveSymbolicLinks();
  return Directory(p.join(parent, p.basename(root.path)));
}

/// Windows returns only the directory explicitly selected by the user.
Future<String?> pickWorkspaceDirectory() =>
    filesChannel.invokeMethod<String>('pickDirectory');

/// Android returns authorized bytes; Windows returns a user-selected path whose
/// file I/O stays asynchronous in Dart. Neither path is recorded in metadata.
Future<Map<String, dynamic>?> pickDocument() async {
  final result = await filesChannel.invokeMapMethod<String, dynamic>('pick');
  if (result == null || result['bytes'] != null) return result;
  final file = File(result['path'] as String);
  if (await file.length() > 16 * 1024 * 1024) {
    throw const FileSystemException('import_limit');
  }
  return {'name': result['name'], 'bytes': await file.readAsBytes()};
}
