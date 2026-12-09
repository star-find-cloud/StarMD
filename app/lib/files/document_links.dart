import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_store.dart';
import 'platform_files.dart';

/// Resolve against the current file, retaining the workspace's path policy.
String linkedMarkdownPath(String current, Uri uri) {
  if (uri.hasScheme ||
      uri.hasAuthority ||
      uri.path.startsWith('/') ||
      uri.pathSegments.any((s) => s.contains('/') || s.contains('\\'))) {
    throw const AppError(AppErrorCode.linkUnavailable);
  }
  final path = uri.path.isEmpty
      ? current
      : p.posix.normalize(
          p.posix.join(p.posix.dirname(current), uri.pathSegments.join('/')),
        );
  if (!DocumentStore.validRelativePath(path, markdownOnly: true)) {
    throw const AppError(AppErrorCode.linkUnavailable);
  }
  return path;
}

Future<void> openWebLink(Uri uri) async {
  if (!{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const AppError(AppErrorCode.linkUnavailable);
  }
  if (Platform.isAndroid) {
    await filesChannel.invokeMethod<void>('openWebLink', uri.toString());
    return;
  }
  if (Platform.isWindows) {
    final launch = DynamicLibrary.open('shell32.dll')
        .lookupFunction<
          IntPtr Function(
            IntPtr,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Int32,
          ),
          int Function(
            int,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Pointer<Utf16>,
            int,
          )
        >('ShellExecuteW');
    final address = uri.toString().toNativeUtf16();
    try {
      if (launch(0, nullptr, address, nullptr, nullptr, 1) > 32) return;
    } finally {
      malloc.free(address);
    }
  }
  throw const AppError(AppErrorCode.linkUnavailable);
}
