import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:shell/capture/util/private_marks.dart';

/// The shell's binding: tells the compositor where a frame shows private
/// tiles once it is painted, before it is submitted.
class VeshellBinding extends WidgetsFlutterBinding {
  @override
  PipelineOwner createRootPipelineOwner() => _RootPipelineOwner();
}

/// Paints every view's tree: each has an owner under this one.
final class _RootPipelineOwner extends PipelineOwner {
  // It has no tree of its own, so no semantics.
  _RootPipelineOwner() : super(onSemanticsUpdate: (_) {});

  @override
  void flushPaint() {
    super.flushPaint();
    PrivateMarks.instance.onFramePainted();
  }
}
