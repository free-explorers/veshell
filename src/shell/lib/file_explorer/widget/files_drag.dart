import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/file_explorer/model/file_operations.dart';
import 'package:shell/file_explorer/model/files_places.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// How long a drag hovers a folder before the folder opens under it, so a
/// drop can go deeper than the folders in view.
const filesSpringLoadDelay = Duration(milliseconds: 800);

/// Entries dragged out of a Files tile.
class FilesDragData {
  const FilesDragData({required this.paths, required this.directory});

  final List<String> paths;

  /// The folder they are dragged from.
  final String directory;
}

/// Whether [data] can be dropped into [folder]: not into one of the dragged
/// entries or their insides, not back where they all are, and never into a
/// trash, whose entries each come with their `.trashinfo`.
bool filesCanDrop(FilesDragData data, String folder) {
  if (data.paths.isEmpty || isInTrashFiles(folder)) {
    return false;
  }
  for (final path in data.paths) {
    if (p.equals(path, folder) || p.isWithin(path, folder)) {
      return false;
    }
  }
  return !data.paths.every((path) => p.equals(p.dirname(path), folder));
}

/// Whether a drop of [sources] into [folder] copies rather than moves: Ctrl
/// asks for a copy and Shift for a move; otherwise a drop moves on the same
/// filesystem and copies to another one, as file managers do.
FileTransferKind filesDropKind(List<String> sources, String folder) {
  final keyboard = HardwareKeyboard.instance;
  if (keyboard.isControlPressed) {
    return FileTransferKind.copy;
  }
  if (keyboard.isShiftPressed || sources.isEmpty) {
    return FileTransferKind.move;
  }
  try {
    final mountInfo = File('/proc/self/mountinfo').readAsStringSync();
    final destination = mountPointOf(folder, mountInfo);
    return sources.every(
          (source) => mountPointOf(source, mountInfo) == destination,
        )
        ? FileTransferKind.move
        : FileTransferKind.copy;
  } on FileSystemException {
    return FileTransferKind.move;
  }
}

/// Makes [child] draggable as [data]: at once with a mouse, after a long
/// press with a finger or a stylus (a short drag scrolls the list there).
class FilesDraggable extends StatelessWidget {
  const FilesDraggable({
    required this.data,
    required this.label,
    required this.icon,
    required this.child,
    this.onLongPressStart,
    super.key,
  });

  final FilesDragData data;

  /// What the dragged chip says: the entry's name, or how many there are.
  final String label;
  final IconData icon;
  final Widget child;

  /// A long press picked the entry up (the touch selection mode starts).
  final VoidCallback? onLongPressStart;

  @override
  Widget build(BuildContext context) {
    final feedback = FilesDragFeedback(label: label, icon: icon);
    final dimmed = Opacity(opacity: 0.5, child: child);
    return _MouseDraggable(
      data: data,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      childWhenDragging: dimmed,
      child: _TouchDraggable(
        data: data,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        onDragStarted: onLongPressStart,
        feedback: feedback,
        childWhenDragging: dimmed,
        child: child,
      ),
    );
  }
}

/// A drag that starts at once, with a mouse only.
class _MouseDraggable extends Draggable<FilesDragData> {
  const _MouseDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => ImmediateMultiDragGestureRecognizer(
    supportedDevices: const {PointerDeviceKind.mouse},
    allowedButtonsFilter: allowedButtonsFilter,
  )..onStart = onStart;
}

/// A drag that starts after a long press, with a finger or a stylus.
class _TouchDraggable extends LongPressDraggable<FilesDragData> {
  const _TouchDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.onDragStarted,
  });

  @override
  DelayedMultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      DelayedMultiDragGestureRecognizer(
          delay: delay,
          supportedDevices: const {
            PointerDeviceKind.touch,
            PointerDeviceKind.stylus,
            PointerDeviceKind.invertedStylus,
            PointerDeviceKind.unknown,
          },
          allowedButtonsFilter: allowedButtonsFilter,
        )
        ..onStart = (position) {
          final drag = onStart(position);
          if (drag != null) {
            unawaited(HapticFeedback.selectionClick());
          }
          return drag;
        };
}

/// The chip under the pointer while entries are dragged.
class FilesDragFeedback extends StatelessWidget {
  const FilesDragFeedback({required this.label, required this.icon, super.key});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Transform.translate(
      offset: const Offset(12, 12),
      child: Material(
        elevation: 6,
        color: colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ShellIcon(icon, color: colorScheme.onSecondaryContainer),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colorScheme.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A place a drag of entries can drop into: [folder]. Outlined while a drop
/// would land there; with [onSpringLoad], a hover long enough opens it.
class FilesDropTarget extends HookWidget {
  const FilesDropTarget({
    required this.folder,
    required this.onDrop,
    required this.child,
    this.onSpringLoad,
    this.borderRadius = BorderRadius.zero,
    super.key,
  });

  final String folder;
  final void Function(FilesDragData data, String folder) onDrop;
  final VoidCallback? onSpringLoad;
  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final spring = useRef<Timer?>(null);
    useEffect(
      () =>
          () => spring.value?.cancel(),
      const [],
    );

    void stopSpring() {
      spring.value?.cancel();
      spring.value = null;
    }

    return DragTarget<FilesDragData>(
      onWillAcceptWithDetails: (details) {
        final accepted = filesCanDrop(details.data, folder);
        final onSpringLoad = this.onSpringLoad;
        if (accepted && onSpringLoad != null && spring.value == null) {
          spring.value = Timer(filesSpringLoadDelay, () {
            spring.value = null;
            onSpringLoad();
          });
        }
        return accepted;
      },
      onLeave: (_) => stopSpring(),
      onAcceptWithDetails: (details) {
        stopSpring();
        onDrop(details.data, folder);
      },
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          border: candidates.isEmpty
              ? null
              : Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: 2,
                ),
        ),
        child: child,
      ),
    );
  }
}

/// The icon of dragged entries: a folder, a file, or several.
IconData filesDragIcon(List<String> paths, {required bool isDirectory}) =>
    paths.length > 1
    ? MdiIcons.fileMultipleOutline
    : isDirectory
    ? MdiIcons.folderOutline
    : MdiIcons.fileOutline;
