import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/logs_for_pid.dart';
import 'package:shell/application/widget/app_icon.dart';
import 'package:shell/capture/provider/recording_workspaces.dart';
import 'package:shell/capture/provider/screen_cast_indicator.dart';
import 'package:shell/capture/widget/hidden_from_captures.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/widget/vault_window_logins.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/hosted_tiles.dart';
import 'package:shell/window/provider/window_navigator.dart';
import 'package:shell/window/widget/display_mode_menu.dart';
import 'package:shell/window/widget/tile_tab.dart';
import 'package:shell/window/widget/window_icon.dart';

/// The tab of tile [windowId], in its workspace's panel or, for a tile shown
/// over another (see `HostedTiles`), in that one's dialog area, where it can
/// be taken out.
class ApplicationTileTab extends ConsumerWidget {
  const ApplicationTileTab({
    required this.windowId,
    required this.isSelected,
    super.key,
  });

  final ApplicationTileId windowId;
  final bool isSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = ref.watch(applicationTileStateProvider(windowId));
    final notifier = ref.read(applicationTileStateProvider(windowId).notifier);
    final metaWindowId = window.metaWindowId;
    final nativeState = window.native?.state;
    final app = nativeState == null ? null : nativeApplicationOf(nativeState);
    // The tab shows the live window title. `properties.title` is the tile's
    // durable identity and deliberately keeps a specific title while the
    // window still reports its generic startup title.
    // An open native application may name what it shows live.
    final liveTitle = metaWindowId == null
        ? (app != null && window.isOpen ? app.liveTitle(ref, windowId) : null)
        : ref.watch(
            metaWindowStateProvider(metaWindowId).select((w) => w.title),
          );
    final title = (liveTitle == null || liveTitle.trim().isEmpty)
        ? window.properties.title
        : liveTitle;
    // The windows a login may be typed into: the tile's, and its dialogs'.
    final loginWindows = <MetaWindowId>{
      if (app == null &&
          metaWindowId != null &&
          window.displayMode != DisplayMode.game) ...{
        metaWindowId,
        for (final dialog in ref.watch(dialogSetForWindowProvider(windowId)))
          ref.watch(dialogWindowStateProvider(dialog)).metaWindowId,
      },
    };
    final nativeTab = app?.tab(
      ref,
      windowId,
      nativeState!,
      isSelected: isSelected,
      isOpen: window.native?.isOpen ?? false,
      hasWindow: metaWindowId != null,
    );
    final privateIcon = window.private && window.isOpen
        ? app?.privateIcon(ref, windowId)
        : null;
    final isHosted = ref.watch(hostOfTileProvider(windowId)) != null;
    final tab = TileTab(
      icon: privateIcon == null
          ? WindowIcon(window: window)
          : AppIconByData(data: privateIcon),
      badge: window.private ? MdiIcons.incognito : null,
      title: title ?? context.l10n.unknown,
      isSelected: isSelected,
      isRunning: window.isOpen,
      // A native application's long work (a copy, a page loading) rings the
      // icon.
      progress: app?.progress(ref, windowId),
      onIconTap: nativeTab?.onIconTap,
      // A native application may show something else in place of the title (a
      // page's navigation).
      controls: nativeTab?.label,
      controlsWidth: nativeTab?.labelWidth,
      onClose: notifier.closeWindow,
      actions: [
        ?nativeTab?.action,
        const SizedBox(width: 8),
        // Another application's password field: its accounts, as Web's key
        // shows a page's. As wide as the tab's other buttons.
        if (app == null && loginWindows.isNotEmpty)
          VaultWindowLoginButton(
            tile: windowId,
            windows: loginWindows,
            appId: window.properties.appId,
            width: 32,
          ),
        if (metaWindowId != null) StopRecordingAction(window: metaWindowId),
        if (isSelected && isHosted)
          ExtractTabAction(onPressed: () => _extract(ref, windowId)),
      ],
    );
    // The accounts typed into its window attach below it: another
    // application's, a page's without a login found.
    return VaultTabAnchor(
      tile: windowId,
      child: HiddenFromCaptures(
        hidden: window.private,
        isLine: true,
        child: nativeTab?.wrap?.call(tab) ?? tab,
      ),
    );
  }
}

/// Whether tile [windowId] is private, as a menu entry; nothing for one shown
/// over another tile, which is private as that one is.
class PrivateMenuItem extends ConsumerWidget {
  const PrivateMenuItem({required this.windowId, super.key});

  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(hostOfTileProvider(windowId)) != null) {
      return const SizedBox.shrink();
    }
    final private = ref.watch(
      applicationTileStateProvider(windowId).select((window) => window.private),
    );
    // The menu closes, and this entry goes, before its action runs.
    final container = ProviderScope.containerOf(context, listen: false);
    return CheckedMenuItem(
      icon: const ShellIcon(MdiIcons.incognito),
      label: context.l10n.privateTile,
      isChecked: private,
      onPressed: () {
        // What is open over the tile changes with it, and may lose something
        // too: the newest, which lies over the rest, asks for all.
        final hosted = container.read(hostedTilesOfProvider(windowId));
        for (final tile in [...hosted.reversed, windowId]) {
          if (_asksPrivacy(container, tile)) {
            if (tile != windowId) {
              container.read(windowNavigatorProvider)(tile);
            }
            return;
          }
        }
        container
            .read(applicationTileStateProvider(windowId).notifier)
            .setPrivate(private: !private);
      },
    );
  }
}

