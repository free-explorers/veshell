import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/app_drawer.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/search_field.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The prefix of an application's address in a vault: `app://<id>`, the id
/// of its desktop file.
const _appScheme = 'app://';

/// The application [address] names, by its desktop file id; null for a site
/// or another address.
String? vaultAddressApp(String address) =>
    address.startsWith(_appScheme) && address.length > _appScheme.length
    ? address.substring(_appScheme.length)
    : null;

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

enum _Adding { nothing, site, application }

/// The sites and applications an entry is for, as a list: each taken out
/// by its button, a site added by its address, an application chosen among
/// the installed ones (`docs/design/form_elements.md`).
class VaultAddressEditor extends HookWidget {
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
    final adding = useState(_Adding.nothing);

    void add(String address) {
      if (!addresses.any(
        (known) => known.toLowerCase() == address.toLowerCase(),
      )) {
        onChanged([...addresses, address]);
      }
      adding.value = _Adding.nothing;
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
        if (addresses.isEmpty && adding.value == _Adding.nothing)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              l10n.vaultNoAddress,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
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
        switch (adding.value) {
          _Adding.site => _SiteField(
            onAdd: add,
            onCancel: () => adding.value = _Adding.nothing,
          ),
          _Adding.application => _ApplicationChooser(
            exclude: addresses,
            onAdd: add,
            onCancel: () => adding.value = _Adding.nothing,
          ),
          _Adding.nothing => Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: enabled ? () => adding.value = _Adding.site : null,
                icon: const ShellIcon(MdiIcons.webPlus),
                label: Text(l10n.vaultAddWebsite),
              ),
              TextButton.icon(
                onPressed: enabled
                    ? () => adding.value = _Adding.application
                    : null,
                icon: const ShellIcon(MdiIcons.applicationOutline),
                label: Text(l10n.vaultAddApplication),
              ),
            ],
          ),
        },
      ],
    );
  }
}

/// A site's address typed, added on Enter or by its button.
class _SiteField extends HookWidget {
  const _SiteField({required this.onAdd, required this.onCancel});

  final ValueChanged<String> onAdd;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = useTextEditingController();
    final error = useState<String?>(null);

    void submit() {
      if (vaultSiteAddress(text.text) case final address?) {
        onAdd(address);
      } else {
        error.value = l10n.vaultNotAnAddress;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: TextField(
        controller: text,
        autofocus: true,
        autocorrect: false,
        keyboardType: TextInputType.url,
        onChanged: (_) => error.value = null,
        onSubmitted: (_) => submit(),
        decoration: InputDecoration(
          hintText: l10n.vaultSiteAddressHint,
          errorText: error.value,
          prefixIcon: const ShellIcon(MdiIcons.web),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: l10n.cancel,
                icon: const ShellIcon(MdiIcons.close),
                onPressed: onCancel,
              ),
              IconButton(
                tooltip: l10n.add,
                icon: const ShellIcon(MdiIcons.check),
                onPressed: submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The installed applications, searched as the launcher does; the one
/// clicked is added as `app://<id>`.
class _ApplicationChooser extends HookConsumerWidget {
  const _ApplicationChooser({
    required this.exclude,
    required this.onAdd,
    required this.onCancel,
  });

  /// The entry's addresses: their applications are not offered again.
  final List<String> exclude;
  final ValueChanged<String> onAdd;
  final VoidCallback onCancel;

  static const _shown = 6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final search = useTextEditingController();
    final text = useListenableSelector(search, () => search.text.trim());
    final known = {
      for (final address in exclude) ?vaultAddressApp(address)?.toLowerCase(),
    };
    final applications = [
      for (final entry
          in ref.watch(appDrawerFilteredDesktopEntriesProvider(text)).value ??
              const <LocalizedDesktopEntry>[])
        if (_idOf(entry) case final id?)
          if (!known.contains(id.toLowerCase())) (id, entry),
    ].take(_shown);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            spacing: 4,
            children: [
              Expanded(
                child: SearchField(
                  controller: search,
                  autofocus: true,
                  hintText: l10n.searchApps,
                ),
              ),
              IconButton(
                tooltip: l10n.cancel,
                icon: const ShellIcon(MdiIcons.close),
                onPressed: onCancel,
              ),
            ],
          ),
        ),
        for (final (id, entry) in applications)
          ListTile(
            key: ValueKey(id),
            contentPadding: EdgeInsets.zero,
            leading: SizedBox.square(
              dimension: _iconSize,
              child: AppIconById(
                id: id,
                fallback: const ShellIcon(MdiIcons.application),
              ),
            ),
            title: Text(entry.entries[DesktopEntryKey.name.string] ?? id),
            onTap: () => onAdd('$_appScheme$id'),
          ),
      ],
    );
  }

  /// The id of [entry]'s desktop file, without its extension.
  static String? _idOf(LocalizedDesktopEntry entry) {
    final id = entry.desktopEntry.id;
    if (id == null || id.isEmpty) {
      return null;
    }
    return id.endsWith('.desktop')
        ? id.substring(0, id.length - '.desktop'.length)
        : id;
  }
}
