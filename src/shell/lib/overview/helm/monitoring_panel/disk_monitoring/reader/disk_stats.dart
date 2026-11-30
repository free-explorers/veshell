import 'dart:io';

/// Bytes read and written, summed over some disks.
typedef DiskTotals = ({int read, int written});

/// A sector of `/proc/diskstats`, in bytes, whatever the disk's own.
const _sectorSize = 512;

/// The disks backed by hardware: those with a `device` in `/sys/block/<name>`.
/// Partitions, and what is stacked on disks (LUKS, LVM, RAID, loop devices),
/// are left out: their traffic also crosses a disk, where it is counted.
Set<String> physicalDisks({String root = '/sys/block'}) {
  try {
    return {
      for (final entry in Directory(root).listSync())
        if (Directory('${entry.path}/device').existsSync())
          entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty),
    };
  } on FileSystemException {
    return const {};
  }
}

/// The counters of `/proc/diskstats` ([contents]), summed over [disks]; `null`
/// when none of them is listed.
DiskTotals? parseDiskStats(String contents, Set<String> disks) {
  var read = 0;
  var written = 0;
  var found = false;
  for (final line in contents.split('\n')) {
    // Major, minor, name; then reads, merged, sectors, time; then the same
    // for writes.
    final fields = line.trim().split(RegExp(r'\s+'));
    if (fields.length < 10 || !disks.contains(fields[2])) continue;
    final sectorsRead = int.tryParse(fields[5]);
    final sectorsWritten = int.tryParse(fields[9]);
    if (sectorsRead == null || sectorsWritten == null) continue;
    read += sectorsRead * _sectorSize;
    written += sectorsWritten * _sectorSize;
    found = true;
  }
  return found ? (read: read, written: written) : null;
}
