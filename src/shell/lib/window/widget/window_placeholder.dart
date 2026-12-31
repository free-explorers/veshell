import 'dart:async';
import 'dart:io';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/icon_background_image.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/logs_viewer.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/platform/provider/platform_event_recorder.dart';
import 'package:shell/shared/widget/frosted_surface.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/window/provider/window_art.dart';
import 'package:shell/window/provider/window_preview_image.dart';
import 'package:shell/window/widget/display_mode_menu.dart';
import 'package:shell/window/widget/placeholder_card_content.dart';
import 'package:shell/window/widget/window_icon.dart';

/// Fraction of the tile's width and height between each side of the tile and
/// the placeholder's centered card.
///
/// The window opening animation starts from this card, so it must match the
/// card's actual rect.
const placeholderCardInset = 0.2;

/// A layer of a [WindowPlaceholder], for the launcher's opening morph, which
/// animates the card's surface, icon and title itself.
enum PlaceholderPart {
  /// The backdrop: the blurred icon wash and its scrim, without the card.
  background,

  /// The card's content at its place, without the card's surface; the icon
  /// and the title keep their room but are not painted.
  cardContent,
}

/// The opacity of an unfocused placeholder's card.
const placeholderUnfocusedCardOpacity = 0.8;

/// The alpha of the placeholder card's surface color.
const placeholderCardAlpha = 150;

class WindowPlaceholder extends HookConsumerWidget {
  const WindowPlaceholder({
    required this.isSelected,
    required this.window,
    this.focusNode,
    this.onLaunch,
    this.iconKey,
    this.part,
    this.cardKey,
    this.titleKey,
    this.displayFocused,
    super.key,
  });
  final FocusNode? focusNode;

  /// Put on the application icon, so the launcher's opening morph can find
  /// where the icon sits and fly the launched item's icon onto it.
  final Key? iconKey;

  /// Paints only this layer; `null` paints the whole placeholder.
  final PlaceholderPart? part;

  /// Put on the card and the title, for the opening morph (see [iconKey]).
  final Key? cardKey;
  final Key? titleKey;

  /// Draws the focused (or unfocused) look regardless of [focusNode], for the
  /// opening morph, which draws the tile as it will look once focused.
  final bool? displayFocused;
  final bool isSelected;
  final ApplicationTile window;

  /// Launches the application and returns the spawned process, so the
  /// placeholder can follow its exit code and keep its logs on screen when the
  /// launch fails.
  final Future<Process?> Function()? onLaunch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appId = window.properties.appId;
    // What a client keeps of its launch; a native application has none.
    final client = window.client;
    final entry = ref.watch(localizedDesktopEntryForIdProvider(appId)).value;
    final art = ref
        .watch(
          windowArtProvider(
            appId: appId,
            windowClass: window.properties.windowClass,
            resumeContext: client?.resumeContext,
          ),
        )
        .value;
    final iconPath = art?.iconPath;

    useListenable(focusNode ?? Listenable.merge([]));
    final isFocused = displayFocused ?? focusNode?.hasFocus ?? false;
    final backgroundFocusNode = useFocusNode(debugLabel: 'background InkWell');
    final moreMenuController = useMemoized(MenuController.new);
    final moreMenuLabel = context.l10n.launchAndRecord;

    // The process of the launch this placeholder started, and whether it
    // exited with a non-zero code. Kept locally: the failure only affects the
    // placeholder's own display and does not belong in the persisted model.
    final launchedProcess = useRef<Process?>(null);
    final launchFailed = useState(false);

    final applicationName = entry?.entries[DesktopEntryKey.name.string];
    // Without a desktop entry there is no application name to show. The tile
    // still remembers the last window title and the command it was launched
    // with, so show those instead of "Unknown".
    final placeholderTitle =
        applicationName ?? window.properties.title ?? context.l10n.unknown;
    final savedExec = client?.resumeContext?.displayCommand;
    // A native tile reopens exactly where it was: its application fills the
    // card's slots from its state.
    final nativeState = window.native?.state;
    final nativeSlots = nativeState == null
        ? null
        : nativeApplicationOf(nativeState).placeholder(
            context,
            ref,
            window.windowId,
            nativeState,
            tileIcon: WindowIcon(window: window),
          );
    final canLaunch =
        entry != null || client?.customExec != null || savedExec != null;

