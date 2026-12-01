import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/sampling/proc_files.dart';

/// How often a scan tells how far it got, and looks whether to stop.
const _progressInterval = Duration(seconds: 1);
const _stopInterval = Duration(milliseconds: 50);

/// What is under [usageThreshold] is not listed: this share of what is used,
/// but not less than a mebibyte. It bounds how many entries are kept, however
/// many files there are.
const double _listedShare = 1 / 10000;

/// The size from which an entry of a volume using [used] bytes is listed.
int usageThreshold(int used) {
  final threshold = (used * _listedShare).round();
  return threshold < 1024 * 1024 ? 1024 * 1024 : threshold;
}

/// Measures what takes the space of the volume mounted at [mountPoint], of
/// which [used] bytes are used: what it got so far, then the whole.
///
/// Runs off the UI isolate. Cancelling completes once nothing on the volume
/// is open anymore.
Stream<UsageNode> scanUsage(String mountPoint, int used) {
  SendPort? stop;
  var isCancelled = false;
  final port = ReceivePort();
  final exited = Completer<void>();
  late final StreamController<UsageNode> controller;

  Future<void> start() async {
    port.listen((message) {
      switch (message) {
        case final SendPort sendPort:
          stop = sendPort;
          if (isCancelled) sendPort.send(null);
        case final UsageNode node:
          if (!isCancelled) controller.add(node);
        case final List<Object?> error:
          if (!isCancelled) controller.addError(StateError('${error.first}'));
        case null:
          port.close();
          exited.complete();
          if (!isCancelled) unawaited(controller.close());
      }
    });
    try {
      await Isolate.spawn(
        _scan,
        (
          port: port.sendPort,
          mountPoint: mountPoint,
          threshold: usageThreshold(used),
        ),
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'DiskUsage',
      );
    } on Object catch (error) {
      port.close();
      exited.complete();
      if (isCancelled) return;
      controller.addError(error);
      unawaited(controller.close());
    }
  }

  controller = StreamController<UsageNode>(
    onListen: () => unawaited(start()),
    onCancel: () {
      isCancelled = true;
      stop?.send(null);
      return exited.future;
    },
  );
  return controller.stream;
}

Future<void> _scan(
  ({SendPort port, String mountPoint, int threshold}) request,
) async {
  var isStopped = false;
  final stop = ReceivePort()..listen((_) => isStopped = true);
  request.port.send(stop.sendPort);
  final scan = UsageScan(
    request.mountPoint,
    mountInfo: readTextFileSync('/proc/self/mountinfo') ?? '',
    threshold: request.threshold,
  );
  try {
    final sinceLook = Stopwatch()..start();
    final sinceProgress = Stopwatch()..start();
    while (scan.step()) {
      if (sinceLook.elapsed < _stopInterval) continue;
      // Lets the message to stop in.
      await Future<void>.delayed(Duration.zero);
      if (isStopped) return;
      sinceLook.reset();
      if (sinceProgress.elapsed < _progressInterval) continue;
      request.port.send(scan.snapshot());
      sinceProgress.reset();
    }
    request.port.send(scan.snapshot());
  } finally {
    scan.dispose();
    stop.close();
  }
}

/// Where the filesystem mounted at a path is to be read: there, and at the
/// `others` that show a part of it that is not under there (btrfs
/// subvolumes). All of the machine's `mountPoints` are told, as the ones
/// that are not to be read are not to be entered.
typedef UsageRoots = ({List<String> others, Set<String> mountPoints});

/// Reads the [UsageRoots] of [mountPoint] from `/proc/self/mountinfo`
/// ([mountInfo]). [deviceOf] gives the device number of a path's files,
/// which tells subvolumes apart.
UsageRoots usageRoots(
  String mountInfo,
  String mountPoint,
  Object? Function(String path) deviceOf,
) {
  // The last one mounted at a path is the one seen there.
  final mounts = <String, ({String number, String root})>{};
  for (final line in mountInfo.split('\n')) {
    final fields = line.split(' ');
    if (fields.length < 6) continue;
    mounts[unescapeMountField(fields[4])] = (
      number: fields[2],
      root: unescapeMountField(fields[3]),
    );
  }
  final main = mounts[mountPoint];
  final others = <String>[];
  if (main != null) {
    bool isUnder(String path, String parent) =>
        path == parent ||
        path.startsWith(parent.endsWith('/') ? parent : '$parent/');
    final read = [(device: deviceOf(mountPoint), root: main.root)];
    final candidates =
        [
          for (final entry in mounts.entries)
            if (entry.key != mountPoint && entry.value.number == main.number)
              entry,
        ]..sort((a, b) {
          // The widest ones first, so that they cover the others.
          final order = a.value.root.length.compareTo(b.value.root.length);
          return order != 0 ? order : a.key.length.compareTo(b.key.length);
        });
    for (final MapEntry(key: path, value: mount) in candidates) {
      final device = deviceOf(path);
      if (device == null) continue;
      final isRead = read.any(
        (known) =>
            known.device == device &&
            (isUnder(mount.root, known.root) ||
                isUnder(known.root, mount.root)),
      );
      if (isRead) continue;
      read.add((device: device, root: mount.root));
      others.add(path);
    }
  }
  return (others: others, mountPoints: mounts.keys.toSet());
}

