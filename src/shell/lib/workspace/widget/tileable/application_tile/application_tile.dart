import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/application/provider/logs_for_pid.dart';
import 'package:shell/capture/provider/recording_workspaces.dart';
import 'package:shell/capture/provider/screen_cast_indicator.dart';
import 'package:shell/file_chooser/provider/file_chooser_for_window.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/model/meta_window.serializable.dart';
import 'package:shell/meta_window/provider/meta_window_state.dart';
import 'package:shell/meta_window/widget/tile_popup_host.dart';
import 'package:shell/native_app/model/native_preview.dart';
import 'package:shell/native_app/native_application.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/platform/model/request/release_texture/release_texture.serializable.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/screen/util/keyboard_hold.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/shared/widget/ellipsized_text.dart';
import 'package:shell/shared/widget/panel_tab.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/shortcut_manager/model/system_intents.dart';
import 'package:shell/tile_grab/widget/tile_grab_region.dart';
import 'package:shell/vault/provider/vault_accounts.dart';
import 'package:shell/vault/widget/vault_window_logins.dart';
import 'package:shell/wayland/provider/wl_surface_state.dart';
import 'package:shell/window/model/application_tile.serializable.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/model/window_preview_path.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/provider/dialog_set_for_window.dart';
import 'package:shell/window/provider/dialog_window_state.dart';
import 'package:shell/window/provider/immersive_windows.dart';
import 'package:shell/window/provider/selected_dialog_for_window.dart';
import 'package:shell/window/provider/starting_tiles.dart';
import 'package:shell/window/provider/window_close_requests.dart';
import 'package:shell/window/provider/window_preview_image.dart';
import 'package:shell/window/widget/display_mode_menu.dart';
import 'package:shell/window/widget/floating_window_area.dart';
import 'package:shell/window/widget/tile_content.dart';
import 'package:shell/window/widget/visible_popup_meta_windows.dart';
import 'package:shell/window/widget/window.dart';
import 'package:shell/window/widget/window_dialog_area.dart';
import 'package:shell/window/widget/window_icon.dart';
import 'package:shell/window/widget/window_open_transition.dart';
import 'package:shell/window/widget/window_placeholder.dart';
import 'package:shell/workspace/provider/launch_morphs.dart';
import 'package:shell/workspace/provider/workspace_state.dart';
import 'package:shell/workspace/widget/current_workspace_id.dart';
import 'package:shell/workspace/widget/tileable/application_tile/tab_label.dart';
import 'package:shell/workspace/widget/tileable/tileable.dart';
import 'package:shell/workspace/widget/workspace_focusable.dart';

/// Tileable Window that persist when closed
class ApplicationTileable extends Tileable {
  /// Const constructor
  const ApplicationTileable({
    required this.windowId,
    required super.isSelected,
    super.onGrabFocus,
    super.key,
  });

  /// The id of the wayland surface
  final ApplicationTileId windowId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = ref.watch(applicationTileStateProvider(windowId));

    final persistentFocusNode = useFocusScopeNode(
      debugLabel: 'PersistentFocusNode ${window.properties.title}',
    );

    final primaryFocusNode = useFocusNode(
      debugLabel: 'PrimaryFocusNode ${window.properties.title}',
    );

    // Floating windows have their own focus target: sharing `primaryFocusNode`
    // with the placeholder/WindowWidget would attach the same node twice.
    final floatingFocusNode = useFocusNode(
      debugLabel: 'FloatingFocusNode ${window.properties.title}',
    );

    // The native application shown over the tile, if any, has one too.
    final hostedFocusNode = useFocusNode(
      debugLabel: 'HostedFocusNode ${window.properties.title}',
    );
    final shownHosted = switch (window.displayMode) {
      DisplayMode.game || DisplayMode.floating => null,
      DisplayMode.maximized ||
      DisplayMode.fullscreen => ref.watch(shownHostedTileProvider(windowId)),
    };
    final contentFocusNode = shownHosted == null
        ? primaryFocusNode
        : hostedFocusNode;

    // Whether this tile's workspace may hold the keyboard: when it turns true
    // again (its monitor or screen got the keyboard back), the selected tile
    // re-takes it.
    final workspaceCanFocus = WorkspaceFocusable.of(context);

