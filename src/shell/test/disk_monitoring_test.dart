import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/file_explorer/provider/file_explorer_state.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/udisks_objects.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_node.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/usage_rows.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume_request.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/disk_activity.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volume_usages.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/volumes.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/disk_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/space.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/reader/usage_scan.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/disk_monitoring.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/widget/volume_row.dart';
import 'package:shell/overview/model/search_mode.dart';
import 'package:shell/overview/provider/overview_state.dart';
import 'package:shell/screen/widget/current_screen_id.dart';
import 'package:shell/settings/provider/state/optimized_overview_setting.dart';

import 'support/finders.dart';

const _gib = 1024 * 1024 * 1024;

/// A machine with a system disk, an internal one and a USB stick.
const _objects = UdisksObjects(
  drives: {
    '/drives/nvme': UdisksDrive(model: 'NVMe'),
    '/drives/sata': UdisksDrive(model: 'SATA'),
    '/drives/usb': UdisksDrive(
      model: 'Ultra',
      isEjectable: true,
      canPowerOff: true,
    ),
  },
  blocks: [
    UdisksBlock(
      path: '/b/efi',
      device: '/dev/nvme0n1p1',
      drive: '/drives/nvme',
      isFilesystem: true,
      isIgnored: true,
      isSystem: true,
      size: 1,
      uuid: 'EFI',
    ),
    UdisksBlock(
      path: '/b/root',
      device: '/dev/nvme0n1p2',
      drive: '/drives/nvme',
      isFilesystem: true,
      isSystem: true,
      size: _gib,
      uuid: 'ROOT',
      mountPoints: ['/'],
    ),
    UdisksBlock(
      path: '/b/sata',
      device: '/dev/sda1',
      drive: '/drives/sata',
      isFilesystem: true,
      isSystem: true,
      size: 2 * _gib,
      uuid: 'SATA',
      label: 'sandisk',
    ),
    UdisksBlock(
      path: '/b/usb',
      device: '/dev/sdb1',
      drive: '/drives/usb',
      isFilesystem: true,
      size: 3 * _gib,
      uuid: 'USB',
      mountPoints: ['/run/media/me/1234'],
    ),
    UdisksBlock(
      path: '/b/swap',
      device: '/dev/nvme0n1p3',
      drive: '/drives/nvme',
      isSystem: true,
      size: 1,
    ),
  ],
);

const _mountInfo = r'''
37 2 259:2 / / rw,noatime shared:1 - ext4 /dev/nvme0n1p2 rw
38 37 259:2 /srv /mnt/bind rw - ext4 /dev/nvme0n1p2 rw
39 37 259:1 / /boot/efi rw - vfat /dev/nvme0n1p1 rw
40 37 0:32 / /tmp rw - tmpfs tmpfs rw
41 37 7:1 / /snap/core rw - squashfs /dev/loop1 ro
42 37 8:17 / /run/media/me/1234 rw - vfat /dev/sdb1 rw
''';

class _Service implements UdisksService {
  _Service({this.error});

  UdisksObjects objects = _objects;
  final Exception? error;
  final calls = <String>[];
  final _changes = StreamController<void>.broadcast();

  void change(UdisksObjects next) {
    objects = next;
    _changes.add(null);
  }

  Future<void> _call(String call) async {
    calls.add(call);
    if (error case final error?) throw error;
  }

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Future<UdisksObjects> read() async => objects;
  @override
  Future<void> mount(String block) => _call('mount $block');
  @override
  Future<void> unmount(String block) => _call('unmount $block');
  @override
  Future<void> eject(String drive) => _call('eject $drive');
}

List<String> _summary(List<Volume> volumes) => [
  for (final volume in volumes)
    '${volume.mountPoint ?? '-'} ${volume.name} ${volume.action?.name}',
];

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _Service service, {
  Map<String, DiskSpace> spaces = const {},
  double width = 380,
  Locale locale = const Locale('en'),
  Stream<UsageNode> Function(String, int)? scanner,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        udisksServiceProvider.overrideWithValue(service),
        mountInfoReaderProvider.overrideWithValue(() async => _mountInfo),
        spaceReaderProvider.overrideWithValue((paths) async => spaces),
        usageScannerProvider.overrideWithValue(
          scanner ?? (_, _) => const Stream.empty(),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: shellLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: CurrentScreenId(
          screenId: 'screen',
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: width, child: const VolumeList()),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 10));
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byType(VolumeList)));
}