/// Walks a filesystem, one directory per [step], adding up what its files
/// take: allocated blocks, once for a file with several names. Neither other
/// filesystems nor what is mounted twice are entered, and symbolic links are
/// not followed.
///
/// Blocks on the filesystem: not for the UI isolate.
class UsageScan {
  UsageScan(
    this.mountPoint, {
    required String mountInfo,
    required this.threshold,
  }) {
    final roots = usageRoots(mountInfo, mountPoint, _deviceOf);
    for (final path in roots.mountPoints) {
      _mounts.add(path, isRead: roots.others.contains(path));
    }
    final path = utf8.encode(mountPoint);
    final stat = _statPath(path);
    if (stat == null) return;
    final root = _Frame(
      name: mountPoint,
      path: path,
      device: stat.device,
      size: stat.size,
      mounts: _mounts.at(mountPoint),
    );
    final prefix = mountPoint.endsWith('/') ? mountPoint : '$mountPoint/';
    for (final other in roots.others) {
      if (other.startsWith(prefix)) continue;
      final bytes = utf8.encode(other);
      final stat = _statPath(bytes);
      if (stat == null) continue;
      root.pending.add(
        _Frame(
          name: other,
          path: bytes,
          device: stat.device,
          size: stat.size,
          mounts: _mounts.at(other),
        ),
      );
      root.size += stat.size;
    }
    _stack.add(root);
    _read(root);
  }

  final String mountPoint;

  /// What takes less is not listed.
  final int threshold;

  final _libc = _Libc();
  final Pointer<Uint8> _path = malloc<Uint8>(_pathSize);
  final Pointer<Uint8> _stat = malloc<Uint8>(_statSize);
  final _mounts = _MountPoints();
  final _stack = <_Frame>[];
  final _links = <(int, int), Set<int>>{};
  UsageNode? _result;

  static const _pathSize = 4096;

  /// The size of `struct statx`, the same on every architecture.
  static const _statSize = 256;
  static const _atFdCwd = -100;

  /// `AT_SYMLINK_NOFOLLOW` and `AT_NO_AUTOMOUNT`.
  static const _statFlags = 0x100 | 0x800;

  /// `STATX_BASIC_STATS`.
  static const _statMask = 0x7ff;
  static const _typeMask = 0xf000;
  static const _directory = 0x4000;

  /// Reads one directory; `false` when there is none left.
  bool step() {
    if (_stack.isEmpty) return false;
    final frame = _stack.last;
    if (frame.pending.isNotEmpty) {
      final next = frame.pending.removeLast();
      _stack.add(next);
      _read(next);
      return true;
    }
    _stack.removeLast();
    final node = frame.node();
    if (_stack.isEmpty) {
      _result = node;
      return false;
    }
    _stack.last.keep(node, threshold);
    return true;
  }

  /// What was measured so far. What remains to read counts for nothing yet.
  UsageNode snapshot() {
    final result = _result;
    if (result != null) return result;
    UsageNode? node;
    for (final frame in _stack.reversed) {
      node = frame.node(open: node);
    }
    return node ?? UsageNode(name: mountPoint, size: 0, isDirectory: true);
  }

  void dispose() {
    malloc
      ..free(_path)
      ..free(_stat);
  }

  void _read(_Frame frame) {
    if (!_setPath(frame.path)) return;
    final directory = _libc.opendir(_path);
    if (directory == nullptr) return;
    var added = 0;
    try {
      final descriptor = _libc.dirfd(directory);
      while (true) {
        final entry = _libc.readdir(directory);
        if (entry == nullptr) break;
        // `struct dirent` on 64-bit platforms: the type, then the name.
        final name = entry + 19;
        if (_isDots(name)) continue;
        // Looked up before anything else: a mount that does not answer (a
        // network's) would block even on being asked what it is.
        final mounts = frame.mounts == null
            ? null
            : frame.mounts!.children[_decode(_bytes(name))];
        if (mounts != null && mounts.isMountPoint && !mounts.isRead) continue;
        final stat = _statAt(descriptor, name);
        if (stat == null) continue;
        final isOther = mounts?.isRead ?? false;
        if (stat.device != frame.device && !isOther) continue;
        if (stat.isDirectory) {
          final bytes = _bytes(name);
          frame.pending.add(
            _Frame(
              name: _decode(bytes),
              path: _join(frame.path, bytes),
              device: stat.device,
              size: stat.size,
              mounts: mounts,
            ),
          );
          added += stat.size;
          continue;
        }
        if (stat.links > 1 &&
            !_links.putIfAbsent(stat.device, () => {}).add(stat.inode)) {
          continue;
        }
        added += stat.size;
        if (stat.size >= threshold) {
          frame.children.add(
            UsageNode(name: _decode(_bytes(name)), size: stat.size),
          );
        } else {
          frame.smaller += stat.size;
        }
      }
    } finally {
      _libc.closedir(directory);
    }
    // The directories under it counted for themselves when they were found.
    for (final ancestor in _stack) {
      ancestor.size += added;
    }
  }

