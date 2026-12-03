import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'platform_files.dart';

/// Reveals a file in Explorer, or browses its parent on Android.
Future<void> openInFileManager(FileSystemEntity target) async {
  try {
    if (!target.isAbsolute ||
        (target is! Directory && target is! File) ||
        !await target.exists() ||
        !p.equals(await target.resolveSymbolicLinks(), target.path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        final windows = Platform.environment['SystemRoot'];
        if (windows == null) {
          throw const AppError(AppErrorCode.fileManagerUnavailable);
        }
        await Process.start(p.join(windows, 'explorer.exe'), [
          if (target is File) '/select,',
          target.path,
        ], mode: ProcessStartMode.detached);
      case TargetPlatform.android:
        await filesChannel.invokeMethod<void>(
          'openDirectory',
          target is File ? target.parent.path : target.path,
        );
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
  } on FileSystemException {
    throw const AppError(AppErrorCode.invalidPath);
  }
}

/// Lets Android's document picker resolve the location of a single SAF grant.
Future<void> showLinkedDocumentLocation(String uri) async {
  try {
    await filesChannel.invokeMethod<void>('showLinkedDocumentLocation', uri);
  } on PlatformException catch (e) {
    throw AppError(
      e.code == 'access'
          ? AppErrorCode.linkAccessLost
          : AppErrorCode.fileManagerUnavailable,
    );
  } on MissingPluginException {
    throw const AppError(AppErrorCode.fileManagerUnavailable);
  }
}
