import 'dart:io';

import 'package:flutter/services.dart';

const filesChannel = MethodChannel('dev.starmd/files');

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
