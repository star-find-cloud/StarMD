import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'platform_files.dart';

/// Opens an existing workspace directory already resolved by DocumentStore.
Future<void> openInFileManager(Directory directory) async {
  if (!directory.isAbsolute ||
      !await directory.exists() ||
      !p.equals(await directory.resolveSymbolicLinks(), directory.path)) {
    throw const AppError(AppErrorCode.invalidPath);
  }
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        final windows = Platform.environment['SystemRoot'];
        if (windows == null) {
          throw const AppError(AppErrorCode.fileManagerUnavailable);
        }
        await Process.start(p.join(windows, 'explorer.exe'), [
          directory.path,
        ], mode: ProcessStartMode.detached);
      case TargetPlatform.android:
        await filesChannel.invokeMethod<void>('openDirectory', directory.path);
      default:
        throw const AppError(AppErrorCode.fileManagerUnavailable);
    }
  } on PlatformException catch (e) {
    throw AppError(
      e.code == 'invalid_directory'
          ? AppErrorCode.invalidPath
          : AppErrorCode.fileManagerUnavailable,
    );
  } on MissingPluginException {
    throw const AppError(AppErrorCode.fileManagerUnavailable);
  } on ProcessException {
    throw const AppError(AppErrorCode.fileManagerUnavailable);
  }
}
