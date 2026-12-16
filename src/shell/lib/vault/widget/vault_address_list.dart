import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer.dart';
import 'package:shell/application/provider/app_drawer_desktop_entries.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/widget/vault_account_list.dart';

/// The prefix of an application's address in a vault: `app://<id>`, the id
/// of its desktop file.
const _appScheme = 'app://';

/// The application [address] names, by its desktop file id; null for a site
/// or another address.
String? vaultAddressApp(String address) =>
    address.startsWith(_appScheme) && address.length > _appScheme.length
    ? address.substring(_appScheme.length)
    : null;

/// The address of [entry]'s application in a vault: `app://` and its desktop
/// file's id; null without one.
String? vaultAppAddress(LocalizedDesktopEntry entry) {
  final id = entry.desktopEntry.id;
  if (id == null || id.isEmpty) {
    return null;
  }
  final name = id.endsWith('.desktop')
      ? id.substring(0, id.length - '.desktop'.length)
      : id;
  return '$_appScheme$name';
}

/// [text] as a site's address: `https://` when no scheme is typed; null when
/// it names no web host.
String? vaultSiteAddress(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) {
    return null;
  }
  final address = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(address);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty ||
      // A bare word is a search, not a host (`localhost` aside).
      (!uri.host.contains('.') && uri.host != 'localhost')) {
    return null;
  }
  return address;
}

const _iconSize = 24.0;

/// One address of an entry: a site by its host, an application by its name
/// and icon, any other as it is written. [onRemove] adds a button taking it
/// out.
class VaultAddressTile extends ConsumerWidget {
  const VaultAddressTile({
    required this.address,
    this.onRemove,
    this.contentPadding,
    super.key,
  });

  final String address;
  final VoidCallback? onRemove;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appId = vaultAddressApp(address);
    final site = appId == null ? Uri.tryParse(address) : null;
    final isSite =
        site != null &&
        (site.isScheme('http') || site.isScheme('https')) &&
        site.host.isNotEmpty;
    final appName = appId == null
        ? null
        : ref
              .watch(localizedDesktopEntryForIdProvider(appId))
              .value
              ?.entries[DesktopEntryKey.name.string];

    final (Widget leading, String title, String? subtitle) = switch (appId) {
      final appId? => (
        SizedBox.square(
          dimension: _iconSize,
          child: AppIconById(
            id: appId,
            fallback: const ShellIcon(MdiIcons.application),
          ),
        ),
        appName ?? appId,
        appName == null ? null : appId,
      ),
      _ when isSite => (
        const ShellIcon(MdiIcons.web),
        site.hasPort ? '${site.host}:${site.port}' : site.host,
        // The rest of the address, when there is more than the site.
        site.path.length > 1 || site.hasQuery ? address : null,
      ),
      _ => (const ShellIcon(MdiIcons.linkVariant), address, null),
    };

    return ListTile(
      contentPadding: contentPadding,
      leading: leading,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: onRemove == null
          ? null
          : IconButton(
              tooltip: context.l10n.vaultRemove,
              icon: const ShellIcon(MdiIcons.close),
              onPressed: onRemove,
            ),
    );
  }
}

/// The sites and applications an entry is for, as a list: each taken out
/// by its button; one more added from the field under them, which offers
/// the site typed and the installed applications matching it
/// (`docs/design/form_elements.md`).
class VaultAddressEditor extends StatelessWidget {
  const VaultAddressEditor({
    required this.addresses,
    required this.onChanged,
    this.enabled = true,
    super.key,
  });

  final List<String> addresses;
  final ValueChanged<List<String>> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    void add(String address) {
      if (!addresses.any(
        (known) => known.toLowerCase() == address.toLowerCase(),
      )) {
        onChanged([...addresses, address]);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            l10n.vaultAddresses,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        for (final address in addresses)
          VaultAddressTile(
            key: ValueKey(address),
            address: address,
            contentPadding: EdgeInsets.zero,
            onRemove: enabled
                ? () => onChanged([
                    for (final other in addresses)
                      if (other != address) other,
                  ])
                : null,
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: _AddressField(
            exclude: addresses,
            enabled: enabled,
            onAdd: add,
          ),
        ),
      ],
    );
  }
}

/// What the field under the addresses offers to add.
sealed class _Choice {
  const _Choice();
}

/// The site typed, as an address ([vaultSiteAddress]).
final class _SiteChoice extends _Choice {
  const _SiteChoice(this.address);

  final String address;
}