/// Whether the application open in [tile] asks before it becomes private, or no
/// longer is (see `NativeApplication.asksPrivacy`).
bool _asksPrivacy(ProviderContainer container, ApplicationTileId tile) {
  final native = container.read(applicationTileStateProvider(tile)).native;
  return native != null &&
      native.isOpen &&
      nativeApplicationOf(
        native.state,
      ).asksPrivacy(container, tile, native.state);
}

/// Stops what records [window]; nothing while nothing does.
class StopRecordingAction extends ConsumerWidget {
  const StopRecordingAction({required this.window, super.key});

  final MetaWindowId window;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(recordingSessionsForMetaWindowProvider(window));
    if (sessions.isEmpty) {
      return const SizedBox.shrink();
    }
    return TileTabAction(
      icon: MdiIcons.stopCircleOutline,
      tooltip: context.l10n.stopRecording,
      color: Colors.red,
      onPressed: () =>
          sessions.forEach(ref.read(screenCastIndicatorProvider.notifier).stop),
    );
  }
}

/// The menu of tile [windowId]'s tab.
List<Widget> applicationTileMenuItems(
  BuildContext context,
  WidgetRef ref,
  ApplicationTileId windowId,
) {
  final window = ref.read(applicationTileStateProvider(windowId));
  return [
    ...switch (window.source) {
      // A native application's own entries.
      NativeSource(state: final nativeState) => nativeApplicationOf(
        nativeState,
      ).menuItems(windowId, nativeState),
      ClientSource() => _clientMenuItems(context, ref, windowId),
    },
    Consumer(
      builder: (context, subref, child) {
        if (subref.watch(hostOfTileProvider(windowId)) != null) {
          return const SizedBox.shrink();
        }
        return PersistentMenuItem(
          persistent: subref.watch(
            applicationTileStateProvider(
              windowId,
            ).select((window) => window.persistent),
          ),
          onChanged: (persistent) => ref
              .read(applicationTileStateProvider(windowId).notifier)
              .setPersistent(persistent: persistent),
        );
      },
    ),
    PrivateMenuItem(windowId: windowId),
    Consumer(
      builder: (context, subref, child) =>
          subref.watch(hostOfTileProvider(windowId)) != null
          ? ExtractMenuItem(onPressed: () => _extract(ref, windowId))
          : const SizedBox.shrink(),
    ),
    CloseMenuItem(
      onPressed: () => ref
          .read(applicationTileStateProvider(windowId).notifier)
          .closeWindow(),
    ),
  ];
}

void _extract(WidgetRef ref, ApplicationTileId windowId) =>
    unawaited(ref.read(hostedTilesProvider.notifier).extract(windowId));

/// A client's entries: its process, how it shows its window, and what the
/// tile saved of it.
List<Widget> _clientMenuItems(
  BuildContext context,
  WidgetRef ref,
  ApplicationTileId windowId,
) => [
  executionLogsMenuItem(
    context,
    ref,
    pid: () => ref.read(applicationTileStateProvider(windowId)).client?.pid,
  ),
  Consumer(
    builder: (context, subref, child) {
      final displayMode = subref.watch(
        applicationTileStateProvider(
          windowId,
        ).select((value) => value.displayMode),
      );
      return SubmenuButton(
        menuChildren: displayModeMenuItems(
          context,
          selectedMode: displayMode,
          onSelected: ref
              .read(applicationTileStateProvider(windowId).notifier)
              .setDisplayMode,
        ),
        child: Text(context.l10n.displayMode),
      );
    },
  ),
  Consumer(
    builder: (context, subref, child) {
      final window = subref.read(applicationTileStateProvider(windowId));
      if (window.client?.resumeContext == null &&
          window.properties.title == null) {
        return const SizedBox.shrink();
      }
      return MenuItemButton(
        onPressed: () {
          ref
              .read(applicationTileStateProvider(windowId).notifier)
              .forgetResumeContext();
        },
        leadingIcon: const ShellIcon(MdiIcons.eraser),
        child: Text(context.l10n.forgetSavedContext),
      );
    },
  ),
];

/// Shows the logs of the process [pid] gives. An entry acts once its menu has
/// gone: through the [context] and [ref] of the tab.
Widget executionLogsMenuItem(
  BuildContext context,
  WidgetRef ref, {
  required int? Function() pid,
}) => MenuItemButton(
  onPressed: () {
    if (pid() case final pid?) {
      ref.read(logsForPidProvider(pid).notifier).openLogsDialog(context);
    }
  },
  leadingIcon: const ShellIcon(MdiIcons.headCog),
  child: Text(context.l10n.showExecutionLogs),
);

/// Takes what a dialog area shows out to a tile of its own.
class ExtractTabAction extends StatelessWidget {
  const ExtractTabAction({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TileTabAction(
    icon: MdiIcons.openInNew,
    tooltip: context.l10n.extractToNewTile,
    onPressed: onPressed,
  );
}

/// [ExtractTabAction], in the tab's menu.
class ExtractMenuItem extends StatelessWidget {
  const ExtractMenuItem({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => MenuItemButton(
    onPressed: onPressed,
    leadingIcon: const ShellIcon(MdiIcons.openInNew),
    child: Text(context.l10n.extractToNewTile),
  );
}

class CloseMenuItem extends StatelessWidget {
  const CloseMenuItem({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => MenuItemButton(
    onPressed: onPressed,
    leadingIcon: const ShellIcon(MdiIcons.close),
    child: Text(context.l10n.close),
  );
}