  bool _isDots(Pointer<Uint8> name) =>
      name[0] == 0x2e && (name[1] == 0 || (name[1] == 0x2e && name[2] == 0));

  Object? _deviceOf(String path) => _statPath(utf8.encode(path))?.device;

  _Stat? _statPath(Uint8List path) =>
      _setPath(path) ? _statAt(_atFdCwd, _path) : null;

  _Stat? _statAt(int descriptor, Pointer<Uint8> name) {
    if (_libc.statx(descriptor, name, _statFlags, _statMask, _stat) != 0) {
      return null;
    }
    int word(int offset) => (_stat + offset).cast<Uint32>().value;
    int long(int offset) => (_stat + offset).cast<Uint64>().value;
    return (
      links: word(16),
      isDirectory: (_stat + 28).cast<Uint16>().value & _typeMask == _directory,
      inode: long(32),
      size: long(48) * 512,
      device: (word(136), word(140)),
    );
  }

  bool _setPath(Uint8List path) {
    if (path.length >= _pathSize) return false;
    _path.asTypedList(_pathSize).setAll(0, path);
    _path[path.length] = 0;
    return true;
  }

  static Uint8List _bytes(Pointer<Uint8> name) {
    var length = 0;
    while (name[length] != 0) {
      length++;
    }
    return Uint8List.fromList(name.asTypedList(length));
  }

  static String _decode(Uint8List name) =>
      utf8.decode(name, allowMalformed: true);

  static Uint8List _join(Uint8List path, Uint8List name) {
    final hasSlash = path.isNotEmpty && path.last == 0x2f;
    final start = path.length + (hasSlash ? 0 : 1);
    return Uint8List(start + name.length)
      ..setAll(0, path)
      ..[start - 1] = 0x2f
      ..setAll(start, name);
  }
}

typedef _Stat = ({
  int links,
  bool isDirectory,
  int inode,
  int size,
  (int, int) device,
});

/// A directory being measured, or still to be.
class _Frame {
  _Frame({
    required this.name,
    required this.path,
    required this.device,
    required this.size,
    required this.mounts,
  });

  final String name;

  /// As bytes: a name is not always text.
  final Uint8List path;
  final (int, int) device;

  /// The mount points under it; `null` without any.
  final _MountPoints? mounts;
  final pending = <_Frame>[];
  final children = <UsageNode>[];
  int size;
  int smaller = 0;

  void keep(UsageNode child, int threshold) {
    if (child.size >= threshold) {
      children.add(child);
    } else {
      smaller += child.size;
    }
  }

  /// It as measured so far, [open] being the one under it being measured.
  UsageNode node({UsageNode? open}) => UsageNode(
    name: name,
    size: size,
    isDirectory: true,
    children: [...children, ?open]..sort((a, b) => b.size.compareTo(a.size)),
    smaller: smaller,
  );
}

/// The machine's mount points, as a tree.
class _MountPoints {
  final children = <String, _MountPoints>{};
  bool isMountPoint = false;

  /// Whether it is to be entered.
  bool isRead = false;

  static Iterable<String> _parts(String path) =>
      path.split('/').where((part) => part.isNotEmpty);

  void add(String path, {required bool isRead}) {
    var node = this;
    for (final part in _parts(path)) {
      node = node.children.putIfAbsent(part, _MountPoints.new);
    }
    node
      ..isMountPoint = true
      ..isRead = isRead;
  }

  _MountPoints? at(String path) {
    _MountPoints? node = this;
    for (final part in _parts(path)) {
      node = node?.children[part];
    }
    return node;
  }
}

class _Libc {
  // Not leaf calls: they may block on the disk, which would hold the garbage
  // collection of the UI isolate up.
  final opendir = _library
      .lookupFunction<
        Pointer<Void> Function(Pointer<Uint8>),
        Pointer<Void> Function(Pointer<Uint8>)
      >('opendir');
  final readdir = _library
      .lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>),
        Pointer<Uint8> Function(Pointer<Void>)
      >('readdir');
  final dirfd = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('dirfd');
  final closedir = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('closedir');
  final statx = _library
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Int32, Uint32, Pointer<Uint8>),
        int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>)
      >('statx');

  static final _library = DynamicLibrary.process();
}
