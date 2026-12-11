import 'package:flutter/services.dart';

import '../errors/app_error.dart';

const _channel = MethodChannel('starmd/diagnostics');

/// Saves a diagnostic snapshot as UTF-8 through Android's system document picker.
/// Returns false when the user dismisses the picker.
Future<bool> exportDiagnosticLog(String content) async {
  try {
    final saved = await _channel.invokeMethod<Object?>(
      'exportDiagnosticLog',
      content,
    );
    if (saved is bool) return saved;
  } on PlatformException {
    throw const AppError(AppErrorCode.storageFailed);
  } on MissingPluginException {
    throw const AppError(AppErrorCode.storageFailed);
  }
  throw const AppError(AppErrorCode.storageFailed);
}
