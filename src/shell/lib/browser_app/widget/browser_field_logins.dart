import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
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
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';
import 'package:shell/vault/widget/vault_account_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// A choice of the accounts below a login field.
sealed class _Choice {
  const _Choice();
}

/// Fills the page with [account] of [provider].
final class _Account extends _Choice {
  const _Account(this.provider, this.account);

  final String provider;
  final VaultAccount account;
}

/// Opens the accounts below the tab, where a locked vault is opened and a
/// manager may ask its user: [provider]'s, [locked] or not, or any's when
/// null.
final class _More extends _Choice {
  const _More(this.provider, {this.locked = false});

  final String? provider;
  final bool locked;
}

/// Creates a login of the site in [provider]'s vault, in the accounts below
/// the tab; in any's when null.
final class _Create extends _Choice {
  const _Create(this.provider);

  final String? provider;
}

/// The accounts of Browser tile [windowId]'s page's site, below the login
/// field the user clicked in (`BrowserLoginFieldState`), over the page, which
/// sees nothing of them. The keyboard stays in the field: its script gives
/// them the arrows, Enter and Escape while they are shown.
///
/// Only the accounts a vault gives without asking its user anything are
/// listed: a locked vault, or a manager that may ask, offers to open the
/// accounts below the tab instead. Nothing is shown without either.
class BrowserFieldLogins extends HookConsumerWidget {
  const BrowserFieldLogins({required this.windowId, super.key});

  final ApplicationTileId windowId;

  static const double _minWidth = 280;

  /// About a row's height, to place the list above the field when it would
  /// not fit below, and to scroll past five.
  static const double _rowHeight = 64;
  static const int _rows = 5;
  static const double _gap = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final field = ref.watch(browserLoginFieldStateProvider(windowId));
    final site = ref.watch(browserLoginSiteProvider(windowId));
    final isTabListShown = ref.watch(browserLoginListProvider(windowId));
    final profiles = {
      for (final profile in ref.watch(vaultProfilesProvider))
        profile.id: profile,
    };
    final providers = profiles.keys;
    final vaults = ref.watch(vaultsProvider);
    final selected = useState(-1);
    final isFilling = useState(false);

    final isWanted = field != null && site.isNotEmpty;
    final choices = <_Choice>[];
    if (isWanted && !isTabListShown) {
      final more = <String>[];
      // The vaults known to have no account for the site, that can have one.
      final empty = <String>[];
      var isLoading = false;
      for (final provider in providers) {
        switch (vaults[provider]) {
          case Vault(
            status: VaultStatus.ready,
            capabilities: VaultCapabilities(findMayAsk: false),
          ):
            final found = ref.watch(
              vaultPageAccountsProvider(provider, windowId),
            );
            for (final account in found.value ?? const <VaultAccount>[]) {
              choices.add(_Account(provider, account));
            }
            isLoading |= found.isLoading;
            if (found.value case [] when vaults[provider]!.capabilities!.edit) {
              empty.add(provider);
            }
          case Vault(status: VaultStatus.ready || VaultStatus.locked):
            more.add(provider);
          default:
        }
      }
      if (choices.isEmpty && !isLoading && empty.isNotEmpty) {
        choices.add(_Create(empty.length == 1 ? empty.single : null));
      }
      if (more.isNotEmpty) {
        choices.add(
          more.length == 1
              ? _More(
                  more.single,
                  locked: vaults[more.single]?.status == VaultStatus.locked,
                )
              : const _More(null),
        );
      }
    }
    final isShown = choices.isNotEmpty;
    final current = selected.value < choices.length ? selected.value : -1;

    useEffect(() {
      selected.value = -1;
      return null;
    }, [field == null, site]);
    // The script takes the keys only while the accounts are shown.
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