    // Hands the keyboard to the selected tile: to the node inside it that last
    // had focus (a dialog, the window), or to the tile itself.
    void focusTile() {
      if (window.displayMode == DisplayMode.game) {
        // The gaming overlay never builds the tile's `primaryFocusNode`, so
        // that node goes defunct when the mode switches to `game` and Flutter
        // keeps it as the primary focus. Global hotkeys then cannot resolve
        // their action context: their intents fall through and the keys are
        // forwarded to the client (the paused game grabs the keyboard). Park
        // focus on the tile's own scope, without descending into the detached
        // child (`requestFocus` would reparent and refocus it), so navigation
        // keeps working while the game tile is shown.
        persistentFocusNode.requestScopeFocus();
        return;
      }

      final focusedChild = persistentFocusNode.focusedChild;
      if (shownHosted != null &&
          (focusedChild == null || focusedChild == primaryFocusNode)) {
        hostedFocusNode.requestFocus();
      } else if (focusedChild != null) {
        focusedChild.requestFocus();
      } else {
        persistentFocusNode.requestFocus();
      }
    }

    useEffect(() {
      persistentFocusNode
        ..canRequestFocus = isSelected
        ..descendantsAreFocusable = isSelected;

      if (isSelected && workspaceCanFocus) {
        focusTile();
      }
      return null;
    }, [isSelected, workspaceCanFocus, window.displayMode]);

