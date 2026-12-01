import 'package:flutter_test/flutter_test.dart';
import 'package:shell/workspace/widget/tab_squeeze.dart';

void main() {
  test('tabs that fit keep their width', () {
    expect(squeezedTabWidth([], 100), double.infinity);
    expect(squeezedTabWidth([300, 200, 48], 548), double.infinity);
  });

  test('the widest tabs are squeezed first', () {
    // The 48 and 160 tabs are left alone; the others share the rest.
    expect(squeezedTabWidth([300, 48, 160, 320], 648), 220);
  });

  test('tabs are not squeezed below the minimum', () {
    expect(squeezedTabWidth(List.filled(10, 300), 600), minSqueezedTabWidth);
  });

  test('squeezed tabs never exceed the room', () {
    final width = squeezedTabWidth([300, 300, 300], 700);
    expect(width * 3, lessThanOrEqualTo(700));
  });
}
