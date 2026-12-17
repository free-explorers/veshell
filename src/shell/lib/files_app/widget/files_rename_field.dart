import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// An entry's name, edited in place: Enter or leaving the field renames it,
/// Escape keeps the old name. The name is selected without its extension,
/// so typing replaces only what usually changes.
class FilesRenameField extends HookWidget {
  const FilesRenameField({
    required this.name,
    required this.isDirectory,
    required this.onDone,
    this.style,
    super.key,
  });

  /// The pointer of the last press in a rename field. The field sees a
  /// press before the widgets around it, which ask whether it took it.
  static int? _pressedPointer;

  /// Whether [event] pressed in the field being edited: the tile must not
  /// take the keyboard from it then.
  static bool pressedInside(PointerDownEvent event) =>
      _pressedPointer == event.pointer;

  final String name;
  final bool isDirectory;

  /// The new name, or null when the rename is given up.
  final ValueChanged<String?> onDone;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final controller = useTextEditingController(text: name);
    final focusNode = useFocusNode();
    final done = useRef(false);

    void finish(String? value) {
      if (done.value) {
        return;
      }
      done.value = true;
      final trimmed = value?.trim();
      onDone(
        trimmed == null || trimmed.isEmpty || trimmed == name ? null : trimmed,
      );
    }

    useEffect(() {
      final dot = isDirectory ? -1 : name.lastIndexOf('.');
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: dot > 0 ? dot : name.length,
      );
      focusNode.requestFocus();
      void onFocus() {
        if (!focusNode.hasFocus) {
          finish(controller.text);
        }
      }

      focusNode.addListener(onFocus);
      return () => focusNode.removeListener(onFocus);
    }, const []);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => finish(null),
        // Taken here rather than left to the text input's action: a row or a
        // tile above the field could take Enter as its own activation first.
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            finish(controller.text),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
            finish(controller.text),
      },
      child: Listener(
        onPointerDown: (event) => _pressedPointer = event.pointer,
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          style: style,
          // In place of the name, in the row: outlined, its height.
          decoration: const InputDecoration(
            isDense: true,
            filled: false,
            contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            border: OutlineInputBorder(),
          ),
          onSubmitted: finish,
        ),
      ),
    );
  }
}
