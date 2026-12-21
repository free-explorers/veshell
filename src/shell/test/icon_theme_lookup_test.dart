import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:shell/application/model/icon_theme_lookup.dart';

void main() {
  late FreedesktopIconTheme theme;
  late DateTime now;
  late Directory root;
  late int loads;
  Completer<void>? loadGate;

  IconQuery query(int index) => IconQuery(
    name: '/nowhere/$index.svg',
    size: 48,
    extensions: const ['svg'],
  );

  Future<IconThemeLookup> createLookup() => IconThemeLookup.create(
    load: () async {
      loads++;
      await loadGate?.future;
      return theme;
    },
    directories: ['${root.path}/icons'],
    now: () => now,
  );

  /// One of the icon directories appears, a change to them.
  void changeIcons() => Directory('${root.path}/icons').createSync();

  setUp(() async {
    theme = await FreedesktopIconTheme.loadTheme(theme: 'hicolor');
    now = DateTime(2026);
    root = Directory.systemTemp.createTempSync('veshell-icon-lookup');
    addTearDown(() => root.deleteSync(recursive: true));
    loads = 0;
    loadGate = null;
  });

  test('a changed icon directory is indexed once for every lookup', () async {
    final lookup = await createLookup();
    expect(loads, 1);

    changeIcons();
    now = now.add(const Duration(seconds: 10));
    loadGate = Completer();
    final lookups = [for (var i = 0; i < 100; i++) lookup.findIcon(query(i))];
    await pumpEventQueue();
    // Still loading, past the next check: a late lookup joins the same load.
    now = now.add(const Duration(seconds: 10));
    lookups.add(lookup.findIcon(query(100)));
    loadGate!.complete();
    final icons = await Future.wait(lookups);

    expect(loads, 2);
    expect(icons.map((icon) => icon?.path), [
      for (var i = 0; i <= 100; i++) '/nowhere/$i.svg',
    ]);

    // The change is remembered: later lookups do not index it again.
    now = now.add(const Duration(seconds: 10));
    await lookup.findIcon(query(0));
    expect(loads, 2);
  });

  test('unchanged icon directories are not indexed again', () async {
    final lookup = await createLookup();
    now = now.add(const Duration(minutes: 1));
    await lookup.findIcon(query(0));
    expect(loads, 1);
  });

  test('a change during a load is noticed by a later lookup', () async {
    loadGate = Completer();
    final creating = createLookup();
    changeIcons();
    loadGate!.complete();
    final lookup = await creating;

    now = now.add(const Duration(seconds: 10));
    await lookup.findIcon(query(0));
    expect(loads, 2);
  });

  test('a failed load is tried again by the next lookup', () async {
    final lookup = await createLookup();
    changeIcons();
    now = now.add(const Duration(seconds: 10));
    loadGate = Completer()..future.ignore();
    final failing = expectLater(lookup.findIcon(query(0)), throwsStateError);
    loadGate!.completeError(StateError('unreadable'));
    await failing;

    // At once: the outdated theme must not be reached meanwhile.
    loadGate = null;
    await Future.wait([for (var i = 0; i < 10; i++) lookup.findIcon(query(i))]);
    expect(loads, 3);
  });
}
