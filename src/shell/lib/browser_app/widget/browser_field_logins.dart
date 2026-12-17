import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_events.dart';
import 'package:shell/browser_app/provider/browser_logins.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// Below the login field the user clicked in (`BrowserLoginFieldState`) of
/// Browser tile [windowId]'s page, over the page, which sees nothing of it:
/// the way to the logins below the tab (`BrowserTabLogins`), with their
/// number when known. The keyboard stays in the field: its script gives it
/// the arrows, Enter and Escape while it is shown.
///
/// Shown only while a vault is open, or can be.
class BrowserFieldLogins extends HookConsumerWidget {
  const BrowserFieldLogins({required this.windowId, super.key});

  final ApplicationTileId windowId;

  static const double _minWidth = 280;

  /// About the entry's height, to place it above the field when it would not
  /// fit below.
  static const double _height = 56;
  static const double _gap = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final field = ref.watch(browserLoginFieldStateProvider(windowId));
    final site = ref.watch(browserLoginSiteProvider(windowId));
    final isTabListShown = ref.watch(browserLoginListProvider(windowId));
    final vaults = ref.watch(vaultsProvider);
    final isSelected = useState(false);
    final isShown =
        field != null &&
        site.isNotEmpty &&
        !isTabListShown &&
        ref
            .watch(vaultProfilesProvider)
            .any(
              (profile) => switch (vaults[profile.id]?.status) {
                VaultStatus.ready || VaultStatus.locked => true,
                _ => false,
              },
            );
    final notice = ref.watch(browserLoginNoticeProvider(windowId)).value;
    final accounts = notice?.site == site ? notice?.accounts : null;

    useEffect(() {
      isSelected.value = false;
      return null;
    }, [field == null, site]);
    // The script takes the keys only while the entry is shown.
    useEffect(() {
      unawaited(
        BrowserPages.loginList(
          windowId,
          shown: isShown,
        ).then<void>((_) {}, onError: (_) {}),
      );
      return null;
    }, [isShown]);

    void dismiss() =>
        ref.read(browserLoginFieldStateProvider(windowId).notifier).dismiss();

    void open() {
      dismiss();
      ref.read(browserLoginListProvider(windowId).notifier).show();
    }

    // The keys come to the latest build's state.
    final latest = useRef((isShown: isShown, isSelected: isSelected.value))
      ..value = (isShown: isShown, isSelected: isSelected.value);
    useEffect(() {
      final subscription = ref.read(browserEventsProvider).listen((event) {
        if (event case BrowserLoginKeyMessage(
          :final tileId,
          :final key,
        ) when tileId == windowId.uuid) {
          final (:isShown, isSelected: selected) = latest.value;
          if (!isShown) {
            return;
          }
          switch (key) {
            case BrowserLoginKey.down || BrowserLoginKey.up:
              isSelected.value = !selected;
            case BrowserLoginKey.enter:
              if (selected) {
                open();
              }
            case BrowserLoginKey.escape:
              dismiss();
          }
        }
      });
      return subscription.cancel;
    }, [windowId]);

    if (!isShown) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        // The page's window is drawn from the tile's corner, at its size.
        final fieldRect = Rect.fromLTWH(
          field.x,
          field.y,
          field.width,
          field.height,
        );
        final width = math.min(
          math.max(fieldRect.width, _minWidth),
          constraints.maxWidth,
        );
        final below = constraints.maxHeight - fieldRect.bottom - _gap;
        final top = below >= _height || below >= fieldRect.top
            ? fieldRect.bottom + _gap
            : math.max(0, fieldRect.top - _gap - _height).toDouble();
        final left = fieldRect.left.clamp(
          0,
          math.max(0, constraints.maxWidth - width),
        );
        return Stack(
          children: [
            Positioned(
              left: left.toDouble(),
              top: top,
              width: width,
              // The page keeps the keyboard.
              child: ExcludeFocus(
                child: Material(
                  elevation: 3,
                  color: colors.surfaceContainer,
                  clipBehavior: Clip.antiAlias,
                  borderRadius: BorderRadius.circular(4),
                  child: ListTile(
                    key: const ValueKey('field-logins'),
                    dense: true,
                    selected: isSelected.value,
                    selectedTileColor: colors.secondaryContainer,
                    leading: const ShellIcon(MdiIcons.keyVariant),
                    title: Text(l10n.vaultFillLogin),
                    subtitle: accounts == null
                        ? null
                        : Text(l10n.vaultAccountsAvailable(accounts)),
                    trailing: const ShellIcon(MdiIcons.chevronRight),
                    onTap: open,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
