import 'package:dbus/dbus.dart';

/// A profile's route metric when it leaves the choice to NetworkManager,
/// which then ranks devices by type (Ethernet 100, Wi-Fi 600: the lowest
/// carries the traffic).
const autoRouteMetric = -1;

/// The route metric that makes the chosen device's profile carry the
/// traffic: below NetworkManager's defaults for every device type.
const preferredRouteMetric = 50;

/// The device whose active profile the route metrics prefer, among
/// [metricByDevice] (an active profile's metric, by device): `null` when
/// they all leave the choice to NetworkManager, else the lowest explicit
/// metric.
String? preferredOutput(Map<String, int> metricByDevice) {
  String? preferred;
  int? lowest;
  for (final MapEntry(key: device, value: metric) in metricByDevice.entries) {
    if (metric == autoRouteMetric) continue;
    if (lowest == null || metric < lowest) {
      preferred = device;
      lowest = metric;
    }
  }
  return preferred;
}

/// The metric each active profile needs for [choice] (a device, or `null`
/// for automatic): the chosen one's preferred, the others' automatic. Only
/// the profiles whose metric changes are named.
Map<String, int> outputChanges(
  Map<String, int> metricByDevice,
  String? choice,
) {
  int wanted(String device) =>
      device == choice ? preferredRouteMetric : autoRouteMetric;
  return {
    for (final MapEntry(key: device, value: metric) in metricByDevice.entries)
      if (wanted(device) != metric) device: wanted(device),
  };
}

/// A profile's route metric, as its IPv4 settings hold it.
int routeMetricOf(Map<String, Map<String, DBusValue>> settings) =>
    switch (settings['ipv4']?['route-metric']) {
      final DBusInt64 metric => metric.value,
      _ => autoRouteMetric,
    };

/// [settings] with [metric] as the route metric of both their IPv4 and IPv6
/// routes.
Map<String, Map<String, DBusValue>> withRouteMetric(
  Map<String, Map<String, DBusValue>> settings,
  int metric,
) => {
  ...settings,
  for (final ip in const ['ipv4', 'ipv6'])
    ip: {...?settings[ip], 'route-metric': DBusInt64(metric)},
};

/// [settings] with [secrets] merged in: NetworkManager leaves secrets out of
/// a profile's settings, and an update without them would drop them.
Map<String, Map<String, DBusValue>> withSecrets(
  Map<String, Map<String, DBusValue>> settings,
  Map<String, Map<String, DBusValue>> secrets,
) => {
  ...settings,
  for (final MapEntry(key: name, value: values) in secrets.entries)
    name: {...?settings[name], ...values},
};

/// The settings of a profile that can hold secrets.
const secretSettings = ['802-11-wireless-security', '802-1x'];