/// Ends the polling before the test does.
Future<void> _unpump(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  group('Disk activity', () {
    const contents = '''
 259       0 nvme0n1 10 5 1000 1 20 3 400 7 0 1 9 0 0 0 0 0 0
 259       2 nvme0n1p2 10 5 1000 1 20 3 400 7 0 1 9 0 0 0 0 0 0
 252       0 dm-0 10 5 1000 1 20 3 400 7 0 1 9 0 0 0 0 0 0
   8       0 sda 1 0 10 1 1 0 20 1 0 1 1 0 0 0 0 0 0
''';

    test('sums the chosen disks only', () {
      expect(parseDiskStats(contents, {'nvme0n1', 'sda'}), (
        read: 1010 * 512,
        written: 420 * 512,
      ));
      expect(parseDiskStats(contents, {'vda'}), isNull);
      expect(parseDiskStats('garbage', {'sda'}), isNull);
    });

    test('only disks backed by a device count', () {
      final root = Directory.systemTemp.createTempSync('veshell-disk-');
      addTearDown(() => root.deleteSync(recursive: true));
      Directory('${root.path}/sda/device').createSync(recursive: true);
      Directory('${root.path}/dm-0').createSync();
      expect(physicalDisks(root: root.path), {'sda'});
      expect(physicalDisks(root: '${root.path}/missing'), isEmpty);
    });

    test('rates between two readings', () {
      expect(
        diskRates(
          (read: 1000, written: 5000),
          (read: 3000, written: 100),
          const Duration(milliseconds: 500),
        ),
        (read: 4000.0, written: 0.0),
      );
    });
  });

  test('the space is the one of the filesystem', () {
    final space = readSpaceSync('/')!;
    expect(space.total, greaterThan(0));
    expect(space.used + space.available, lessThanOrEqualTo(space.total));
    expect(readSpaceSync('/no/such/path'), isNull);
    // What is reserved for root is neither used nor available.
    expect(usedShare((total: 100, used: 90, available: 0)), 1);
    expect(usedShare((total: 0, used: 0, available: 0)), 0);
  });

  group('Volumes', () {
    test('mounts are unescaped', () {
      expect(
        parseMounts(
          r'1 2 8:1 / /mnt/My\040disk rw shared:1 master:2 - ext4 /dev/sda1 rw',
        ),
        [(path: '/mnt/My disk', source: '/dev/sda1', type: 'ext4')],
      );
      expect(parseMounts('garbage'), isEmpty);
    });

    test('lists filesystems, the mounted ones first', () {
      final volumes = listVolumes(parseMounts(_mountInfo), _objects);
      expect(_summary(volumes), [
        '/ / null',
        '/run/media/me/1234 Ultra eject',
        '- sandisk mount',
      ]);
      expect(volumes[1].drive, '/drives/usb');
    });

    test('shows what is mounted without UDisks', () {
      expect(
        _summary(listVolumes(parseMounts(_mountInfo), const UdisksObjects())),
        ['/ / null', '/run/media/me/1234 1234 null'].map(
          // Without a drive, the device is what tells them apart.
          (line) => line.replaceFirst(' 1234 ', ' sdb1 '),
        ),
      );
    });

    test('subvolumes and several devices are one volume', () {
      const objects = UdisksObjects(
        blocks: [
          UdisksBlock(
            path: '/b/1',
            device: '/dev/sda',
            isFilesystem: true,
            size: 1,
            uuid: 'BTRFS',
            mountPoints: ['/', '/home'],
          ),
          UdisksBlock(
            path: '/b/2',
            device: '/dev/sdb',
            isFilesystem: true,
            size: 1,
            uuid: 'BTRFS',
          ),
        ],
      );
      expect(
        listVolumes(const [
          (path: '/home', source: '/dev/sda', type: 'btrfs'),
          (path: '/', source: '/dev/sda', type: 'btrfs'),
        ], objects).map((volume) => volume.mountPoint),
        ['/'],
      );
    });

    test('the drive the system runs from is not ejected', () {
      const objects = UdisksObjects(
        drives: {'/d': UdisksDrive(isEjectable: true)},
        blocks: [
          UdisksBlock(
            path: '/b/1',
            device: '/dev/sda1',
            drive: '/d',
            isFilesystem: true,
            uuid: 'A',
            mountPoints: ['/'],
          ),
          UdisksBlock(
            path: '/b/2',
            device: '/dev/sda2',
            drive: '/d',
            isFilesystem: true,
            uuid: 'B',
            mountPoints: ['/run/media/me/data'],
          ),
        ],
      );
      expect(
        listVolumes(const [
          (path: '/', source: '/dev/sda1', type: 'ext4'),
          (path: '/run/media/me/data', source: '/dev/sda2', type: 'ext4'),
        ], objects).map((volume) => volume.action),
        [null, VolumeAction.unmount],
      );
    });

    test('an unlocked volume is on the drive of its encrypted block', () {
      const objects = UdisksObjects(
        blocks: [
          UdisksBlock(path: '/b/luks', device: '/dev/sdb1', drive: '/d'),
          UdisksBlock(path: '/b/open', device: '/dev/dm-0', backing: '/b/luks'),
        ],
      );
      expect(objects.driveOf(objects.blocks.last), '/d');
      expect(objects.blocksOf('/d'), hasLength(2));
    });

    test('reads the objects of UDisks', () {
      DBusArray bytes(String text) => DBusArray.byte([...text.codeUnits, 0]);
      const prefix = 'org.freedesktop.UDisks2';
      final objects = UdisksObjects.fromManaged({
        DBusObjectPath('/d'): {
          '$prefix.Drive': {
            'Model': const DBusString('Ultra '),
            'Ejectable': const DBusBoolean(true),
          },
        },
        DBusObjectPath('/b'): {
          '$prefix.Block': {
            'Device': bytes('/dev/sdb1'),
            'Drive': DBusObjectPath('/d'),
            'CryptoBackingDevice': DBusObjectPath('/'),
            'IdUsage': const DBusString('filesystem'),
            'IdLabel': const DBusString('KEY'),
            'Size': const DBusUint64(42),
          },
          '$prefix.Filesystem': {
            'MountPoints': DBusArray(DBusSignature('ay'), [bytes('/mnt/é')]),
          },
        },
        DBusObjectPath('/empty'): {'$prefix.Block': {}},
      });
      expect(objects.drives['/d']!.model, 'Ultra');
      expect(objects.drives['/d']!.isRemovable, isTrue);
      final block = objects.blocks.first;
      expect(
        (block.device, block.drive, block.backing, block.label, block.size),
        ('/dev/sdb1', '/d', null, 'KEY', 42),
      );
      expect(block.isFilesystem, isTrue);
      expect(objects.blocks.last.device, '');
    });

    test('failures are named', () {
      VolumeFailure? failure(String name) => volumeFailure(
        DBusMethodResponseException(DBusMethodErrorResponse(name)),
      );
      const prefix = 'org.freedesktop.UDisks2.Error';
      expect(failure('$prefix.DeviceBusy'), VolumeFailure.busy);
      expect(failure('$prefix.NotAuthorizedDismissed'), isNull);
      expect(failure('$prefix.NotAuthorized'), VolumeFailure.notAllowed);
      expect(failure('$prefix.Failed'), VolumeFailure.failed);
    });
  });

  group('Usage scan', () {
    const mebibyte = 1024 * 1024;
    late Directory root;

    setUp(() => root = Directory.systemTemp.createTempSync('veshell-usage-'));
    tearDown(() => root.deleteSync(recursive: true));

    void write(String path, int size) => File('${root.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.filled(size, 1));

    UsageNode scan({String mountInfo = ''}) {
      final scan = UsageScan(
        root.path,
        mountInfo: mountInfo,
        threshold: mebibyte,
      );
      addTearDown(scan.dispose);
      while (scan.step()) {}
      return scan.snapshot();
    }

    List<String> names(UsageNode node) => [
      for (final child in node.children) child.name,
    ];

    test('lists the greediest first, and adds the rest up', () {
      write('small/a', 2 * mebibyte);
      write('big/deep/b', 3 * mebibyte);
      write('big/é', mebibyte);
      write('file', 5 * mebibyte);
      write('tiny', 100);
      write('few/tiny', 100);
      final tree = scan();
      expect(names(tree), ['file', 'big', 'small']);
      expect(tree.smaller, inInclusiveRange(200, mebibyte));
      expect(tree.size, greaterThanOrEqualTo(11 * mebibyte));
      final big = tree.children[1];
      expect(names(big), ['deep', 'é']);
      expect(big.size, inInclusiveRange(4 * mebibyte, 5 * mebibyte));
      expect(names(tree.descend(['big', 'deep']).last), ['b']);
      expect(tree.descend(['big', 'gone']).last, big);
    });

    test('counts a file once, and follows no link', () {
      write('a', 2 * mebibyte);
      Process.runSync('ln', ['${root.path}/a', '${root.path}/b']);
      Link('${root.path}/loop').createSync(root.path);
      expect(scan().size, lessThan(3 * mebibyte));
    });

    test('does not enter what is mounted under it', () {
      write('mine/a', 2 * mebibyte);
      write('other/b', 3 * mebibyte);
      final mountInfo =
          '1 0 8:1 / ${root.path} rw - ext4 /dev/sda1 rw\n'
          '2 1 0:9 / ${root.path}/other rw - nfs server:/ rw';
      expect(names(scan(mountInfo: mountInfo)), ['mine']);
    });

    test('a missing directory is empty', () {
      final scan = UsageScan('/no/such', mountInfo: '', threshold: 1);
      addTearDown(scan.dispose);
      expect(scan.step(), isFalse);
      expect(scan.snapshot().size, 0);
    });

    test('subvolumes are read, and bind mounts are not', () {
      const mountInfo = '''
1 0 0:30 /@ / rw - btrfs /dev/sda rw
2 1 0:30 /@home /home rw - btrfs /dev/sda rw
3 1 0:30 /@home/me /srv/me rw - btrfs /dev/sda rw
4 1 0:30 /@/var /mnt/var rw - btrfs /dev/sda rw
5 1 8:1 / /mnt/other rw - ext4 /dev/sdb rw
''';
      final roots = usageRoots(
        mountInfo,
        '/',
        (path) => switch (path) {
          '/home' || '/srv/me' => 2,
          _ => 1,
        },
      );
      expect(roots.others, ['/home']);
      expect(roots.mountPoints, contains('/mnt/other'));
    });

    test('runs off the isolate, and stops', () async {
      write('a', 2 * mebibyte);
      final nodes = await scanUsage(root.path, 0).toList();
      expect(names(nodes.last), ['a']);
      final first = scanUsage('/', 0).listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await first.cancel().timeout(const Duration(seconds: 10));
    });
  });

  group('Usage rows', () {
    UsageNode directory(
      String name,
      List<UsageNode> children, [
      int smaller = 0,
    ]) => UsageNode(
      name: name,
      size: children.fold(smaller, (sum, child) => sum + child.size),
      isDirectory: true,
      children: children,
      smaller: smaller,
    );
    List<String> lines(UsageNode root, {int? total}) => [
      for (final row in usageRows(root, total: total ?? root.size))
        '${'  ' * row.level}${row.names.join('/')} ${row.size}',
    ];

    test('what is in a row is under it, the greediest first', () {
      final root = directory('/', [
        directory('home', [
          directory('me', [
            directory('work', [
              const UsageNode(name: 'a', size: 100),
              const UsageNode(name: 'b', size: 80),
              const UsageNode(name: 'tiny', size: 2),
            ]),
            const UsageNode(name: 'film', size: 150),
          ], 20),
        ], 5),
        const UsageNode(name: 'swap', size: 200),
        const UsageNode(name: 'boot', size: 3),
      ]);
      expect(lines(root), [
        'home/me 357',
        '  work 182',
        '    a 100',
        '    b 80',
        '  film 150',
        'swap 200',
        // Directly in it: listed however small.
        'boot 3',
      ]);
    });

    test('directories nearly alone in each other are one row', () {
      final root = directory('/', [
        directory('niri', [
          directory('target', [
            directory('debug', [
              const UsageNode(name: 'x', size: 50),
              const UsageNode(name: 'y', size: 45),
            ]),
          ], 4),
        ], 1),
        // A file is a row of its own.
        directory('films', [const UsageNode(name: 'film', size: 90)]),
        // All of it together is under the share.
        directory('c', [
          directory('d', [
            directory('e', [const UsageNode(name: 'f', size: 70)], 4),
          ], 8),
        ], 2),
      ]);
      expect(lines(root), [
        'niri/target/debug 100',
        '  x 50',
        '  y 45',
        'films 90',
        '  film 90',
        'c/d 84',
        '  e 74',
        '    f 70',
      ]);
      final rows = usageRows(root, total: root.size);
      expect(rows[1].parent, ['niri', 'target', 'debug']);
    });

    test('there are as many as fit, besides its own', () {
      final root = directory('/', [
        for (var i = 0; i < 5; i++)
          directory('d$i', [
            for (var j = 0; j < 10; j++) UsageNode(name: 'f$j', size: 10),
          ]),
      ]);
      final rows = usageRows(root, total: root.size);
      expect(rows, hasLength(usageRowCount));
      expect(rows.where((row) => row.level == 0), hasLength(5));
      final wide = directory('/', [
        for (var i = 0; i < 30; i++) UsageNode(name: 'f$i', size: 10),
      ]);
      expect(usageRows(wide, total: wide.size), hasLength(30));
    });

    test('they only go so deep', () {
      UsageNode nest(int depth) => directory('d$depth', [
        if (depth < 8) nest(depth + 1),
        UsageNode(name: 'f$depth', size: 100),
      ]);
      final rows = usageRows(nest(0), total: 1000);
      expect(rows.map((row) => row.level), everyElement(lessThan(4)));
    });
  });

  group('Card', () {
    const spaces = <String, DiskSpace>{
      '/': (total: 100 * _gib, used: 94 * _gib, available: 2 * _gib),
      '/run/media/me/1234': (
        total: 14 * _gib,
        used: 5 * _gib,
        available: 9 * _gib,
      ),
    };

    testWidgets('says what is free, and alarms when little is', (tester) async {
      await _pump(tester, _Service(), spaces: spaces);
      expect(find.text('System'), findsOneWidget);
      expect(find.text('2.0 GiB free of 100 GiB'), findsOneWidget);
      expect(find.text('9.0 GiB free of 14 GiB'), findsOneWidget);
      expect(find.text('2.0 GiB, not mounted'), findsOneWidget);
      final theme = ThemeData();
      expect(volumeBarColor(theme, 0.5), isNull);
      expect(volumeBarColor(theme, 0.9), isNot(theme.colorScheme.error));
      expect(volumeBarColor(theme, 0.97), theme.colorScheme.error);
      await _unpump(tester);
    });

    testWidgets('its speeds say which they are', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            udisksServiceProvider.overrideWithValue(_Service()),
            mountInfoReaderProvider.overrideWithValue(() async => ''),
            optimizedOverviewSettingProvider.overrideWithValue(true),
            diskActivityProvider.overrideWithBuild(
              (_, _) => (read: 1000, written: 2000),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: shellLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(width: 446, child: DiskMonitoringWidget()),
            ),
          ),
        ),
      );
      await tester.pump();
      for (final (label, icon) in [
        ('Read', MdiIcons.bookOpenVariant),
        ('Written', MdiIcons.pencil),
      ]) {
        expect(
          find.descendant(of: find.byTooltip(label), matching: findIcon(icon)),
          findsOneWidget,
        );
      }
      await _unpump(tester);
    });

    testWidgets('mounts and ejects', (tester) async {
      final service = _Service();
      await _pump(tester, service, spaces: spaces);
      await tester.tap(find.text('Mount'));
      await tester.tap(find.byTooltip('Eject'));
      await tester.pump();
      expect(service.calls, ['mount /b/sata', 'eject /drives/usb']);
      await _unpump(tester);
    });

    testWidgets('names a failure', (tester) async {
      await _pump(
        tester,
        _Service(
          error: DBusMethodResponseException(
            DBusMethodErrorResponse('org.freedesktop.UDisks2.Error.DeviceBusy'),
          ),
        ),
        spaces: spaces,
      );
      await tester.tap(find.byTooltip('Eject'));
      await tester.pump();
      await tester.pump();
      expect(find.text('In use by an application'), findsOneWidget);
      await _unpump(tester);
    });

    testWidgets('the folder button shows the volume in the Files', (
      tester,
    ) async {
      final container = await _pump(tester, _Service(), spaces: spaces);
      // On its trailing button, or anywhere on the row.
      await tester.tap(findIcon(MdiIcons.chevronDown).last);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(findIcon(MdiIcons.chevronUp), findsOneWidget);
      await tester.tap(find.byTooltip('Open folder'));
      // Held until the pane, which is not there yet, can take it over.
      await Future<void>.value();
      final files = container.listen(
        fileExplorerStateProvider('screen'),
        (_, _) {},
      );
      await tester.pump();
      expect(files.read().path.path, '/run/media/me/1234');
      expect(
        container.read(overviewStateProvider('screen')).searchMode,
        SearchMode.file,
      );
      files.close();
      await _unpump(tester);
    });

    testWidgets('follows what UDisks says', (tester) async {
      final service = _Service();
      await _pump(tester, service, spaces: spaces);
      expect(find.text('sandisk'), findsOneWidget);
      service.change(const UdisksObjects());
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      await tester.pump();
      expect(find.text('sandisk'), findsNothing);
      await _unpump(tester);
    });

    testWidgets('fits a narrow column in every language', (tester) async {
      for (final locale in AppLocalizations.supportedLocales) {
        await _pump(
          tester,
          _Service(),
          spaces: const {
            '/': (total: 1000 * _gib, used: 400 * _gib, available: 599 * _gib),
            '/run/media/me/1234': (
              total: 1000 * _gib,
              used: 400 * _gib,
              available: 599 * _gib,
            ),
          },
          width: 340,
          locale: locale,
        );
        expect(tester.takeException(), isNull, reason: '$locale');
        await _unpump(tester);
      }
    });

    final tree = UsageNode(
      name: '/',
      size: 60 * _gib,
      isDirectory: true,
      smaller: 5 * _gib,
      children: [
        const UsageNode(
          name: 'home',
          size: 40 * _gib,
          isDirectory: true,
          children: [UsageNode(name: 'film.mkv', size: 40 * _gib)],
        ),
        // Many small ones, which do not explain it.
        UsageNode(
          name: 'usr',
          size: 15 * _gib,
          isDirectory: true,
          smaller: 10 * _gib,
          children: [
            for (var i = 0; i < 10; i++)
              UsageNode(name: 'lib$i', size: _gib ~/ 2),
          ],
        ),
      ],
    );

    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.text('System'));
      // Not settled: a measure going on spins.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('opens on what takes the space', (tester) async {
      final container = await _pump(
        tester,
        _Service(),
        spaces: spaces,
        scanner: (mountPoint, used) {
          expect((mountPoint, used), ('/', 94 * _gib));
          return Stream.value(tree);
        },
      );
      await open(tester);
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      // Under what it is in.
      expect(top('home'), lessThan(top('film.mkv')));
      expect(top('film.mkv'), lessThan(top('usr')));
      expect(top('usr'), lessThan(top('Smaller items')));
      expect(
        tester.getTopLeft(find.text('film.mkv')).dx,
        greaterThan(tester.getTopLeft(find.text('home')).dx),
      );
      expect(find.text('34 GiB'), findsOneWidget, reason: 'not accessible');
      expect(find.text('60 GiB'), findsOneWidget);

      await tester.tap(find.text('usr'));
      await tester.pumpAndSettle();
      expect(find.text('film.mkv'), findsNothing);
      expect(find.text('/usr'), findsOneWidget);
      expect(find.text('lib0'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      // A file is shown where it is.
      final files = container.listen(
        fileExplorerStateProvider('screen'),
        (_, _) {},
      );
      await tester.tap(find.text('film.mkv'));
      await tester.pumpAndSettle();
      expect(files.read().path.path, '/home');
      expect(find.text('film.mkv'), findsNothing);
      files.close();
      await _unpump(tester);
    });

    testWidgets('a row too long is cut in its middle', (tester) async {
      final names = ['first', for (var i = 0; i < 8; i++) 'middle$i', 'last'];
      var node = UsageNode(name: names.last, size: _gib, isDirectory: true);
      for (final name in names.reversed.skip(1)) {
        node = UsageNode(
          name: name,
          size: _gib,
          isDirectory: true,
          children: [node],
        );
      }
      await _pump(
        tester,
        _Service(),
        spaces: spaces,
        scanner: (_, _) => Stream.value(
          UsageNode(name: '/', size: _gib, isDirectory: true, children: [node]),
        ),
      );
      await open(tester);
      final text = find.textContaining('first/…/');
      expect(tester.widget<Text>(text).data, endsWith('/last'));
      expect(
        find.ancestor(
          of: text,
          matching: find.byTooltip('/${names.join('/')}'),
        ),
        findsOneWidget,
      );
      await _unpump(tester);
    });

    testWidgets('lists what is measured so far, and once', (tester) async {
      var scans = 0;
      final scan = StreamController<UsageNode>();
      await _pump(
        tester,
        _Service(),
        spaces: spaces,
        scanner: (_, _) {
          scans++;
          return scan.stream;
        },
      );
      await open(tester);
      expect(find.textContaining('Measuring'), findsOneWidget);
      scan.add(tree);
      await tester.pump();
      await tester.pump();
      expect(find.text('film.mkv'), findsOneWidget);
      expect(find.text('Measuring… 60 GiB'), findsOneWidget);
      expect(find.text('Not accessible'), findsNothing);
      unawaited(scan.close());
      await tester.pumpAndSettle();
      expect(find.text('Not accessible'), findsOneWidget);
      expect(scans, 1);

      await tester.tap(find.text('System').last);
      await tester.pumpAndSettle();
      await open(tester);
      expect(scans, 1, reason: 'measured lately');
      expect(find.text('film.mkv'), findsOneWidget);
      await _unpump(tester);
    });

    testWidgets('says that a measure failed', (tester) async {
      await _pump(
        tester,
        _Service(),
        spaces: spaces,
        scanner: (_, _) => Stream.error(StateError('no')),
      );
      await open(tester);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Measure again'), findsOneWidget);
      await _unpump(tester);
    });

    testWidgets('stops measuring before it ejects', (tester) async {
      final service = _Service();
      final stopped = Completer<void>();
      var isCancelled = false;
      final scan = StreamController<UsageNode>(
        onCancel: () {
          isCancelled = true;
          return stopped.future;
        },
      );
      final container = await _pump(
        tester,
        service,
        spaces: spaces,
        scanner: (_, _) => scan.stream,
      );
      container
          .read(volumeUsagesProvider.notifier)
          .measure(container.read(volumesProvider)[1]);
      await tester.pump();
      await tester.tap(find.byTooltip('Eject'));
      await tester.pump();
      expect(isCancelled, isTrue);
      expect(service.calls, isEmpty);
      stopped.complete();
      await tester.pump();
      await tester.pump();
      expect(service.calls, ['eject /drives/usb']);
      expect(container.read(volumeUsagesProvider), isEmpty);
      await _unpump(tester);
    });
  });
}
