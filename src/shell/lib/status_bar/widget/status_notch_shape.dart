import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// The outline of the status notch: hung from the top edge of its box, it
/// fills its height, wraps its start side in a double curve, and is straight on
/// its end side, the edge of the screen.
///
/// On the start side, a concave arc of [capRadius] centered on the box's side
/// at [capCenterY] flares into the top edge; it is concentric with the rounded
/// end of the visible tile picker, so the notch keeps the same gap all around
/// it. A convex fillet of [filletRadius] then turns it into the flat bottom
/// edge.
class StatusNotchShape {
  const StatusNotchShape({
    required this.capRadius,
    required this.capCenterY,
    required this.filletRadius,
  });

  final double capRadius;
  final double capCenterY;
  final double filletRadius;

  /// How far, from a side of the box, the fillet meets the bottom edge.
  double inset(double height) {
    final dy = height - filletRadius - capCenterY;
    return sqrt(max(0, pow(capRadius + filletRadius, 2) - dy * dy));
  }

  Path pathFor(Size size, TextDirection textDirection) {
    final width = size.width;
    final height = size.height;
    final dx = inset(height);
    final dy = height - filletRadius - capCenterY;

    final fillet = Rect.fromCircle(
      center: Offset(dx, height - filletRadius),
      radius: filletRadius,
    );
    final cap = Rect.fromCircle(
      center: Offset(0, capCenterY),
      radius: capRadius,
    );

    // Angle, around the cap, of the point where it meets the fillet.
    final meet = atan2(dy, dx);
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(width, 0)
      ..lineTo(width, height)
      ..lineTo(dx, height)
      // y grows downwards, so a positive sweep turns clockwise on screen.
      ..arcTo(fillet, pi / 2, meet + pi / 2, false)
      // Around the picker's end, back up to the top edge.
      ..arcTo(cap, meet, -pi / 2 - meet, false)
      ..close();
    return switch (textDirection) {
      TextDirection.ltr => path,
      TextDirection.rtl => path.transform(
        (Matrix4.translationValues(
          width,
          0,
          0,
        )..scaleByDouble(-1, 1, 1, 1)).storage,
      ),
    };
  }
}

class StatusNotchClipper extends CustomClipper<Path> {
  const StatusNotchClipper(this.shape, this.textDirection);

  final StatusNotchShape shape;
  final TextDirection textDirection;

  @override
  Path getClip(Size size) => shape.pathFor(size, textDirection);

  @override
  bool shouldReclip(StatusNotchClipper oldClipper) =>
      textDirection != oldClipper.textDirection ||
      shape.capRadius != oldClipper.shape.capRadius ||
      shape.capCenterY != oldClipper.shape.capCenterY ||
      shape.filletRadius != oldClipper.shape.filletRadius;
}
