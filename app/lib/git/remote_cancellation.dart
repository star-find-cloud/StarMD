import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';

/// A process-private flag lets a synchronous native worker check cancellation
/// without sharing native handles or killing an isolate during repository IO.
class RemoteCancellation {
  RemoteCancellation._(this._directory);
  final Directory _directory;
  String get path => p.join(_directory.path, 'cancel');
  bool get requested => File(path).existsSync();
  static Future<RemoteCancellation> create() async => RemoteCancellation._(
    await Directory.systemTemp.createTemp('starmd-operation-'),
  );
  Future<void> request() => File(path).writeAsString('cancel', flush: true);
  Future<void> dispose() async {
    if (!p.isWithin(
          Directory.systemTemp.absolute.path,
          _directory.absolute.path,
        ) ||
        !p.basename(_directory.path).startsWith('starmd-operation-') ||
        !p.equals(
          await _directory.resolveSymbolicLinks(),
          _directory.absolute.path,
        )) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final flag = File(path);
    if (await flag.exists()) await flag.delete();
    await _directory.delete(); // Non-recursive; never removes unknown content.
  }
}

bool remoteCancelled(String? path) => path != null && File(path).existsSync();
void checkRemoteCancellation(String? path) {
  if (remoteCancelled(path)) {
    throw const AppError(AppErrorCode.operationCancelled);
  }
}
