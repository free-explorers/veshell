import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_state.serializable.dart';
import 'package:shell/browser_app/model/browser_url.dart';
import 'package:shell/browser_app/provider/browser_page.dart';
import 'package:shell/browser_app/provider/browser_settings.dart';
import 'package:shell/browser_app/widget/browser_site_icon.dart';
import 'package:shell/browser_app/widget/search_engine_icon.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/window/model/window_id.serializable.dart';
import 'package:shell/window/provider/application_tile_state.dart';
import 'package:shell/window/widget/placeholder_card_content.dart';

/// Private browsing, for the page about to open: on the new page, and on a
/// page's placeholder card.
class BrowserPrivateToggle extends StatelessWidget {
  const BrowserPrivateToggle({
    required this.private,
    required this.onChanged,
    super.key,
  });

  final bool private;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.l10n.browserPrivateDescription,
    // One control: the label and the icon toggle it as the switch does.
    child: MergeSemantics(
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => onChanged(!private),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ShellIcon(MdiIcons.incognito, size: 18),
              const SizedBox(width: 8),
              Text(context.l10n.browserPrivate),
              const SizedBox(width: 8),
              Switch(value: private, onChanged: onChanged),
            ],
          ),
        ),
      ),
    ),
  );
}

/// What a saved page is called on its placeholder's card: a search engine's
/// results page by its words (its own title is a generic line), any other by
/// its title, else its address.
String browserPageTitle(BrowserNativeState state) {
  if (browserSearchOf(state.url) case final search?) {
    return search.query;
  }
  return state.title.isNotEmpty ? state.title : browserDisplayUrl(state.url);
}

/// A saved page's icon on its placeholder's card, sized to the room it has:
/// a search engine's results page shows the engine's own logo, the same every
/// time (its site's icon is a small mark in a square); any other its large
/// icon, else the [fallback] (the tile's icon: the page's favicon, else the
/// Browser's).
class BrowserPageIcon extends StatelessWidget {
  const BrowserPageIcon({
    required this.state,
    required this.fallback,
    super.key,
  });

  final BrowserNativeState state;
  final Widget fallback;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest.shortestSide.isFinite
          ? constraints.biggest.shortestSide
          : 64.0;
      return Center(
        child: switch (browserSearchOf(state.url)) {
          final search? => SearchEngineIcon(engine: search.engine, size: size),
          null when state.icon.isNotEmpty && File(state.icon).existsSync() =>
            BrowserSiteIcon(
              icon: state.icon,
              favicon: state.favicon,
              size: size,
            ),
          null => SizedBox.square(dimension: size, child: fallback),
        },
      );
    },
  );
}

/// A page's address, in full with its scheme, as its placeholder's input:
/// Enter opens the tile on what was typed (the address entry's rules),
/// Escape or a click outside gives the address back; × forgets the page (the
/// tile opens on a new page, private or not as it was). A new page's is
/// empty: the tile opens on the new page.
class BrowserAddressInput extends ConsumerWidget {
  const BrowserAddressInput({
    required this.windowId,
    required this.state,
    required this.maxWidth,
    super.key,
  });

  final ApplicationTileId windowId;
  final BrowserNativeState state;
  final double maxWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PlaceholderInput(
    text: state.url,
    icon: MdiIcons.web,
    maxWidth: maxWidth,
    hint: context.l10n.browserAddressHint,
    keyboardType: TextInputType.url,
    submitsOnTapOutside: false,
    onSubmitted: (text) {
      final url = browserUrlForTyped(ref, text);
      if (url.isEmpty) {
        return false;
      }
      _setState(
        ref,
        windowId,
        // Another page: only the tile's choices are kept.
        BrowserNativeState(
          url: url,
          private: state.private,
          blockAds: state.blockAds,
          thirdPartyCookies: state.thirdPartyCookies,
        ),
      );
      ref.read(applicationTileStateProvider(windowId).notifier).openNative();
      return true;
    },
    trailing: [
      if (state.url.isNotEmpty)
        IconButton(
          tooltip: context.l10n.browserForgetPage,
          onPressed: () {
            _setState(
              ref,
              windowId,
              BrowserNativeState(private: state.private),
            );
            unawaited(BrowserPages.forget(windowId));
          },
          icon: const ShellIcon(MdiIcons.close),
        ),
    ],
  );
}

void _setState(
  WidgetRef ref,
  ApplicationTileId windowId,
  BrowserNativeState state,
) => ref
    .read(applicationTileStateProvider(windowId).notifier)
    .updateNativeState(state);