    // What opens over the tile takes the keyboard, and gives it back as it
    // goes.
    final lastHosted = useRef<ApplicationTileId?>(null);
    useEffect(() {
      if (shownHosted == lastHosted.value) {
        return null;
      }
      lastHosted.value = shownHosted;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && isSelected && workspaceCanFocus) {
          contentFocusNode.requestFocus();
        }
      });
      return null;
    }, [shownHosted]);

    final nativeState = window.native?.state;
    final app = nativeState == null ? null : nativeApplicationOf(nativeState);
    // A native application hears of its tile being left.
    useEffect(() {
      if (!isSelected && app != null) {
        Future.microtask(() {
          if (context.mounted) {
            app.onDeselected(ref, windowId);
          }
        });
      }
      return null;
    }, [isSelected]);

    final metaWindowId = window.metaWindowId;
    // A maximized client can resize after it is first shown (the initial
    // window size commits first). Watching its content size rebuilds the tile,
    // so the size recorded for the preview's layout is the last one.
    if (metaWindowId != null) {
      ref.watch(
        metaWindowStateProvider(
          metaWindowId,
        ).select((metaWindow) => metaWindow.geometry?.size),
      );
    }

    // With a dialog open, the tile's focus node drives the selected dialog
    // rather than the window behind it; game mode ignores dialogs entirely.
    final selectedDialogMetaWindow = window.displayMode == DisplayMode.game
        ? null
        : ref.watch(selectedDialogMetaWindowForWindowProvider(windowId));
    final selectedDialogEntry = ref.watch(
      selectedDialogForWindowProvider(windowId),
    );
    final chooserVisible =
        ref.watch(fileChooserForWindowProvider(windowId)) != null;
    // The shell's file chooser takes the keyboard while it is shown; once it
    // closes, hand the keyboard back to the selected tile's window.
    ref.listen(fileChooserForWindowProvider(windowId), (previous, next) {
      if (previous == null || next != null || !isSelected) {
        return;
      }
      if (window.displayMode == DisplayMode.floating) {
        floatingFocusNode.requestFocus();
      } else if (window.displayMode != DisplayMode.game) {
        contentFocusNode.requestFocus();
      }
    });

    final placeholder = WindowPlaceholder(
      isSelected: isSelected,
      focusNode: primaryFocusNode,
      window: window,
      onLaunch: () {
        primaryFocusNode.requestFocus();
        return ref
            .read(applicationTileStateProvider(windowId).notifier)
            .launchSelf();
      },
    );

    // Closing plays the opening backwards over the placeholder: the window
    // wraps back into its card. The surface is gone by then, so a frame is
    // captured as the shell asks it to close; a window closing on its own
    // wraps up without one. A floating tile has no card to wrap into.
    final frameKey = useMemoized(GlobalKey.new);
    final nativeOpen = app != null && (window.native?.isOpen ?? false);
    // A native tile closes like a window: while it is open it stands for one
    // to the closing, under an id no Wayland window can have, and wraps up
    // from the frame the shell captures as the close is requested.
    final closingWindowId =
        metaWindowId ?? (nativeOpen ? nativeClosingWindowId(windowId) : null);
    // Its last frame is stored the way the compositor stores a Wayland
    // window's: captured before the application is torn down, frosted beyond
    // reading, then shown by the placeholder.
    // A native application shown in a window of its own (a Web page) has
    // its preview stored by the compositor, as any window. One whose state
    // keeps none (a private page) has none stored.
    ref.listen(windowCloseRequestsProvider(windowId), (previous, next) {
      if (!nativeOpen ||
          metaWindowId != null ||
          next <= (previous ?? 0) ||
          !ref
              .read(applicationTileStateProvider(windowId).notifier)
              .keepsPreview) {
        return;
      }
      _storeNativePreview(
        ProviderScope.containerOf(context, listen: false),
        windowId,
        frameKey,
      );
    });
    final closing = useWindowClosing(
      ref: ref,
      windowId: windowId,
      metaWindowId: closingWindowId,
      closeRequests: ref.watch(windowCloseRequestsProvider(windowId)),
      frameKey: frameKey,
      // The window's own texture: the compositor keeps it past a close the
      // shell asked for, and `toImageSync` does not draw it.
      windowTextureId: () => _windowTextureId(ref, metaWindowId),
      onWindowClosed: (size, fullBleed) => unawaited(
        _recordPreviewLayout(
          ProviderScope.containerOf(context, listen: false),
          windowId,
          size,
          fullBleed,
        ),
      ),
      releaseTexture: (textureId) => ref
          .read(platformManagerProvider.notifier)
          .request(
            ReleaseTextureRequest(
              message: ReleaseTextureMessage(textureId: textureId),
            ),
          ),
      enabled:
          window.displayMode != DisplayMode.floating &&
          !MediaQuery.disableAnimationsOf(context),
    );

    final windowWidget = metaWindowId == null
        ? null
        : WindowWidget(
            metaWindowId: metaWindowId,
            focusNode: primaryFocusNode,
            displayMode: window.displayMode,
            activationTarget: selectedDialogMetaWindow,
            immersiveFullscreen: true,
          );

    final tile = NativeTile(
      windowId: windowId,
      focusNode: primaryFocusNode,
      isSelected: isSelected,
      isOpen: nativeOpen,
      hasWindow: metaWindowId != null,
    );

    final launchMorph = ref.watch(
      launchMorphsProvider.select((morphs) => morphs[windowId]),
    );

    // The placeholder's card opens onto the window behind it and expands to
    // uncover it. Both directions share one duration so the outgoing
    // placeholder stays painted around the opening until it covers the tile.
    // Only the tile's own launch plays the opening: a window that replaces
    // another one shows at once.
    // A tile the launcher started shows its launch full tile, as an ephemeral
    // window does, which fades out over its window. Remembered from before
    // the window came: the tile stops starting once the window has shown.
    final startingNow = ref.watch(
      startingTilesProvider.select(
        (starting) => starting.containsKey(windowId),
      ),
    );
    // So does a native application's content that hands over to its window.
    // A native application that waits for a window of its own keeps what
    // the tile showed meanwhile: its content, or its placeholder, while the
    // content is built unseen to open the window.
    final tileContent = useTileContent(
      hasWindow: windowWidget != null,
      nativeOpen: nativeOpen,
      waitsForWindow:
          nativeOpen && app.waitsForWindow(ref, windowId, nativeState!),
      starting: startingNow,
    );
    final crossFades = tileContent.crossFades;
    final shown = switch (tileContent.shows) {
      TileShows.window =>
        app == null
            ? windowWidget!
            : app.wrapWindow(tile, nativeState!, windowWidget!),
      TileShows.application => app!.buildContent(tile, nativeState!),
      TileShows.placeholder => placeholder,
    };
    final switcher = AnimatedSwitcher(
      key: useWindowSwitcherKey(
        hasWindow: tileContent.showsApplication,
        // A native application opens at once, without waiting for a
        // surface: its tile only ever opens through its own launch. One
        // waiting for its window opens once the window comes.
        launching: switch (window.source) {
          ClientSource(:final isWaitingForSurface, :final resumeTimedOut) =>
            isWaitingForSurface || resumeTimedOut,
          NativeSource() => true,
        },
        // The launch morph draws a window that comes while it plays: the
        // tile shows it at once when the morph ends.
        opensAtOnce: launchMorph != null,
      ),
      duration: windowOpenTransitionDuration,
      // What the tile showed fades out over its window, whole beneath it.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        children: crossFades
            ? [?current, ...previous]
            : [...previous, ?current],
      ),
      transitionBuilder: (child, animation) =>
          (child.key! as ValueKey<TileShows>).value == TileShows.placeholder
          ? PlaceholderSwapTransition(
              animation: animation,
              underClosing: closing != null,
              fadesOut: crossFades,
              child: child,
            )
          : WindowOpenTransition(
              animation: animation,
              crossFades: crossFades,
              child: child,
            ),
      child: KeyedSubtree(key: ValueKey(tileContent.shows), child: shown),
    );
    final overlay = isSelected && app != null
        ? app.overlay(tile, nativeState!)
        : null;
    final content = Stack(
      fit: StackFit.expand,
      children: [
        // The first child, so it keeps its state through.
        switcher,
        if (overlay != null) Positioned(left: 0, top: 0, child: overlay),
        if (tileContent.contentHidden)
          Offstage(child: app!.buildContent(tile, nativeState!)),
      ],
    );

    final dialogsEnabled = tileShowsDialogs(
      displayMode: window.displayMode,
      hasWindow: metaWindowId != null,
    );

    // A floating tile has no dialog panel: every native window — the displayed
    // one and each attached dialog — is an independent floating window in one
    // shared, z-ordered stack. Other display modes keep the dialog area.
    final area = window.displayMode == DisplayMode.floating
        ? FloatingWindowArea(
            parentWindowId: windowId,
            mainMetaWindowId: metaWindowId,
            // Never a native tile: it is always maximized.
            background: metaWindowId == null
                ? placeholder
                : const SizedBox.expand(),
            focusNode: floatingFocusNode,
            isSelected: isSelected,
          )
        : WindowDialogArea(
            parentWindowId: windowId,
            dialogsEnabled: dialogsEnabled,
            hostedFocusNode: hostedFocusNode,
            child: content,
          );

    // Launched from the tiled launcher: the tile opens with the launched item
    // morphing into its placeholder, drawn by the workspace above its tile
    // row and linked here. The tile's own content stays mounted — it holds
    // the keyboard — but is not painted under the morph, whose last frame is
    // what it looks like. A window that comes while the morph plays shows at
    // once when it ends: the morph has grown into it.
    final idleLink = useMemoized(LayerLink.new);

    // The window a login is typed into: the dialog the tile's focus drives,
    // if one is open. Neither a game nor a native application's own content.
    final loginWindow =
        window.displayMode == DisplayMode.game ||
            (app != null && tileContent.shows != TileShows.window)
        ? null
        : selectedDialogMetaWindow ?? metaWindowId;
    final loginFocus = window.displayMode == DisplayMode.floating
        ? floatingFocusNode
        : primaryFocusNode;

    // The shortcut: a native application lists its own logins (Web, its
    // page's); another window, its application's; a page without a login
    // its script found, its site's, typed in as into another window.
    final loginSite = app?.loginSite(ref, windowId);
    void fillLogin() {
      if (app != null && app.fillLogin(ref, windowId)) {
        return;
      }
      if ((app == null || loginSite != null) && loginWindow != null) {
        ref.read(vaultWindowLoginListProvider(windowId).notifier).show();
      }
    }

    final immersiveWindows = ref.watch(immersiveWindowsProvider);
    final dialogWindowIds = ref.watch(dialogSetForWindowProvider(windowId));
    final popupMetaWindowIds = visiblePopupMetaWindowIds(
      ref: ref,
      mainMetaWindowId: metaWindowId,
      dialogWindowIds: dialogWindowIds,
      dialogsEnabled: dialogsEnabled,
      allDialogsVisible: window.displayMode == DisplayMode.floating,
      selectedEntry: selectedDialogEntry,
      chooserVisible: chooserVisible,
      hostedTile: shownHosted,
    );

    return TilePopupOwner(
      metaWindowIds: popupMetaWindowIds,
      child: CompositedTransformTarget(
        link: launchMorph?.link ?? idleLink,
        child: TileGrabRegion(
          windowId: windowId,
          // A game tile hands the pointer straight to the client.
          enabled: window.displayMode != DisplayMode.game,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Always wrapped, so the morph's end does not remount the tile.
                Opacity(
                  opacity: launchMorph == null ? 1 : 0,
                  child: IgnorePointer(
                    ignoring: launchMorph != null,
                    child: Listener(
                      onPointerDown: (event) {
                        final currentWorkspaceId = CurrentWorkspaceId.of(
                          context,
                        );
                        ref
                            .read(
                              workspaceStateProvider(
                                currentWorkspaceId,
                              ).notifier,
                            )
                            .selectWindow(windowId);
                        // A press on the tile that is already selected changes
                        // no selection, so the effect above does not run; the
                        // compositor hands the window the keyboard on the press,
                        // and the shell's focus must follow, or keys a client
                        // expects (Tab, arrows) move the shell's focus instead.
                        // Requests made by widgets under the press come first
                        // and are kept: they are the scope's focused child.
                        if (isSelected &&
                            workspaceCanFocus &&
                            !persistentFocusNode.hasFocus) {
                          focusTile();
                        }
                      },
                      child: FocusScope(
                        node: persistentFocusNode,
                        autofocus: true,
                        onFocusChange: (value) {
                          // In game mode the overlay never builds
                          // `primaryFocusNode`, so it is detached.
                          // Re-autofocusing it here would reparent it and make
                          // the defunct node the primary focus again, which
                          // breaks the shell's hotkeys while the pause overlay
                          // shows.
                          if (value && window.displayMode != DisplayMode.game) {
                            persistentFocusNode.autofocus(
                              window.displayMode == DisplayMode.floating
                                  ? floatingFocusNode
                                  : contentFocusNode,
                            );
                          }
                        },
                        // The dialog area owns the tile's dialogs and the trusted
                        // file chooser: it presents them as a tabbed panel over a
                        // blurred tile and keeps the selection. Native dialogs
                        // stay out of the area in game mode (the overlay must not
                        // be covered). Floating tiles bypass it entirely and
                        // float every native child instead.
                        child: Actions(
                          actions: {
                            FillLoginIntent: CallbackAction<FillLoginIntent>(
                              onInvoke: (_) {
                                fillLogin();
                                return null;
                              },
                            ),
                          },
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RepaintBoundary(key: frameKey, child: area),
                              if (loginWindow case final loginWindow?)
                                VaultWindowLogins(
                                  tile: windowId,
                                  window: loginWindow,
                                  appId: window.properties.appId,
                                  site: loginSite,
                                  windowFocus: loginFocus,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: TilePopupHost(
                    metaWindowIds: [
                      // Out of its tile, a window shows its popups itself.
                      for (final id in popupMetaWindowIds)
                        if (!immersiveWindows.contains(id)) id,
                    ],
                  ),
                ),
                if (closing != null)
                  Positioned.fill(
                    key: ObjectKey(closing),
                    child: WindowCloseTransition(
                      image: closing.image,
                      texture: closing.texture,
                      onDone: closing.done,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget buildPanelWidget(BuildContext context, WidgetRef ref) {
    final window = ref.watch(applicationTileStateProvider(windowId));
    final isRunning = window.isOpen;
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
    final recordingSessions = metaWindowId == null
        ? const <String>{}
        : ref.watch(recordingSessionsForMetaWindowProvider(metaWindowId));
    final isRecording = recordingSessions.isNotEmpty;
    // A native application's long work (a copy, a page loading) rings the
    // icon.
    final progress = app?.progress(ref, windowId);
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
    return HookBuilder(
      builder: (context) {
        final isHoverState = useState(false);

        final tab = GestureDetector(
          onTertiaryTapUp: (_) {
            ref
                .read(applicationTileStateProvider(windowId).notifier)
                .closeWindow();
          },
          child: MouseRegion(
            onEnter: (event) => isHoverState.value = true,
            onExit: (event) => isHoverState.value = false,
            // The whole tab shows a cut title in full on hover.
            child: EllipsizedText(
              title ?? context.l10n.unknown,
              builder: (context, label) => Padding(
                padding: const EdgeInsets.only(left: 16, right: 8),
                child: Opacity(
                  opacity: isRunning ? 1 : 0.7,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 300),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _TabIcon(
                          onTap: nativeTab?.onIconTap,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: isRunning
                                    ? WindowIcon(window: window)
                                    : ColorFiltered(
                                        colorFilter: const ColorFilter.matrix(
                                          <double>[
                                            0.2126, 0.7152, 0.0722, 0, 0, //
                                            0.2126, 0.7152, 0.0722, 0, 0,
                                            0.2126, 0.7152, 0.0722, 0, 0,
                                            0, 0, 0, 1, 0,
                                          ],
                                        ),
                                        child: WindowIcon(window: window),
                                      ),
                              ),
                              if (progress != null)
                                Positioned(
                                  left: -4,
                                  top: -4,
                                  right: -4,
                                  bottom: -4,
                                  child: CircularProgressIndicator(
                                    value: progress.value,
                                    strokeWidth: 2,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        // A native application may show something else in
                        // place of the title (a page's navigation).
                        Expanded(
                          child: TabLabel(
                            title: label,
                            controls: nativeTab?.label,
                            width: nativeTab?.labelWidth,
                          ),
                        ),
                        ?nativeTab?.action?.call(null),
                        const SizedBox(width: 8),
                        // Another application's password field: its
                        // accounts, as Web's key shows a page's. As wide as
                        // the tab's other buttons.
                        if (app == null && loginWindows.isNotEmpty)
                          VaultWindowLoginButton(
                            tile: windowId,
                            windows: loginWindows,
                            appId: window.properties.appId,
                            width: 32,
                          ),
                        if (isRecording)
                          SizedBox(
                            width: 32,
                            child: IconButton(
                              visualDensity: VisualDensity.compact,
                              color: Colors.red,
                              tooltip: context.l10n.stopRecording,
                              onPressed: () {
                                for (final session in recordingSessions) {
                                  ref
                                      .read(
                                        screenCastIndicatorProvider.notifier,
                                      )
                                      .stop(session);
                                }
                              },
                              icon: const ShellIcon(
                                MdiIcons.stopCircleOutline,
                                size: tabIconSize,
                              ),
                            ),
                          ),
                        // The selected tab offers the display modes: a tile
                        // the launcher opened skipped its placeholder, where
                        // they are too.
                        if (isSelected && window.client != null)
                          SizedBox(
                            width: 32,
                            child: DisplayModeMenuButton(
                              selectedMode: window.displayMode,
                              onSelected: ref
                                  .read(
                                    applicationTileStateProvider(
                                      windowId,
                                    ).notifier,
                                  )
                                  .setDisplayMode,
                            ),
                          ),
                        SizedBox(
                          width: 32,
                          child: isSelected || isHoverState.value
                              ? IconButton(
                                  visualDensity: VisualDensity.compact,
                                  iconSize: tabIconSize,
                                  onPressed: () {
                                    ref
                                        .read(
                                          applicationTileStateProvider(
                                            windowId,
                                          ).notifier,
                                        )
                                        .closeWindow();
                                  },
                                  icon: const ShellIcon(MdiIcons.close),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        // The accounts typed into its window attach below it: another
        // application's, a page's without a login found.
        return VaultTabAnchor(
          tile: windowId,
          child: nativeTab?.wrap?.call(tab) ?? tab,
        );
      },
    );
  }

  @override
  List<Widget> buildMenuChildren(BuildContext context, WidgetRef ref) {
    final window = ref.read(applicationTileStateProvider(windowId));
    return [
      ...switch (window.source) {
        // A native application's own entries.
        NativeSource(state: final nativeState) => nativeApplicationOf(
          nativeState,
        ).menuItems(windowId, nativeState),
        ClientSource() => _clientMenuItems(context, ref),
      },
      MenuItemButton(
        onPressed: () {
          ref
              .read(applicationTileStateProvider(windowId).notifier)
              .closeWindow();
        },
        leadingIcon: const ShellIcon(MdiIcons.close),
        child: Text(context.l10n.close),
      ),
    ];
  }

  /// A client's entries: its process, how it shows its window, and what the
  /// tile saved of it.
  List<Widget> _clientMenuItems(BuildContext context, WidgetRef ref) => [
    MenuItemButton(
      onPressed: () {
        final pid = ref
            .read(applicationTileStateProvider(windowId))
            .client
            ?.pid;
        if (pid != null) {
          ref.read(logsForPidProvider(pid).notifier).openLogsDialog(context);
        }
      },
      leadingIcon: const ShellIcon(MdiIcons.headCog),
      child: Text(context.l10n.showExecutionLogs),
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
}

/// The id an open native tile stands for a window under while it closes; no
/// Wayland window has one like it.
MetaWindowId nativeClosingWindowId(ApplicationTileId windowId) =>
    'native:${windowId.uuid}';

/// Captures what the native tile [windowId] paints at [frameKey] and stores
/// it as the tile's preview, then reloads the preview.
///
/// The capture is synchronous, in the close request's own notification: the
/// application's view is gone by the next frame.
void _storeNativePreview(
  ProviderContainer container,
  ApplicationTileId windowId,
  GlobalKey frameKey,
) {
  final boundary = frameKey.currentContext?.findRenderObject();
  if (boundary is! RenderRepaintBoundary || !boundary.attached) {
    return;
  }
  final ui.Image image;
  try {
    // One pixel per logical pixel, as the compositor bakes its previews.
    image = boundary.toImageSync();
  } on Object {
    // Not painted yet: the previous preview stays.
    return;
  }
  unawaited(() async {
    try {
      final directory = container.read(windowPreviewDirectoryProvider);
      if (await storeNativePreview(windowId, directory, image)) {
        container.invalidate(windowPreviewImageProvider(windowId));
      }
    } on Object catch (error) {
      // Only a preview: the placeholder falls back to the icon.
      captureLog.fine('No preview for native tile $windowId: $error');
    } finally {
      image.dispose();
    }
  }());
}

/// The texture of the window [metaWindowId] shows, if it is painting.
int? _windowTextureId(WidgetRef ref, MetaWindowId? metaWindowId) {
  if (metaWindowId == null) {
    return null;
  }
  try {
    final surfaceId = ref.read(metaWindowStateProvider(metaWindowId)).surfaceId;
    return ref.read(wlSurfaceStateProvider(surfaceId)).texture?.id;
  } on Object {
    // The window is already gone (see `WindowWidget`).
    return null;
  }
}

/// Records where the window that just closed sat in [windowId]'s tile, next to
/// the preview the compositor persisted of it, then reloads the preview.
///
/// Written once per close; nothing is written for a window that left no
/// preview.
Future<void> _recordPreviewLayout(
  ProviderContainer container,
  ApplicationTileId windowId,
  Size size,
  bool fullBleed,
) async {
  try {
    final directory = container.read(windowPreviewDirectoryProvider);
    if (!File(windowPreviewPath(windowId, directory)).existsSync()) {
      return;
    }
    await writeWindowPreviewLayout(
      windowId,
      directory,
      size: size,
      fullBleed: fullBleed,
    );
  } on Object {
    // Only a layout hint: the preview then fills the tile.
  }
  container.invalidate(windowPreviewImageProvider(windowId));
}

/// A tab's icon, 24 × 24. With [onTap] (a Browser page's selected tab), a
/// click on it acts (the address entry) and does not count as a click
/// outside that entry; without, it is part of the tab.
class _TabIcon extends StatelessWidget {
  const _TabIcon({required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final icon = SizedBox(height: 24, width: 24, child: child);
    final onTap = this.onTap;
    if (onTap == null) {
      return icon;
    }
    return TextFieldTapRegion(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: onTap, child: icon),
      ),
    );
  }
}
