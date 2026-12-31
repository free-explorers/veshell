import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/native_app/model/native_state.dart';
import 'package:shell/native_app/widget/directory_input.dart';
import 'package:shell/settings/model/setting_group.dart';
import 'package:shell/shared/mpris/model/mpris_player.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';

/// An application the shell draws itself, whose windows are tiles (see
/// `docs/specifications/native_application.md`).
///
/// The tile, its placeholder, its tab and the launchers know a native
/// application only through this contract: each one implements it in its own
/// folder, and `nativeApplications` lists them. Every member that has a body
/// is optional; its default is what a tile does without it.
///
/// [S] is the application's [NativeState]: the tile keeps it while it is
/// closed and reopens on it exactly.
abstract class NativeApplication<S extends NativeState> {
  const NativeApplication();

  // ---------------------------------------------------------------------------
  // Identity
  // ---------------------------------------------------------------------------

  /// The desktop-file id the shell lists the application under. It is
  /// reserved: no installed file replaces it, no Wayland client has it, and a
  /// tile of it skips the matching algorithm.
  String get appId;

  /// The name its desktop entry gives it, in [l10n]'s language.
  String name(AppLocalizations l10n);

  /// The words its desktop entry is found by, `;`-separated.
  String keywords(AppLocalizations l10n);

  /// Its desktop entry's categories, `;`-separated (`System;FileManager;`).
  String get categories;

  /// The icon name of its desktop entry: no icon theme has it.
  String get iconName;

  /// The picture the shell draws for [iconName], whatever the icon theme: its
  /// shapes are filled with `currentColor`, in two tones of it.
  String get iconAsset;

  /// Its group in the settings, in [l10n]'s language, stored under
  /// [stateKey] in the settings file; null for an application without
  /// settings of its own.
  SettingGroup? settings(AppLocalizations l10n) => null;

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------

  /// What its tiles' states are stored under; never changes once released.
  String get stateKey;

  /// Its state, decoded from what [NativeState.toJson] wrote.
  S stateFromJson(Map<String, dynamic> json);

  /// Whether [state] is this application's.
  bool owns(NativeState state) => state is S;

  /// The state a new window of the application opens on, given the user's
  /// [home] directory.
  S initialState({required String home});

  /// The state it opens on to show the folder [path], for an application
  /// that opens folders (a Terminal starts in it); null for one that does
  /// not.
  S? stateForDirectory(String path) => null;

  /// What the application is opened for on behalf of the others, as long as
  /// the user does not choose another one; null when nothing opens it.
  DefaultApplication? get defaultFor => null;

  /// The state it opens on to show [uri], or, when [select] is set, the file
  /// [uri] selected in its folder; null for what it does not open. The
  /// address comes from another application: only what it knows to be a
  /// document goes through.
  Future<S?> stateForUri(Uri uri, {bool select = false}) async => null;

  /// What the tile showing [state] is called: its tab's title while nothing
  /// live names it, and its stored title. [home] is the user's home
  /// directory.
  String title(S state, AppLocalizations l10n, {String? home});

  // ---------------------------------------------------------------------------
  // Content
  // ---------------------------------------------------------------------------

  /// The application, open in [tile] on [state]. It reads and writes its
  /// state through the tile (`ApplicationTileState.updateNativeState`).
  Widget buildContent(NativeTile tile, S state);

  /// Whether a tile opened on [state] gets a window of the application's own
  /// (see [waitsForWindow]): it shows the application starting until then.
  bool opensWindow(S state) => false;

  /// Whether the open tile waits for a window of the application's own (a
  /// Web page's), which then shows in its place. Meanwhile the tile keeps
  /// what it showed: the application's content, or its placeholder (while
  /// the content is built unseen, to open the window).
  bool waitsForWindow(WidgetRef ref, ApplicationTileId windowId, S state) =>
      false;

  /// The application's [window] (see [waitsForWindow]), with what the shell
  /// draws over it.
  Widget wrapWindow(NativeTile tile, S state, Widget window) => window;

  /// What the tile's icon shows for [state] instead of the application's; null
  /// for the application's.
  Widget? icon(S state, {String? title}) => null;

  /// Tells the [icon] of [state] from another's: two tiles with the same key
  /// count as one in their workspace's icon. Null for the application's.
  String? iconKey(S state) => null;

  // ---------------------------------------------------------------------------
  // Placeholder
  // ---------------------------------------------------------------------------

  /// What the placeholder's card holds while the tile is closed on [state]
  /// (see `PlaceholderCardContent`). [tileIcon] is the tile's icon.
  NativePlaceholder placeholder(
    BuildContext context,
    WidgetRef ref,
    ApplicationTileId windowId,
    S state, {
    required Widget tileIcon,
  });

  /// A [placeholder] that asks for a folder, for an application that opens
  /// folders ([stateForDirectory]): the tile reopens on the one given.
  @protected
  NativePlaceholder directoryPlaceholder(
    BuildContext context,
    WidgetRef ref,
    ApplicationTileId windowId,
    S state,
  ) => NativePlaceholder(
    input: (maxWidth) => DirectoryInput(
      text: title(state, context.l10n, home: Platform.environment['HOME']),
      maxWidth: maxWidth,
      onChanged: (path) => ref
          .read(applicationTileStateProvider(windowId).notifier)
          .updateNativeState(stateForDirectory(path)!),
    ),
  );

  // ---------------------------------------------------------------------------
  // Tab
  // ---------------------------------------------------------------------------

  /// What the open tile's tab reads, live (what a Terminal runs); null for its
  /// [title].
  String? liveTitle(WidgetRef ref, ApplicationTileId windowId) => null;

