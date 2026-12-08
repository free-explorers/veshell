import 'dart:io';
import 'dart:math';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/svg.dart';
import 'package:freedesktop_desktop_entry/freedesktop_desktop_entry.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shell/application/provider/icon_background_image.dart';
import 'package:shell/application/provider/localized_desktop_entries.dart';
import 'package:shell/application/widget/logs_viewer.dart';
import 'package:shell/files_app/model/file_operations.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state_summary.dart';
import 'package:shell/platform/provider/platform_event_recorder.dart';
import 'package:shell/shared/widget/frosted_surface.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/persistent_window.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/persistent_window_state.dart';
import 'package:shell/window/provider/window_art.dart';
import 'package:shell/window/provider/window_preview_image.dart';
import 'package:shell/window/widget/resume_context_summary.dart';
import 'package:shell/window/widget/window_icon.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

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
  final PersistentWindow window;

  /// Launches the application and returns the spawned process, so the
  /// placeholder can follow its exit code and keep its logs on screen when the
  /// launch fails.
  final Future<Process?> Function()? onLaunch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The morph flies the icon and the title itself.
    Widget hideMorphed(Widget child) => part == PlaceholderPart.cardContent
        ? Opacity(opacity: 0, child: child)
        : child;

    final appId = window.properties.appId;
    final entry = ref.watch(localizedDesktopEntryForIdProvider(appId)).value;
    final art = ref
        .watch(
          windowArtProvider(
            appId: appId,
            windowClass: window.properties.windowClass,
            resumeContext: window.resumeContext,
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

    // The saved title can be an arbitrary page or document title, so it must
    // not become the Start action's object: it is long, and browsers can set
    // it to transient text such as "Restore ~". Start names the application;
    // only a saved resume context uses the title as a summary.
    final applicationName = entry?.entries[DesktopEntryKey.name.string];
    // Without a desktop entry there is no application name to show. The tile
    // still remembers the last window title and the command it was launched
    // with, so show those instead of "Unknown".
    final placeholderTitle =
        applicationName ?? window.properties.title ?? context.l10n.unknown;
    final savedExec = window.resumeContext?.displayCommand;
    final startLabel = applicationName == null
        ? context.l10n.clickToStartApplication
        : context.l10n.startWith(applicationName);
    final resumeSummary = window.resumeContext == null
        ? null
        : resumeContextSummary(
            window.resumeContext,
            title: window.properties.title,
            homeDirectory: Platform.environment['HOME'],
            execTemplate:
                window.customExec ??
                entry?.desktopEntry.entries[DesktopEntryKey.exec.string]?.value,
          );
    // A native tile reopens exactly where it was: its own state names it.
    final nativeState = window.nativeState;
    final primaryLabel = switch ((window.resumeContext, resumeSummary)) {
      _ when nativeState != null => context.l10n.resumeWith(
        nativeStateSummary(
          nativeState,
          homeDirectory: Platform.environment['HOME'],
          trash: (
            path: p.join(homeTrashOf(Platform.environment), 'files'),
            label: context.l10n.trash,
          ),
          placesLabel: context.l10n.places,
        ),
      ),
      (null, _) => startLabel,
      (_, null) => context.l10n.resume,
      (_, final summary?) => context.l10n.resumeWith(summary),
    };
    final canLaunch =
        entry != null || window.customExec != null || savedExec != null;

    Future<void> launch() async {
      final process = await onLaunch?.call();
      if (process == null) return;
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
          .read(persistentWindowStateProvider(window.windowId).notifier)
          .retryResume();
    }

    void forgetResumeContext() {
      ref
          .read(persistentWindowStateProvider(window.windowId).notifier)
          .forgetResumeContext();
    }

    // The execution logs replace the launcher while the app is starting and
    // stay on screen after a non-zero exit, so a failed launch can be read.
    final showLaunchLogs =
        window.pid != null &&
        (window.isWaitingForSurface || launchFailed.value);

    return LayoutBuilder(
      builder: (context, constraints) {
        final displayDirection = constraints.maxWidth > constraints.maxHeight
            ? Axis.horizontal
            : Axis.vertical;

        final iconHeight =
            constraints.biggest.shortestSide *
            6 /
            sqrt(constraints.biggest.shortestSide / 1.2);
        final iconWidth =
            constraints.biggest.shortestSide *
            6 /
            sqrt(constraints.biggest.shortestSide / 1.2);

        // The application's artwork replaces its icon when it has one: a
        // cover beside the title keeps the icon's width, a banner above it
        // keeps the icon's height.
        final artwork = displayDirection == Axis.horizontal
            ? art?.portrait
            : art?.landscape;
        final artworkAspectRatio = displayDirection == Axis.horizontal
            ? portraitArtAspectRatio
            : landscapeArtAspectRatio;
        final artworkSize = artwork == null
            ? Size(iconWidth, iconHeight)
            : displayDirection == Axis.horizontal
            ? Size(iconWidth, iconWidth / artworkAspectRatio)
            : Size(iconHeight * artworkAspectRatio, iconHeight);

        final magicSpacing =
            constraints.biggest.longestSide *
            6 /
            sqrt(constraints.biggest.longestSide / 1.2) /
            8;
        Widget buildLaunchContent() => Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  // A native application is always maximized.
                  if (nativeState == null)
                    DisplayModeRow(
                      selectedMode: window.displayMode,
                      onSelectionChanged: (mode) => ref
                          .read(
                            persistentWindowStateProvider(
                              window.windowId,
                            ).notifier,
                          )
                          .setDisplayMode(mode),
                    ),
                  // A native tile has nothing in the menu: no launch to
                  // record, no resume context to forget.
                  if (nativeState == null) ...[
                    const SizedBox(width: 16),
                    // An RTL directionality makes MenuAnchor right-align the
                    // menu with the trigger, so its trailing icon lines up
                    // under the three-dot icon. The menu item is forced back
                    // to LTR so the label stays left-aligned and the icon
                    // stays at the end.
                    Directionality(
                      textDirection: TextDirection.rtl,
                      child: MenuAnchor(
                        controller: moreMenuController,
                        consumeOutsideTap: true,
                        style: const MenuStyle(
                          alignment: AlignmentDirectional.bottomStart,
                        ),
                        alignmentOffset: const Offset(0, 4),
                        menuChildren: [
                          Directionality(
                            textDirection: Directionality.of(context),
                            child: MenuItemButton(
                              trailingIcon: const ShellIcon(MdiIcons.bug),
                              onPressed: () {
                                ref
                                    .read(
                                      platformEventRecorderProvider.notifier,
                                    )
                                    .recordLaunch(window.windowId);
                                moreMenuController.close();
                              },
                              child: Text(moreMenuLabel),
                            ),
                          ),
                          if (window.resumeContext != null ||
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
                          onPressed: () => controller.isOpen
                              ? controller.close()
                              : controller.open(),
                          icon: const ShellIcon(MdiIcons.dotsVertical),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              flex: displayDirection == Axis.horizontal ? 4 : 5,
              child: Padding(
                padding: displayDirection == Axis.horizontal
                    ? EdgeInsets.symmetric(horizontal: magicSpacing)
                    : EdgeInsets.symmetric(vertical: magicSpacing),
                child: Flex(
                  direction: displayDirection,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: magicSpacing,
                  children: [
                    _PlaceholderArtwork(
                      key: iconKey,
                      artwork: artwork,
                      aspectRatio: artworkAspectRatio,
                      size: artworkSize,
                      icon: hideMorphed(
                        WindowIcon(window: window, title: placeholderTitle),
                      ),
                      hide: part == PlaceholderPart.cardContent,
                    ),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: displayDirection == Axis.horizontal
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          hideMorphed(
                            Text(
                              placeholderTitle,
                              key: titleKey,
                              style: Theme.of(context).textTheme.displayMedium,
                              textAlign: TextAlign.center,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (nativeState == null) ...[
                            const SizedBox(height: 16),
                            ExecCommandEditor(
                              maxWidth: displayDirection == Axis.horizontal
                                  ? constraints.maxWidth / 3 - artworkSize.width
                                  : constraints.maxWidth / 4,
                              originalExec:
                                  entry?.entries[DesktopEntryKey.exec.string] ??
                                  entry?.entries[DesktopEntryKey
                                      .tryExec
                                      .string] ??
                                  savedExec ??
                                  context.l10n.unknown,
                              customExec: window.customExec,
                              onChanged: (customExec) => ref
                                  .read(
                                    persistentWindowStateProvider(
                                      window.windowId,
                                    ).notifier,
                                  )
                                  .setCustomExec(customExec),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: window.resumeTimedOut
                  ? _ResumeActions(
                      message: context.l10n.resumeFailed,
                      retryLabel: context.l10n.retry,
                      forgetLabel: context.l10n.forgetSavedContext,
                      onRetry: retry,
                      onForget: forgetResumeContext,
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        primaryLabel,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall!
                            .copyWith(
                              color: isFocused
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context).disabledColor,
                            ),
                      ),
                    ),
            ),
          ],
        );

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
                child: _PlaceholderBackground(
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
                  onTap: canLaunch && !showLaunchLogs ? launch : null,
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
                      onTap: canLaunch && !showLaunchLogs ? launch : null,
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
                            ? Stack(
                                children: [
                                  Positioned.fill(
                                    child: LogsViewer(pid: window.pid!),
                                  ),
                                  if (launchFailed.value)
                                    Positioned(
                                      top: 8,
                                      right: 8,
                                      child: IconButton(
                                        tooltip: context.l10n.closeLogs,
                                        onPressed: () =>
                                            launchFailed.value = false,
                                        icon: const ShellIcon(MdiIcons.close),
                                      ),
                                    ),
                                  if (launchFailed.value)
                                    Positioned(
                                      left: 8,
                                      right: 8,
                                      bottom: 8,
                                      child: _ResumeActions(
                                        message: context.l10n.resumeFailed,
                                        retryLabel: context.l10n.retry,
                                        forgetLabel:
                                            context.l10n.forgetSavedContext,
                                        onRetry: retry,
                                        onForget: forgetResumeContext,
                                      ),
                                    ),
                                ],
                              )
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

class ExecCommandEditor extends HookWidget {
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
  Widget build(BuildContext context) {
    final isEditable = useState(false);
    final textController = useTextEditingController(
      text: customExec ?? originalExec,
    );

    useEffect(() {
      textController.text = customExec ?? originalExec;
      return null;
    }, [customExec, originalExec]);

    final focusNode = useFocusNode(skipTraversal: true);
    final submittedCb = useCallback(() {
      isEditable.value = false;
      focusNode.unfocus();
      onChanged?.call(
        textController.text == originalExec ? null : textController.text,
      );
    });
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          clipBehavior: Clip.antiAlias,
          color: Colors.white.withAlpha(12),
          borderRadius: const BorderRadius.all(Radius.circular(48)),
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            onTap: () {
              if (isEditable.value) return;
              isEditable.value = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                focusNode.requestFocus();
                textController.selection = TextSelection.fromPosition(
                  TextPosition(offset: textController.text.length),
                );
              });
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: IntrinsicWidth(
                    child: TextField(
                      onSubmitted: (value) => submittedCb(),
                      // A click elsewhere (on Resume, typically) keeps the
                      // edit: otherwise the field would still show the edited
                      // command while the tile resumes with the old one.
                      onTapOutside: (_) {
                        if (isEditable.value) submittedCb();
                      },
                      enabled: isEditable.value,
                      decoration: InputDecoration(
                        prefixIcon: const ShellIcon(MdiIcons.chevronRight),
                        border: const OutlineInputBorder(
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: EdgeInsets.zero,
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 32,
                        ),
                        suffixIcon: isEditable.value
                            ? null
                            : const ShellIcon(MdiIcons.pencil, size: 20),
                      ),
                      controller: textController,
                      focusNode: focusNode,
                    ),
                  ),
                ),
                if (isEditable.value) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    onPressed: submittedCb,
                    icon: const ShellIcon(MdiIcons.check),
                  ),
                  const SizedBox(width: 4),
                ],
              ],
            ),
          ),
        ),
        if (customExec != null)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: IconButton(
              onPressed: () {
                onChanged?.call(null);
              },
              icon: const ShellIcon(MdiIcons.restore),
            ),
          ),
      ],
    );
  }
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
            final icon = switch (mode) {
              DisplayMode.maximized => const ShellIcon(MdiIcons.windowMaximize),
              DisplayMode.fullscreen => const ShellIcon(MdiIcons.fullscreen),
              DisplayMode.game => const ShellIcon(MdiIcons.controller),
              DisplayMode.floating => SvgPicture.asset(
                'assets/float-symbolic.svg',
                width: 24,
                height: 24,
                renderingStrategy: RenderingStrategy.raster,
              ),
            };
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
                          child: Text(switch (mode) {
                            DisplayMode.maximized => context.l10n.maximized,
                            DisplayMode.game => context.l10n.game,
                            DisplayMode.fullscreen => context.l10n.fullscreen,
                            DisplayMode.floating => context.l10n.floating,
                          }, style: Theme.of(context).textTheme.bodyMedium),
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
    required this.onRetry,
    required this.onForget,
  });

  final String message;
  final String retryLabel;
  final String forgetLabel;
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
                icon: const ShellIcon(MdiIcons.eraser),
                label: Text(forgetLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The application's artwork in place of its icon, when it has one, at
/// [size], clamped to the room the card leaves; its [icon] otherwise.
class _PlaceholderArtwork extends StatelessWidget {
  const _PlaceholderArtwork({
    required this.artwork,
    required this.aspectRatio,
    required this.size,
    required this.icon,
    required this.hide,
    super.key,
  });

  final File? artwork;
  final double aspectRatio;
  final Size size;

  /// Shown without artwork, or when it fails to load.
  final Widget icon;

  /// Whether the opening morph paints the icon itself (see `hideMorphed`).
  final bool hide;

  @override
  Widget build(BuildContext context) {
    final image = artwork;
    if (image == null) {
      return SizedBox.fromSize(size: size, child: icon);
    }
    // The box is clamped to the card's room; the artwork keeps its ratio
    // inside it.
    return SizedBox.fromSize(
      size: size,
      child: Center(
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: Opacity(
            opacity: hide ? 0 : 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(size.shortestSide * 0.06),
              child: Image.file(
                image,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => icon,
              ),
            ),
          ),
        ),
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
class _PlaceholderBackground extends ConsumerWidget {
  const _PlaceholderBackground({
    required this.iconPath,
    required this.windowId,
    this.backdrop,
  });

  final String? iconPath;

  /// See [WindowArt.backdrop].
  final File? backdrop;
  final PersistentWindowId windowId;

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
