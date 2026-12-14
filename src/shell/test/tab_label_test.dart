import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/workspace/widget/tileable/application_tile/tab_label.dart';

const _label = ValueKey('label');
const _controls = SizedBox(key: ValueKey('controls'), width: 120, height: 20);

/// A label as wide as it asks to be, or [width] wide.
Widget _wrap({required double title, bool selected = false, double? width}) {
  final label = TabLabel(
    key: _label,
    title: SizedBox(width: title, height: 20),
    controls: selected ? _controls : null,
    width: 120,
  );
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        height: 40,
        child: width == null
            ? IntrinsicWidth(child: label)
            : SizedBox(width: width, child: label),
      ),
    ),
  );
}

void main() {
  for (final title in [200.0, 50.0]) {
    testWidgets(
      "a $title px title asks for the controls' width, selected or not",
      (tester) async {
        await tester.pumpWidget(_wrap(title: title));
        expect(tester.getSize(find.byKey(_label)).width, 120);

        await tester.pumpWidget(_wrap(title: title, selected: true));
        expect(tester.getSize(find.byKey(_label)).width, 120);
        expect(
          tester.getRect(find.byWidget(_controls)).left,
          tester.getRect(find.byKey(_label)).left,
        );
      },
    );
  }

  testWidgets('only controls hold their width when squeezed', (tester) async {
    double minimum() => tester
        .renderObject<RenderBox>(find.byKey(_label))
        .getMinIntrinsicWidth(40);

    await tester.pumpWidget(_wrap(title: 200, width: 60));
    expect(minimum(), 0);

    // Narrower than the controls (the tab is growing): cut, not overflowing.
    await tester.pumpWidget(_wrap(title: 200, width: 60, selected: true));
    expect(minimum(), 120);
    expect(tester.getSize(find.byWidget(_controls)).width, 120);
    expect(tester.takeException(), isNull);
  });
}
