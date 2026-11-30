import 'package:material_ui/material_ui.dart';

/// A left-to-right gradient from [begin] to [end], filling its box, drawn as
/// adjacent pieces at most [maxPieceWidth] wide, each its share of the
/// gradient.
///
/// Impeller's GLES gradient shader can run in half precision: on such a
/// driver (Mesa's radeonsi among them) a gradient's position overflows once
/// the distance along it times its length passes 65504, and the rest of the
/// gradient takes its last colour, a hard edge about 120 px into a 550 px
/// one. Pieces of at most 200 px keep that product under 40000.
///
/// The seams fall on whole device pixels: a seam inside a pixel leaves it
/// half covered by each piece, a lighter line.
class HorizontalScrim extends StatelessWidget {
  const HorizontalScrim({
    required this.begin,
    required this.end,
    this.maxPieceWidth = 200,
    super.key,
  });

  final Color begin;
  final Color end;
  final double maxPieceWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _build);

  Widget _build(BuildContext context, BoxConstraints constraints) {
    final width = constraints.maxWidth;
    if (!width.isFinite || width <= maxPieceWidth) {
      return _piece(0, 1);
    }
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final pieceWidth =
        (width / (width / maxPieceWidth).ceil() * pixelRatio).floor() /
        pixelRatio;
    final seams = [for (var x = pieceWidth; x < width - 1; x += pieceWidth) x];
    final edges = [0.0, ...seams, width];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var piece = 0; piece < edges.length - 1; piece++)
          SizedBox(
            width: edges[piece + 1] - edges[piece],
            child: _piece(edges[piece] / width, edges[piece + 1] / width),
          ),
      ],
    );
  }

  /// The part of the gradient from [from] to [to] (fractions of its length).
  Widget _piece(double from, double to) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        colors: [Color.lerp(begin, end, from)!, Color.lerp(begin, end, to)!],
      ),
    ),
  );
}
