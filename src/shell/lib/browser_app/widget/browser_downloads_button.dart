import 'dart:io';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/browser_app/model/browser_page.serializable.dart';
import 'package:shell/browser_app/provider/browser_downloads.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/util/format_bytes.dart';
import 'package:shell/shared/widget/panel_tab.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';

/// What the pages of Browser tile [windowId] downloaded, in its tab: an icon
/// ringed with the progress of what is under way, a check as one just ended,
/// opening the list. Nothing while the list is empty.
class BrowserDownloadsButton extends HookConsumerWidget {
  const BrowserDownloadsButton({required this.windowId, this.color, super.key});

  final ApplicationTileId windowId;

  /// The color of the tab's buttons, when not the theme's.
  final Color? color;

  static const double _menuWidth = 360;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final controller = useMemoized(MenuController.new);
    final downloads = ref.watch(
      browserDownloadsProvider.select(
        (downloads) =>
            downloads[windowId] ?? const IListConst<BrowserDownload>([]),
      ),
    );
    if (downloads.isEmpty) {
      return const SizedBox.shrink();
    }
    final notifier = ref.read(browserDownloadsProvider.notifier);
    final progress = browserDownloadsProgress(downloads);
    final hasFailed = downloads.first.status == BrowserDownloadStatus.failed;
    final hasJustFinished =
        progress == null &&
        ref.watch(browserEndedDownloadProvider(windowId))?.status ==
            BrowserDownloadStatus.finished;
    final (icon, iconColor) = hasJustFinished
        ? (MdiIcons.checkCircle, theme.colorScheme.primary)
        : hasFailed
        ? (MdiIcons.downloadOff, theme.colorScheme.error)
        : (MdiIcons.download, null);
    return MenuAnchor(
      controller: controller,
      consumeOutsideTap: true,
      style: const MenuStyle(alignment: AlignmentDirectional.bottomStart),
      alignmentOffset: const Offset(0, 8),
      menuChildren: [
        for (final download in downloads)
          SizedBox(
            width: _menuWidth,
            child: _DownloadRow(
              key: ValueKey(download.id),
              download: download,
              onOpen: () => notifier.open(windowId, download),
              onCancel: () => notifier.cancel(download),
              onShowInFolder: () {
                controller.close();
                notifier.showInFolder(windowId, download);
              },
            ),
          ),
        if (downloads.any((download) => !download.isRunning)) ...[
          const Divider(height: 8),
          MenuItemButton(
            leadingIcon: const ShellIcon(MdiIcons.notificationClearAll),
            onPressed: () => notifier.clear(windowId),
            child: Text(context.l10n.clearAll),
          ),
        ],
      ],
      builder: (context, controller, child) => IconButton(
        visualDensity: VisualDensity.compact,
        color: color,
        tooltip: context.l10n.browserDownloads,
        onPressed: () {
          ref.read(browserEndedDownloadProvider(windowId).notifier).hide();
          controller.isOpen ? controller.close() : controller.open();
        },
        icon: SizedBox.square(
          dimension: 22,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (child, animation) =>
                    ScaleTransition(scale: animation, child: child),
                child: ShellIcon(
                  icon,
                  key: ValueKey(icon),
                  size: tabIconSize,
                  color: iconColor,
                ),
              ),
              if (progress != null)
                Positioned.fill(
                  child: CircularProgressIndicator(
                    value: progress.value,
                    strokeWidth: 2,
                    backgroundColor: theme.colorScheme.onSurface.withValues(
                      alpha: 0.2,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tells, below Browser tile [windowId]'s tab ([child]), that a download just
/// ended ([BrowserEndedDownload]): it opens the file or shows it in its
/// folder, and goes by itself. It takes no keyboard, and leaves the page
/// usable.
class BrowserEndedDownloadNotice extends HookConsumerWidget {
  const BrowserEndedDownloadNotice({
    required this.windowId,
    required this.child,
    super.key,
  });

  final ApplicationTileId windowId;
  final Widget child;

  static const double _width = 360;
  static const double _margin = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final ended = ref.watch(browserEndedDownloadProvider(windowId));
    // What it shows while it goes away.
    final shown = useRef<BrowserDownload?>(null);
    shown.value = ended ?? shown.value;
    final portal = useMemoized(OverlayPortalController.new);
    final animation = useAnimationController(
      duration: const Duration(milliseconds: 200),
    );
    useEffect(() {
      void onStatus(AnimationStatus status) {
        if (status.isDismissed && portal.isShowing) {
          portal.hide();
        }
      }

      animation.addStatusListener(onStatus);
      return () => animation.removeStatusListener(onStatus);
    }, [animation, portal]);
    useEffect(() {
      // After the frame: a portal does not show during a build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        if (ended != null) {
          portal.show();
          animation.forward();
        } else {
          animation.reverse();
        }
      });
      return null;
    }, [ended]);

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: portal,
      overlayChildBuilder: (context, layout) {
        final download = shown.value;
        if (download == null) {
          return const SizedBox.shrink();
        }
        // Below the tab, within the screen.
        final tab = MatrixUtils.transformRect(
          layout.childPaintTransform,
          Offset.zero & layout.childSize,
        );
        final rightmost = layout.overlaySize.width - _width - _margin;
        final ended = ref.read(browserEndedDownloadProvider(windowId).notifier);
        final downloads = ref.read(browserDownloadsProvider.notifier);
        return Stack(
          children: [
            Positioned(
              left: tab.left.clamp(
                _margin,
                rightmost < _margin ? _margin : rightmost,
              ),
              top: tab.bottom + _margin,
              width: _width,
              child: FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: animation.drive(
                    Tween(
                      begin: const Offset(0, -0.2),
                      end: Offset.zero,
                    ).chain(CurveTween(curve: Curves.easeOut)),
                  ),
                  child: MouseRegion(
                    onEnter: (_) => ended.hold(),
                    onExit: (_) => ended.release(),
                    child: Material(
                      elevation: 3,
                      color: theme.colorScheme.surfaceContainer,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: _DownloadRow(
                        download: download,
                        hasJustEnded: true,
                        onOpen: () {
                          ended.hide();
                          downloads.open(windowId, download);
                        },
                        onCancel: () {},
                        onShowInFolder: () {
                          ended.hide();
                          downloads.showInFolder(windowId, download);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
      child: child,
    );
  }
}

/// A download of the list: its name, how far it is, and what may be done
/// with it. A click opens the file once it is there.
class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    required this.download,
    required this.onOpen,
    required this.onCancel,
    required this.onShowInFolder,
    this.hasJustEnded = false,
    super.key,
  });

  final BrowserDownload download;

  /// Whether it says that the file is there, rather than its size.
  final bool hasJustEnded;
  final VoidCallback onOpen;
  final VoidCallback onCancel;
  final VoidCallback onShowInFolder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final isThere =
        download.status == BrowserDownloadStatus.finished &&
        File(download.path).existsSync();
    final received = formatBytes(context, download.received);
    final (icon, detail) = switch (download.status) {
      BrowserDownloadStatus.running => (
        MdiIcons.download,
        download.total > 0
            ? l10n.browserDownloadProgress(
                received,
                formatBytes(context, download.total),
              )
            : received,
      ),
      BrowserDownloadStatus.finished when isThere && hasJustEnded => (
        MdiIcons.checkCircle,
        l10n.browserDownloadFinished,
      ),
      BrowserDownloadStatus.finished when isThere => (
        MdiIcons.fileOutline,
        received,
      ),
      BrowserDownloadStatus.finished => (
        MdiIcons.fileRemoveOutline,
        l10n.browserDownloadMissing,
      ),
      BrowserDownloadStatus.failed || BrowserDownloadStatus.cancelled => (
        MdiIcons.alertCircleOutline,
        l10n.browserDownloadFailed,
      ),
    };
    return MenuItemButton(
      // As wide as the menu, the name cut to fit.
      overflowAxis: Axis.vertical,
      leadingIcon: ShellIcon(
        icon,
        color: download.status == BrowserDownloadStatus.failed
            ? theme.colorScheme.error
            : hasJustEnded
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      trailingIcon: download.isRunning
          ? IconButton(
              visualDensity: VisualDensity.compact,
              color: theme.colorScheme.onSurfaceVariant,
              tooltip: l10n.cancel,
              onPressed: onCancel,
              icon: const ShellIcon(MdiIcons.close, size: 18),
            )
          : isThere
          ? IconButton(
              visualDensity: VisualDensity.compact,
              color: theme.colorScheme.onSurfaceVariant,
              tooltip: l10n.browserShowInFolder,
              onPressed: onShowInFolder,
              icon: const ShellIcon(MdiIcons.folderOutline, size: 18),
            )
          : null,
      closeOnActivate: isThere,
      onPressed: isThere ? onOpen : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              p.basename(download.path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (download.isRunning)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(
                  value: browserDownloadsProgress([download])?.value,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
