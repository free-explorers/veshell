import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class ContainerWithPositionnableChildren extends HookConsumerWidget {
  const ContainerWithPositionnableChildren({required this.children, super.key});

  final List<Widget> children;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dragUpdateController = useMemoized(DragUpdateController.new);
    final dragEndController = useMemoized(DragEndController.new);
    // The pointer that drags: the first one down, until it is released. The
    // movements of other fingers must not add up with its own.
    final dragPointer = useRef<int?>(null);
    void endDrag(PointerEvent event) {
      if (event.pointer != dragPointer.value) return;
      dragPointer.value = null;
      dragEndController.value = event;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return RepositionnableControllerWidget(
          dragUpdateController: dragUpdateController,
          dragEndController: dragEndController,
          constraints: constraints,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) => dragPointer.value ??= event.pointer,
            onPointerMove: (event) {
              if (event.pointer == dragPointer.value) {
                dragUpdateController.value = event;
              }
            },
            onPointerUp: endDrag,
            onPointerCancel: endDrag,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: children,
            ),
          ),
        );
      },
    );
  }
}

class RepositionableResizeableWidget extends HookConsumerWidget {
  const RepositionableResizeableWidget({
    required this.child,
    super.key,
    this.origin = Rect.zero,
  });

  final Rect origin;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Positioned.fromRect(
      rect: origin,
      child: Column(
        children: [ColoredBox(color: Colors.red, child: child)],
      ),
    );
  }
}

class RepositionnableControllerWidget extends InheritedWidget {
  const RepositionnableControllerWidget({
    required this.dragUpdateController,
    required this.dragEndController,
    required this.constraints,
    required super.child,
    super.key,
  });

  final DragUpdateController dragUpdateController;
  final DragEndController dragEndController;
  final BoxConstraints constraints;

  static RepositionnableControllerWidget of(BuildContext context) {
    final result = context
        .dependOnInheritedWidgetOfExactType<RepositionnableControllerWidget>();
    assert(result != null, 'No ConstraintsInheritedWidget found in context');
    return result!;
  }

  @override
  bool updateShouldNotify(RepositionnableControllerWidget oldWidget) {
    return dragUpdateController != oldWidget.dragUpdateController ||
        dragEndController != oldWidget.dragEndController ||
        constraints != oldWidget.constraints;
  }
}

class DragUpdateController extends ValueNotifier<PointerMoveEvent> {
  DragUpdateController() : super(const PointerMoveEvent());
}

class DragEndController extends ValueNotifier<PointerEvent> {
  DragEndController() : super(const PointerUpEvent());
}
