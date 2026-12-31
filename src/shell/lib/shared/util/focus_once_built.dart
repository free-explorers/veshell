import 'package:flutter/widgets.dart';

/// Gives [node] the keyboard once what it belongs to is built: a menu opens
/// before its entries are, and may be closed again by then.
void focusOnceBuilt(FocusNode node) =>
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (node.context != null) {
        node.requestFocus();
      }
    });