    Future<void> choose(_Choice choice) async {
      dismiss();
      switch (choice) {
        case _More():
          ref.read(browserLoginListProvider(windowId).notifier).show();
        case _Create(:final provider):
          if (provider != null) {
            ref.read(vaultNewLoginProvider(windowId).notifier).ask(provider);
          }
          ref.read(browserLoginListProvider(windowId).notifier).show();
        case _Account(:final provider, :final account):
          if (isFilling.value) {
            return;
          }
          isFilling.value = true;
          try {
            await VaultRequests.fillPage(
              provider,
              windowId,
              account: account.id,
              origin: site,
            );
          } on PlatformException {
            // The accounts below the tab say why.
            if (ref.context.mounted) {
              ref.read(browserLoginListProvider(windowId).notifier).show();
            }
          } finally {
            if (context.mounted) {
              isFilling.value = false;
            }
          }
      }
    }

    // The keys come to the latest build's choices and site.
    final latest = useRef((choices: choices, current: current, choose: choose))
      ..value = (choices: choices, current: current, choose: choose);
    useEffect(() {
      final subscription = ref.read(browserEventsProvider).listen((event) {
        if (event case BrowserLoginKeyMessage(
          :final tileId,
          :final key,
        ) when tileId == windowId.uuid) {
          final (:choices, :current, :choose) = latest.value;
          if (choices.isEmpty) {
            return;
          }
          switch (key) {
            case BrowserLoginKey.down:
              selected.value = (current + 1) % choices.length;
            case BrowserLoginKey.up:
              selected.value = current <= 0 ? choices.length - 1 : current - 1;
            case BrowserLoginKey.enter:
              if (current >= 0) {
                unawaited(choose(choices[current]));
              }
            case BrowserLoginKey.escape:
              dismiss();
          }
        }
      });
      return subscription.cancel;
    }, [windowId]);

    if (!isShown || field == null) {
      return const SizedBox.shrink();
    }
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
        final height = math.min(choices.length, _rows) * _rowHeight;
        final below = constraints.maxHeight - fieldRect.bottom - _gap;
        final top = below >= height || below >= fieldRect.top
            ? fieldRect.bottom + _gap
            : math.max(0, fieldRect.top - _gap - height).toDouble();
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
              child: _List(
                choices: choices,
                current: current,
                onChoose: (choice) => unawaited(choose(choice)),
                l10n: l10n,
                names: {
                  for (final MapEntry(:key, :value) in profiles.entries)
                    key: vaultName(value),
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _List extends StatelessWidget {
  const _List({
    required this.choices,
    required this.current,
    required this.onChoose,
    required this.l10n,
    required this.names,
  });

  /// The vaults' names, by their profile's id.
  final Map<String, String> names;

  final List<_Choice> choices;
  final int current;
  final ValueChanged<_Choice> onChoose;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // The page keeps the keyboard.
    return ExcludeFocus(
      child: Material(
        elevation: 3,
        color: colors.surfaceContainer,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: BrowserFieldLogins._rows * BrowserFieldLogins._rowHeight,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              for (final (index, choice) in choices.indexed)
                _row(context, choice, isSelected: index == current),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    _Choice choice, {
    required bool isSelected,
  }) {
    final (Widget icon, title, subtitle) = switch (choice) {
      _Account(:final account) => (
        VaultAccountIcon(account),
        account.userName.isEmpty ? l10n.vaultNoUserName : account.userName,
        account.title,
      ),
      _More(:final provider?, :final locked) => (
        const ShellIcon(MdiIcons.keyVariant),
        l10n.vaultFillLogin,
        switch (names[provider] ?? '') {
          final name when locked => l10n.vaultLocked(name),
          final name => name,
        },
      ),
      _More() => (
        const ShellIcon(MdiIcons.keyVariant),
        l10n.vaultFillLogin,
        null,
      ),
      _Create(:final provider) => (
        const ShellIcon(MdiIcons.accountPlusOutline),
        l10n.vaultCreateLogin,
        provider == null || names.length < 2 ? null : names[provider],
      ),
    };
    // At its own height: its lines centered in it.
    return ListTile(
      dense: true,
      selected: isSelected,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: icon,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () => onChoose(choice),
    );
  }
}
