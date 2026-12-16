import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _ChmodNative = Int32 Function(Pointer<Utf8>, Uint32);
typedef _Chmod = int Function(Pointer<Utf8>, int);

final _chmod = !Platform.isWindows
    ? DynamicLibrary.process().lookupFunction<_ChmodNative, _Chmod>('chmod')
    : null;

/// Apply POSIX permission bits to a file exclusively created by the storage
/// adapter. Windows replacement inherits the platform's existing ACL handling.
void setWorkspaceFileMode(String path, int? mode) {
  if (mode == null || Platform.isWindows) return;
  using((arena) {
    if (_chmod!(path.toNativeUtf8(allocator: arena), mode & 511) != 0) {
      throw FileSystemException('Unable to retain file permissions', path);
    }
  });
}
