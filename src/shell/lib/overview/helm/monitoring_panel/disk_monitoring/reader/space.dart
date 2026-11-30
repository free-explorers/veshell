import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// A filesystem's space, in bytes. What is available leaves out what only
/// root may use, so it and what is used do not add up to the total.
typedef DiskSpace = ({int total, int used, int available});

/// How full a filesystem is, as `df` counts it: of what a user can use.
double usedShare(DiskSpace space) {
  final usable = space.used + space.available;
  return usable <= 0 ? 0 : space.used / usable;
}

/// The space of the filesystem mounted at [path], or `null`. Blocks on the
/// filesystem: not for the UI isolate.
DiskSpace? readSpaceSync(String path) {
  final statvfs = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Uint64>),
        int Function(Pointer<Utf8>, Pointer<Uint64>)
      >('statvfs');
  return using((arena) {
    // `struct statvfs` on the 64-bit platforms the shell runs on (glibc and
    // musl): 112 bytes, its sizes first, each 8 bytes wide.
    final buffer = arena<Uint64>(32);
    if (statvfs(path.toNativeUtf8(allocator: arena), buffer) != 0) return null;
    final fragment = buffer[1];
    final blocks = buffer[2];
    final free = buffer[3];
    final available = buffer[4];
    if (fragment <= 0 || blocks <= 0) return null;
    return (
      total: blocks * fragment,
      used: (blocks - free) * fragment,
      available: available * fragment,
    );
  });
}
