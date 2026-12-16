// The file identity is independent of its contents and path. A fresh
// replacement with the same bytes must not be mistaken for our old file.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Directory identity excludes change/write times: those change whenever a
/// child is created or removed. Children carry their own checked versions.
String? opencodeTurnFileIdentity(String path, {bool directory = false}) {
  if (Platform.isLinux || Platform.isAndroid) {
    return _linuxIdentity(path, directory);
  }
  if (Platform.isWindows) return _windowsIdentity(path, directory);
  return null;
}

typedef _StatxNative = Int32 Function(
  Int32,
  Pointer<Utf8>,
  Int32,
  Uint32,
  Pointer<Uint8>,
);
typedef _Statx = int Function(int, Pointer<Utf8>, int, int, Pointer<Uint8>);

final _Statx? _statx = _findStatx();
_Statx? _findStatx() {
  try {
    final library = DynamicLibrary.open(
      Platform.isAndroid ? 'libc.so' : 'libc.so.6',
    );
    return library.lookupFunction<_StatxNative, _Statx>('statx');
  } on ArgumentError {
    return null;
  }
}

String? _linuxIdentity(String path, bool directory) {
  final statx = _statx;
  if (statx == null) return null;
  return using((arena) {
    // linux/include/uapi/linux/stat.h: lstat semantics, 256-byte statx
    // ABI. Require type, inode, birth, change and data modification time.
    const mask = 0x000009c1;
    final buffer = arena<Uint8>(256);
    if (statx(-100, path.toNativeUtf8(allocator: arena), 0x100, mask, buffer) !=
        0) {
      return null;
    }
    final data = ByteData.sublistView(buffer.asTypedList(256));
    int read32(int offset) => data.getUint32(offset, Endian.host);
    String time(int offset) =>
        '${data.getInt64(offset, Endian.host)}.${read32(offset + 8)}';
    if ((read32(0) & mask) != mask ||
        (data.getUint16(28, Endian.host) & 0xf000) !=
            (directory ? 0x4000 : 0x8000)) {
      return null;
    }
    return [
      'linux',
      read32(136), // containing device
      read32(140),
      data.getUint64(32, Endian.host), // inode
      time(80), // birth
      if (!directory) time(96), // inode change
      if (!directory) time(112), // data write
    ].join(':');
  });
}

typedef _CreateNative = IntPtr Function(
  Pointer<Utf16>,
  Uint32,
  Uint32,
  Pointer<Void>,
  Uint32,
  Uint32,
  IntPtr,
);
typedef _Create = int Function(
  Pointer<Utf16>,
  int,
  int,
  Pointer<Void>,
  int,
  int,
  int,
);
typedef _InfoNative = Int32 Function(IntPtr, Uint32, Pointer<Uint8>, Uint32);
typedef _Info = int Function(int, int, Pointer<Uint8>, int);
typedef _CloseNative = Int32 Function(IntPtr);
typedef _Close = int Function(int);

final _kernel = Platform.isWindows ? DynamicLibrary.open('kernel32.dll') : null;
final _create = _kernel?.lookupFunction<_CreateNative, _Create>('CreateFileW');
final _info = _kernel?.lookupFunction<_InfoNative, _Info>(
  'GetFileInformationByHandleEx',
);
final _close = _kernel?.lookupFunction<_CloseNative, _Close>('CloseHandle');

String? _windowsIdentity(String path, bool directory) {
  final create = _create, info = _info, close = _close;
  if (create == null || info == null || close == null) return null;
  return using((arena) {
    // Read attributes only; share read/write/delete without following the
    // leaf reparse point. No permission, handle or lock survives this call.
    final handle = create(
      path.toNativeUtf16(allocator: arena),
      0x80, // FILE_READ_ATTRIBUTES
      7,
      nullptr,
      3, // OPEN_EXISTING
      // FILE_FLAG_OPEN_REPARSE_POINT, plus FILE_FLAG_BACKUP_SEMANTICS
      // for opening a directory for attribute inspection.
      directory ? 0x02200000 : 0x00200000,
      0,
    );
    if (handle == -1) return null;
    try {
      final basic = arena<Uint8>(40); // FILE_BASIC_INFO
      final id = arena<Uint8>(24); // FILE_ID_INFO
      if (info(handle, 0, basic, 40) == 0 || info(handle, 18, id, 24) == 0) {
        return null;
      }
      final data = ByteData.sublistView(basic.asTypedList(40));
      final attrs = data.getUint32(32, Endian.little);
      final creation = data.getInt64(0, Endian.little);
      final change = data.getInt64(24, Endian.little);
      if ((attrs & 0x410) != (directory ? 0x10 : 0) ||
          creation == 0 ||
          change == 0) {
        return null;
      }
      return [
        'windows',
        ...id.asTypedList(24), // volume serial + full 128-bit file ID
        creation,
        if (!directory) change,
        if (!directory) data.getInt64(16, Endian.little), // data write
      ].join(':');
    } finally {
      close(handle);
    }
  });
}
