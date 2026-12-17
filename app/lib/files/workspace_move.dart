import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';

typedef _MoveNative = Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32);
typedef _Move = int Function(Pointer<Utf16>, Pointer<Utf16>, int);
typedef _RenameNative = Int32 Function(
  Int32,
  Pointer<Utf8>,
  Int32,
  Pointer<Utf8>,
  Uint32,
);
typedef _Rename = int Function(int, Pointer<Utf8>, int, Pointer<Utf8>, int);

final _move = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<_MoveNative, _Move>('MoveFileExW');
final _libc = DynamicLibrary.open(Platform.isAndroid ? 'libc.so' : 'libc.so.6');
final _rename = _libc.providesSymbol('renameat2')
    ? _libc.lookupFunction<_RenameNative, _Rename>('renameat2')
    : null;

String _nativePath(String value) {
  final path = p.windows.normalize(p.absolute(value));
  if (path.startsWith(r'\\?\')) return path;
  return path.startsWith(r'\\')
      ? r'\\?\UNC\' + path.substring(2)
      : r'\\?\' + path;
}

/// A destination can appear even after the final asynchronous version check.
/// Return false only if this host lacks an exclusive rename primitive. Never
/// retry a failed exclusive move with an overwriting rename.
bool tryExclusiveWorkspaceMove(String from, String to) {
  final bool moved;
  if (Platform.isWindows) {
    moved = using(
      (arena) =>
          _move(
            _nativePath(from).toNativeUtf16(allocator: arena),
            _nativePath(to).toNativeUtf16(allocator: arena),
            0, // no REPLACE_EXISTING, no copy across volumes
          ) !=
          0,
    );
  } else if (Platform.isLinux || Platform.isAndroid) {
    final rename = _rename;
    if (rename == null) return false;
    const cwd = -100, noReplace = 1;
    moved = using(
      (arena) =>
          rename(
            cwd,
            from.toNativeUtf8(allocator: arena),
            cwd,
            to.toNativeUtf8(allocator: arena),
            noReplace,
          ) ==
          0,
    );
  } else {
    return false;
  }
  if (!moved) {
    throw AppError(
      FileSystemEntity.typeSync(to, followLinks: false) ==
              FileSystemEntityType.notFound
          ? AppErrorCode.storageFailed
          : AppErrorCode.pathAlreadyExists,
    );
  }
  return true;
}

Future<void> moveWorkspaceEntry(FileSystemEntity source, String target) async {
  if (Platform.isWindows && p.equals(source.path, target)) {
    // The caller verified this case-only spelling change on the same entry.
    await source.rename(target);
    return;
  }
  if (tryExclusiveWorkspaceMove(source.path, target)) return;
  if (FileSystemEntity.typeSync(target, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const AppError(AppErrorCode.pathAlreadyExists);
  }
  await source.rename(target);
}