/// An installed application, by the id of its desktop file.
final class _ApplicationChoice extends _Choice {
  const _ApplicationChoice(this.id, this.name);

  final String id;
  final String name;
}

/// Adds a site or an application: what is typed is offered as a site when
/// it is an address, then the installed applications matching it, as the
/// launcher searches them; the arrows choose, Enter or a click adds.
class _AddressField extends HookConsumerWidget {
  const _AddressField({
    required this.exclude,
    required this.enabled,
    required this.onAdd,
  });

  /// The entry's addresses: their applications are not offered again.
  final List<String> exclude;
  final bool enabled;
  final ValueChanged<String> onAdd;

  static const _shown = 6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final controller = useTextEditingController();
    final focusNode = useFocusNode();
    final error = useState<String?>(null);
    // Loaded while the field is shown, for the offers to come at once.
    ref.watch(appDrawerDesktopEntriesProvider);

    Iterable<_Choice> choices(TextEditingValue value) {
      final text = value.text.trim();
      final known = {
        for (final address in exclude) ?vaultAddressApp(address)?.toLowerCase(),
      };
      final applications = [
        for (final entry
            in ref.read(appDrawerFilteredDesktopEntriesProvider(text)).value ??
                const <LocalizedDesktopEntry>[])
          if (_idOf(entry) case final id?)
            if (!known.contains(id.toLowerCase()))
              _ApplicationChoice(
                id,
                entry.entries[DesktopEntryKey.name.string] ?? id,
              ),
      ];
      return [
        if (vaultSiteAddress(text) case final address?) _SiteChoice(address),
        ...applications.take(_shown),
      ];
    }

    void add(_Choice choice) {
      onAdd(switch (choice) {
        _SiteChoice(:final address) => address,
        _ApplicationChoice(:final id) => '$_appScheme$id',
      });
      controller.clear();
      error.value = null;
      // For one more: Enter would leave it otherwise.
      focusNode.requestFocus();
    }

    return RawAutocomplete<_Choice>(
      textEditingController: controller,
      focusNode: focusNode,
      optionsBuilder: choices,
      displayStringForOption: (_) => '',
      onSelected: add,
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) =>
          TextField(
            controller: controller,
            focusNode: focusNode,
            enabled: enabled,
            autocorrect: false,
            keyboardType: TextInputType.url,
            onChanged: (_) => error.value = null,
            onSubmitted: (text) {
              if (choices(TextEditingValue(text: text)).isEmpty) {
                if (text.trim().isNotEmpty) {
                  error.value = l10n.vaultNotAnAddress;
                }
                // Kept for the user to correct.
                focusNode.requestFocus();
              } else {
                onFieldSubmitted();
              }
            },
            decoration: InputDecoration(
              hintText: l10n.vaultAddAddress,
              errorText: error.value,
              prefixIcon: const ShellIcon(MdiIcons.plus),
            ),
          ),
      optionsViewBuilder: (context, onSelected, options) =>
          _Choices(options: options.toList(), onSelected: onSelected),
    );
  }

  /// The id of [entry]'s desktop file, without its extension.
  static String? _idOf(LocalizedDesktopEntry entry) =>
      switch (vaultAppAddress(entry)) {
        final address? => vaultAddressApp(address),
        null => null,
      };
}

/// The choices under the field, the one the arrows are on highlighted.
class _Choices extends StatelessWidget {
  const _Choices({required this.options, required this.onSelected});

  final List<_Choice> options;
  final AutocompleteOnSelected<_Choice> onSelected;

  static const _maxHeight = 320.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final highlighted = AutocompleteHighlightedOption.of(context);
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Material(
        elevation: 3,
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(4),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: _maxHeight),
          child: ListView(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            children: [
              for (final (index, choice) in options.indexed)
                switch (choice) {
                  _SiteChoice(:final address) => ListTile(
                    key: const ValueKey('site'),
                    selected: index == highlighted,
                    leading: const ShellIcon(MdiIcons.webPlus),
                    title: Text(
                      vaultSiteLabel(address),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(l10n.vaultAddWebsite),
                    onTap: () => onSelected(choice),
                  ),
                  _ApplicationChoice(:final id, :final name) => ListTile(
                    key: ValueKey(id),
                    selected: index == highlighted,
                    leading: SizedBox.square(
                      dimension: _iconSize,
                      child: AppIconById(
                        id: id,
                        fallback: const ShellIcon(MdiIcons.application),
                      ),
                    ),
                    title: Text(name),
                    onTap: () => onSelected(choice),
                  ),
                },
            ],
          ),
        ),
      ),
    );
  }
}