    // Read now: a launch outlives this widget when its tile goes meanwhile.
    final startingTiles = ref.read(startingTilesProvider.notifier);

    Future<void> launch() async {
      final process = await onLaunch?.call();
      if (process == null) {
        startingTiles.done(window.windowId);
        return;
      }
      launchedProcess.value = process;
      launchFailed.value = false;
      final exitCode = await process.exitCode;
      // Ignore a stale process: another launch may have replaced it, and the
      // widget may have been disposed while the process was running.
      if (!context.mounted || !identical(launchedProcess.value, process)) {
        return;
      }
      launchFailed.value = exitCode != 0;
    }

    Future<void> retry() async {
      launchFailed.value = false;
      await ref
          .read(applicationTileStateProvider(window.windowId).notifier)
          .retryResume();
    }

    void forgetResumeContext() {
      startingTiles.done(window.windowId);
      ref
          .read(applicationTileStateProvider(window.windowId).notifier)
          .forgetResumeContext();
    }

    // The execution logs replace the launcher while the app is starting and
    // stay on screen after a non-zero exit, so a failed launch can be read.
    final showLaunchLogs =
        client?.pid != null &&
        (client?.isWaitingForSurface == true || launchFailed.value);

    // A tile the tiled launcher started (`StartingTiles`): it requests the
    // launch as it creates the tile, and the tile shows it starting full tile
    // from its first frame, before the launch has a process, until its window
    // comes, the user dismisses a failure, or the wait times out (the card
    // then offers Retry). A Start or Resume from the card keeps the card.
    final launchingOnOpen = ref.watch(
      startingTilesProvider.select(
        (starting) => starting.containsKey(window.windowId),
      ),
    );
    useEffect(() {
      // Only the tile's own placeholder launches, not the morph's layers.
      if (!launchingOnOpen || onLaunch == null) {
        return null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && startingTiles.claim(window.windowId)) {
          unawaited(launch());
        }
      });
      return null;
    }, [launchingOnOpen]);
    // Still starting while the window cross-fades in over this placeholder
    // (`StartingTiles` lets go once it has): the switcher keeps this
    // placeholder as it was built, with the launch's process.
    final starting =
        nativeState == null &&
        launchingOnOpen &&
        client?.resumeTimedOut != true;

    return LayoutBuilder(
      builder: (context, constraints) {
        final notifier = ref.read(
          applicationTileStateProvider(window.windowId).notifier,
        );

        // An RTL directionality makes MenuAnchor right-align the menu with
        // the trigger, so its trailing icon lines up under the three-dot
        // icon. The menu item is forced back to LTR so the label stays
        // left-aligned and the icon stays at the end.
        Widget buildMoreMenu() => Directionality(
          textDirection: TextDirection.rtl,
          child: MenuAnchor(
            controller: moreMenuController,
            consumeOutsideTap: true,
            style: const MenuStyle(alignment: AlignmentDirectional.bottomStart),
            alignmentOffset: const Offset(0, 4),
            menuChildren: [
              Directionality(
                textDirection: Directionality.of(context),
                child: MenuItemButton(
                  trailingIcon: const ShellIcon(MdiIcons.bug),
                  onPressed: () {
                    ref
                        .read(platformEventRecorderProvider.notifier)
                        .recordLaunch(window.windowId);
                    moreMenuController.close();
                  },
                  child: Text(moreMenuLabel),
                ),
              ),
              if (client?.resumeContext != null ||
                  window.properties.title != null)
                Directionality(
                  textDirection: Directionality.of(context),
                  child: MenuItemButton(
                    trailingIcon: const ShellIcon(MdiIcons.eraser),
                    onPressed: () {
                      forgetResumeContext();
                      moreMenuController.close();
                    },
                    child: Text(context.l10n.forgetSavedContext),
                  ),
                ),
            ],
            builder: (context, controller, child) => IconButton(
              tooltip: context.l10n.more,
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
              icon: const ShellIcon(MdiIcons.dotsVertical),
            ),
          ),
        );

        // The tile's own actions: its display modes and its menu; a native
        // application's own.
        List<Widget> buildActions() =>
            nativeSlots?.actions ??
            [
              DisplayModeRow(
                selectedMode: window.displayMode,
                onSelectionChanged: notifier.setDisplayMode,
              ),
              buildMoreMenu(),
            ];

        // What the tile opens on: the command it runs; what a native
        // application opens on.
        Widget buildInput(double maxWidth) =>
            nativeSlots?.input(maxWidth) ??
            ExecCommandEditor(
              maxWidth: maxWidth,
              originalExec:
                  entry?.entries[DesktopEntryKey.exec.string] ??
                  entry?.entries[DesktopEntryKey.tryExec.string] ??
                  savedExec ??
                  context.l10n.unknown,
              customExec: client?.customExec,
              onChanged: notifier.setCustomExec,
            );

        // When a resume fails or hangs: retry it, or forget it.
        Widget resumeActions() => _ResumeActions(
          message: context.l10n.resumeFailed,
          retryLabel: context.l10n.retry,
          forgetLabel: window.persistent
              ? context.l10n.forgetSavedContext
              : context.l10n.close,
          forgetIcon: window.persistent ? MdiIcons.eraser : MdiIcons.close,
          onRetry: retry,
          // A tile that is not persistent has nothing to go back to.
          onForget: window.persistent
              ? forgetResumeContext
              : notifier.dismissFailedLaunch,
        );

        // Every placeholder's card holds the same: the tile's actions, its
        // icon and title with what it opens on, and what a click does.
        Widget buildLaunchContent() => PlaceholderCardContent(
          iconKey: iconKey,
          titleKey: titleKey,
          hidesMorphed: part == PlaceholderPart.cardContent,
          portraitArtwork: art?.portrait,
          landscapeArtwork: art?.landscape,
          icon:
              nativeSlots?.icon ??
              WindowIcon(window: window, title: placeholderTitle),
          title: nativeSlots?.title ?? placeholderTitle,
          actions: buildActions(),
          input: buildInput,
          callToAction: client?.resumeTimedOut == true
              ? resumeActions()
              : PlaceholderCallToAction(
                  label: context.l10n.clickToStart,
                  isFocused: isFocused,
                ),
        );

        // What a launch prints, until its window replaces it (or after it
        // failed): full tile for a tile the launcher started, as an ephemeral
        // window shows it, else in the card. A progress indicator before the
        // process is there.
        Widget buildStartingContent() => Stack(
          children: [
            if (client?.pid case final pid?)
              Positioned.fill(child: LogsViewer(pid: pid))
            else
              const Center(
                child: SizedBox.square(
                  dimension: 32,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
              ),
            if (launchFailed.value)
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  tooltip: context.l10n.closeLogs,
                  onPressed: () {
                    launchFailed.value = false;
                    notifier.dismissFailedLaunch();
                  },
                  icon: const ShellIcon(MdiIcons.close),
                ),
              ),
            if (launchFailed.value)
              Positioned(left: 8, right: 8, bottom: 8, child: resumeActions()),
          ],
        );

        if (starting) {
          // Only the launcher's flying morph draws the placeholder in parts,
          // and a full tile's morph draws it whole.
          return part == PlaceholderPart.background
              ? const SizedBox.shrink()
              : ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: Focus(
                      focusNode: focusNode,
                      autofocus: true,
                      child: buildStartingContent(),
                    ),
                  ),
                );
        }

        final showBackground = part != PlaceholderPart.cardContent;
        final showCard = part != PlaceholderPart.background;
        return Stack(
          children: [
            if (showBackground) ...[
              // Dark base for a placeholder without an icon wash. A matched
              // desktop entry paints its blurred icon over this layer, hiding
              // it; an unknown app keeps the dark background instead of
              // showing the workspace through the translucent scrim.
              Positioned.fill(
                child: ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                ),
              ),
              Positioned.fill(
                child: PlaceholderBackground(
                  iconPath: iconPath,
                  backdrop: art?.backdrop,
                  windowId: window.windowId,
                ),
              ),
              Positioned.fill(
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  focusNode: backgroundFocusNode,
                  canRequestFocus: false,
                  onTap: canLaunch && !showLaunchLogs && !launchingOnOpen
                      ? launch
                      : null,
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surface.withAlpha(150),
                  ),
                ),
              ),
            ],
            if (showCard)
              Positioned.fill(
                key: cardKey,
                left: constraints.biggest.width * placeholderCardInset,
                right: constraints.biggest.width * placeholderCardInset,
                top: constraints.biggest.height * placeholderCardInset,
                bottom: constraints.biggest.height * placeholderCardInset,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: isFocused ? 1 : placeholderUnfocusedCardOpacity,
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    // The morph paints the card's surface itself.
                    color: part == PlaceholderPart.cardContent
                        ? Colors.transparent
                        : Theme.of(
                            context,
                          ).colorScheme.surface.withAlpha(placeholderCardAlpha),
                    child: InkWell(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      canRequestFocus: false,
                      onTap: canLaunch && !showLaunchLogs && !launchingOnOpen
                          ? launch
                          : null,
                      splashColor: Theme.of(
                        context,
                      ).colorScheme.primary.withAlpha(32),
                      focusColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerLow.withAlpha(125),
                      child: Focus(
                        focusNode: focusNode,
                        autofocus: true,
                        child: showLaunchLogs
                            ? buildStartingContent()
                            : buildLaunchContent(),
                      ),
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

/// The command a tile runs, as its card's input: the desktop entry's
/// [originalExec] until the user edits it ([customExec]), which ↺ undoes.
class ExecCommandEditor extends StatelessWidget {
  const ExecCommandEditor({
    required this.maxWidth,
    required this.originalExec,
    this.onChanged,
    this.customExec,
    super.key,
  });

  final double maxWidth;
  final String originalExec;
  final String? customExec;

  final void Function(String?)? onChanged;

  @override
  Widget build(BuildContext context) => PlaceholderInput(
    text: customExec ?? originalExec,
    icon: MdiIcons.chevronRight,
    maxWidth: maxWidth,
    onSubmitted: (text) {
      onChanged?.call(text == originalExec ? null : text);
      return true;
    },
    trailing: [
      if (customExec != null)
        IconButton(
          onPressed: () => onChanged?.call(null),
          icon: const ShellIcon(MdiIcons.restore),
        ),
    ],
  );
}

class DisplayModeRow extends StatelessWidget {
  const DisplayModeRow({
    required this.selectedMode,
    this.onSelectionChanged,
    super.key,
  });

  final DisplayMode selectedMode;
  final void Function(DisplayMode)? onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: DisplayMode.values
          .map((mode) {
            final selected = mode == selectedMode;
            final icon = displayModeIcon(mode);
            return [
              Material(
                clipBehavior: Clip.antiAlias,
                borderRadius: const BorderRadius.all(Radius.circular(24)),
                color: selected
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  onTap: selected ? null : () => onSelectionChanged?.call(mode),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(padding: const EdgeInsets.all(8), child: icon),
                      if (selected)
                        Padding(
                          padding: const EdgeInsets.only(right: 16),
                          child: Text(
                            displayModeLabel(context, mode),
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (mode !=
                  DisplayMode
                      .values
                      .last) // To avoid adding SizedBox at the end
                const SizedBox(width: 8), // Adjust the width as needed
            ];
          })
          .expand((widget) => widget)
          .toList(),
    );
  }
}

/// Retry / forget controls shown when a resume fails or hangs.
class _ResumeActions extends StatelessWidget {
  const _ResumeActions({
    required this.message,
    required this.retryLabel,
    required this.forgetLabel,
    required this.forgetIcon,
    required this.onRetry,
    required this.onForget,
  });

  final String message;
  final String retryLabel;
  final String forgetLabel;
  final IconData forgetIcon;
  final Future<void> Function() onRetry;
  final void Function() onForget;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            style: Theme.of(context).textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: onRetry,
                icon: const ShellIcon(MdiIcons.refresh),
                label: Text(retryLabel),
              ),
              TextButton.icon(
                onPressed: onForget,
                icon: ShellIcon(forgetIcon),
                label: Text(forgetLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The ambient wash behind a placeholder: the last window frame when the
/// compositor persisted one (already blurred for privacy), otherwise the
/// application's own blurred backdrop (see [WindowArt]), otherwise the blurred
/// application icon.
///
/// The icon is baked once into a small image rather than blurred live: a live
/// sigma-300 `ImageFiltered` expands its paint bounds by roughly 900 logical
/// pixels on every side, so each desktop re-rasterisation, which the overview
/// forces, allocated a huge offscreen surface and blurred it every frame.
class PlaceholderBackground extends ConsumerWidget {
  const PlaceholderBackground({
    required this.iconPath,
    required this.windowId,
    this.backdrop,
    super.key,
  });

  final String? iconPath;

  /// See [WindowArt.backdrop].
  final File? backdrop;
  final ApplicationTileId windowId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref
        .watch(windowPreviewImageProvider(windowId))
        .when(
          data: (preview) => preview,
          // Keep painting nothing while the provider rebuilds. Its previous
          // image is disposed before the replacement is ready, and RawImage
          // would try to clone that disposed handle and throw.
          loading: () => null,
          error: (_, _) => null,
          skipLoadingOnRefresh: false,
        );
    if (preview != null) {
      final layout = preview.layout;
      Widget image;
      if (layout == null || layout.fullBleed) {
        // A maximized/fullscreen window filled its tile: the preview fills
        // whatever tile the placeholder now occupies.
        image = RawImage(
          image: preview.image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.high,
        );
      } else {
        // A fixed-size window kept its own size, centred in the tile: draw
        // the preview where it was instead of stretching it over the tile.
        image = FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox.fromSize(
            size: layout.size,
            child: RawImage(
              image: preview.image,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.high,
            ),
          ),
        );
      }
      // The same glass as the dialog backdrop and the overview. The stored
      // frame already carries the frost's blur (the compositor applies the
      // same sigma when it writes the file), so only the vibrancy, wash and
      // grain are added here — a second blur would smear it further.
      return FrostedSurface(
        saturation: 1 + 0.20,
        tint: frostedGlassTint(
          Theme.of(context).colorScheme,
        ).withAlpha(frostedWashAlpha),
        tintOverContent: true,
        frame: false,
        highlight: false,
        noise: true,
        // The stored file is already blurred; the grain still belongs to the
        // glass.
        preBlurred: true,
        child: image,
      );
    }
    final image = backdrop;
    if (image != null) {
      // Already blurred; cropped to the tile.
      return Image.file(
        image,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        // A backdrop removed since it was found falls back to the dark base.
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    final path = iconPath;
    // An icon the shell draws (a native application's own) has no picture
    // to blur: a wash of the theme's colors stands for it.
    if (nativeAppIconAsset(path) != null) {
      final colors = Theme.of(context).colorScheme;
      return ColoredBox(
        color: Color.lerp(colors.surface, colors.primaryContainer, 0.6)!,
      );
    }
    final icon = path == null
        ? null
        : ref
              .watch(iconBackgroundImageProvider(path))
              .when(
                data: (image) => image,
                loading: () => null,
                error: (_, _) => null,
                skipLoadingOnRefresh: false,
              );
    if (icon == null) {
      return const SizedBox.shrink();
    }
    return RawImage(
      image: icon,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.high,
    );
  }
}
