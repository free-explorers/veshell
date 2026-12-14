import 'package:flutter/widgets.dart';

/// Whether the surfaces below tell the compositor where they are on screen.
///
/// A window can be drawn twice (in its tile, and over its whole monitor). Only
/// one of the views may report its place: the compositor keeps a single origin
/// per surface, and positions its popups from it.
class SurfaceOriginScope extends InheritedWidget {
  const SurfaceOriginScope({
    required this.reports,
    required super.child,
    super.key,
  });

  final bool reports;

  /// True outside of any scope.
  static bool reportsOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SurfaceOriginScope>()
          ?.reports ??
      true;

  @override
  bool updateShouldNotify(SurfaceOriginScope oldWidget) =>
      reports != oldWidget.reports;
}
