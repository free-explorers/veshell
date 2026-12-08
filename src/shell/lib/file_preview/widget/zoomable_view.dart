import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// How far a picture zooms in.
const zoomableMaxScale = 16.0;

/// The zoom a double click goes to.
const _doubleClickScale = 3.0;

const _zoomDuration = Duration(milliseconds: 200);

/// A picture that zooms and pans, as in an image viewer: the wheel or a
/// pinch zooms where the pointer is, a drag pans the picture zoomed in, and
/// a double click zooms in there, or back to the whole picture. [child] is
/// laid out fitted in the view; it never zooms out past that.
class ZoomableView extends HookWidget {
  const ZoomableView({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final transformation = useTransformationController();
    final animation = useAnimationController(duration: _zoomDuration);
    final tween = useRef<Matrix4Tween?>(null);
    final doubleClickAt = useRef(Offset.zero);
    useEffect(() {
      void step() {
        if (tween.value case final tween?) {
          transformation.value = tween.evaluate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          );
        }
      }

      animation.addListener(step);
      return () => animation.removeListener(step);
    }, [animation, transformation]);
    final zoomed =
        useListenableSelector(
          transformation,
          () => transformation.value.getMaxScaleOnAxis(),
        ) >
        1.01;

    void zoomTo(Matrix4 target) {
      tween.value = Matrix4Tween(begin: transformation.value, end: target);
      animation.forward(from: 0);
    }

    return MouseRegion(
      cursor: zoomed ? SystemMouseCursors.grab : MouseCursor.defer,
      child: GestureDetector(
        onDoubleTapDown: (details) =>
            doubleClickAt.value = details.localPosition,
        onDoubleTap: () {
          if (zoomed) {
            zoomTo(Matrix4.identity());
            return;
          }
          // The point clicked stays where it is, the picture growing around
          // it.
          final at = doubleClickAt.value;
          zoomTo(
            Matrix4.identity()
              ..translateByDouble(
                -at.dx * (_doubleClickScale - 1),
                -at.dy * (_doubleClickScale - 1),
                0,
                1,
              )
              ..scaleByDouble(_doubleClickScale, _doubleClickScale, 1, 1),
          );
        },
        child: InteractiveViewer(
          transformationController: transformation,
          maxScale: zoomableMaxScale,
          onInteractionStart: (_) => animation.stop(),
          child: SizedBox.expand(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
  }
}