  /// The icon of the open private tile [windowId], which nothing saves: a PNG in
  /// base64 (see `AppIconByData`); null for its [icon]. Only what is hidden from
  /// captures may show it.
  String? privateIcon(WidgetRef ref, ApplicationTileId windowId) => null;

  /// The long work the tab's icon is ringed with (a copy, a page loading);
  /// null while there is none.
  TabProgress? progress(WidgetRef ref, ApplicationTileId windowId) => null;

  /// What the application adds to the tab of its tile [windowId], which
  /// [isSelected] or not, [isOpen] (rather than its placeholder) or not, and
  /// showing the application's own window ([hasWindow]) or not.
  NativeTab tab(
    WidgetRef ref,
    ApplicationTileId windowId,
    S state, {
    required bool isSelected,
    required bool isOpen,
    required bool hasWindow,
  }) => const NativeTab();

  /// What the application shows over its tile, from its top left corner,
  /// while the tile is selected (an entry attached below the tab).
  Widget? overlay(NativeTile tile, S state) => null;

  /// The application's entries in its tile's menu.
  List<Widget> menuItems(ApplicationTileId windowId, S state) => const [];

  /// The tile is no longer the selected one.
  void onDeselected(WidgetRef ref, ApplicationTileId windowId) {}

  /// Lists the accounts to fill a login of tile [windowId] with, as the
  /// shortcut asks; false when the application has no login to fill.
  bool fillLogin(WidgetRef ref, ApplicationTileId windowId) => false;

  /// The site whose accounts the shortcut lists for tile [windowId] when
  /// [fillLogin] found no login, typed into its window as another
  /// application's are; null for none. Watched while the tile is built.
  String? loginSite(WidgetRef ref, ApplicationTileId windowId) => null;

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Starts what the application needs while the shell runs (settings the
  /// compositor keeps for it).
  void start(WidgetRef ref) {}

  /// The tile the media [player] plays in, when it is the application's: the
  /// media card then leads to the tile. Null for any other player.
  ApplicationTileId? tileOfPlayer(WidgetRef ref, MprisPlayer player) => null;

  /// Whether the open tile may close now. An application that asks first (a
  /// Terminal running a program) shows its question, and closes the tile
  /// itself once answered (`ApplicationTileState.confirmNativeClose`).
  Future<bool> confirmClose(Ref ref, ApplicationTileId windowId) async => true;

  /// The open tile closes, back to its placeholder or removed: what the
  /// application runs for it ends.
  void onClose(Ref ref, ApplicationTileId windowId, S state) {}

  /// [state] in a tile that is [private] or not, for an application that
  /// shows it, or runs differently: the tile keeps its state up to date.
  S withPrivacy(S state, {required bool private}) => state;

  /// The tile, showing [state], became [private], or no longer is: what the
  /// application kept for it goes, and what it runs follows.
  void onPrivacyChanged(
    Ref ref,
    ApplicationTileId windowId,
    S state, {
    required bool private,
  }) {}

  /// Whether the open tile asks the user before it becomes private, or no
  /// longer is: it then sets it itself once answered, on the tile it is shown
  /// over if there is one.
  bool asksPrivacy(
    ProviderContainer container,
    ApplicationTileId windowId,
    S state,
  ) => false;

  /// The tile is removed: what the application kept for it goes too.
  void onRemove(Ref ref, ApplicationTileId windowId) {}

  /// A window of the application came for the tile [owner], which is gone or
  /// closed: the application closes it.
  void closeOrphanWindow(ApplicationTileId owner) {}
}

/// A native application's tile, as its application draws or decorates it.
class NativeTile {
  const NativeTile({
    required this.windowId,
    required this.focusNode,
    this.isSelected = false,
    this.isOpen = false,
    this.hasWindow = false,
    this.isMirror = false,
  });

  final ApplicationTileId windowId;

  /// The tile's primary focus node: the application takes the keyboard
  /// through it when the tile is selected.
  final FocusNode focusNode;

  final bool isSelected;

  /// Whether the application is open in the tile, rather than its
  /// placeholder.
  final bool isOpen;

  /// Whether the tile shows the application's own window (see
  /// [NativeApplication.waitsForWindow]).
  final bool hasWindow;

  /// Drawn again from the live tile (its face in a tile grab): it takes no
  /// input, and an application whose content lives outside the shell (a Web
  /// page) opens nothing.
  final bool isMirror;
}

/// What a native tile's placeholder card holds, around the application's
/// icon and name: the card's layout is the same for every tile.
class NativePlaceholder {
  const NativePlaceholder({
    required this.input,
    this.icon,
    this.title,
    this.actions = const [],
  });

  /// What the tile opens on, under its title, as wide as [input]'s width.
  final Widget Function(double maxWidth) input;

  /// In place of the tile's icon; null for the tile's.
  final Widget? icon;

  /// In place of the application's name; null for its name.
  final String? title;

  /// The card's contextual actions, at its top right.
  final List<Widget> actions;
}

/// What a native application adds to its tile's tab.
class NativeTab {
  const NativeTab({
    this.onIconTap,
    this.label,
    this.labelWidth,
    this.action,
    this.wrap,
  });

  /// A click on the selected tab's icon (the address entry); null leaves the
  /// icon part of the tab.
  final VoidCallback? onIconTap;

  /// In place of the title (a page's navigation).
  final Widget? label;

  /// The width of [label], which the tab gives its title too: selecting it
  /// does not resize it. Null for the title's own.
  final double? labelWidth;

  /// A button before the tab's own (a page's downloads).
  final Widget? action;

  /// Wraps the whole tab (to attach something below it).
  final Widget Function(Widget tab)? wrap;
}

/// Long work in a tab: its share done from 0 to 1, or a null `value` while it
/// is not measured.
typedef TabProgress = ({double? value});
