import 'dart:io';

/// Bytes received and sent, summed over some network interfaces.
typedef NetworkTotals = ({int received, int sent});

/// The network interfaces backed by hardware (wired, wireless, USB): those
/// with a `device` in `/sys/class/net/<name>`. Loopback and virtual interfaces
/// (VPN tunnels, container and VM bridges) are left out: their traffic either
/// never leaves the machine or also crosses a physical interface, where it is
/// already counted.
Set<String> physicalNetworkInterfaces({String root = '/sys/class/net'}) {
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

/// The byte counters of `/proc/net/dev` ([contents]), summed over
/// [interfaces]; `null` when none of them is listed.
NetworkTotals? parseNetDev(String contents, Set<String> interfaces) {
  var received = 0;
  var sent = 0;
  var found = false;
  for (final line in contents.split('\n')) {
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    if (!interfaces.contains(line.substring(0, colon).trim())) continue;
    // Receive: bytes packets errs drop fifo frame compressed multicast;
    // then transmit, starting with its bytes.
    final fields = line.substring(colon + 1).trim().split(RegExp(r'\s+'));
    if (fields.length < 9) continue;
    final rx = int.tryParse(fields[0]);
    final tx = int.tryParse(fields[8]);
    if (rx == null || tx == null) continue;
    received += rx;
    sent += tx;
    found = true;
  }
  return found ? (received: received, sent: sent) : null;
}

/// Bytes per second received and sent between two readings [elapsed] apart.
/// A counter that went down (an interface removed, a driver reset) gives `0`
/// rather than a negative rate.
({double received, double sent}) networkRates(
  NetworkTotals previous,
  NetworkTotals current,
  Duration elapsed,
) {
  final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
  if (seconds <= 0) return (received: 0, sent: 0);
  double rate(int before, int after) =>
      after < before ? 0 : (after - before) / seconds;
  return (
    received: rate(previous.received, current.received),
    sent: rate(previous.sent, current.sent),
  );
}
