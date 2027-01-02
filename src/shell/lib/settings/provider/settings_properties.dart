import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:intl/intl.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/default_applications/model/default_application.dart';
import 'package:shell/default_applications/widget/default_application_editor.dart';
import 'package:shell/file_explorer/widget/file_sort_editor.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/monitor/model/monitor.serializable.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/util/scale_recommendation.dart';
import 'package:shell/monitor/widget/monitor_arrangement/monitor_arrangement_editor.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/screen/provider/workspace_display_mode.dart';
import 'package:shell/settings/model/antialiasing_choices.dart';
import 'package:shell/settings/model/keyboard_choices.dart';
import 'package:shell/settings/model/keyboard_option.dart';
import 'package:shell/settings/model/pointer_choices.dart';
import 'package:shell/settings/model/power_choices.dart';
import 'package:shell/settings/model/setting_group.dart';
import 'package:shell/settings/model/setting_property.dart';
import 'package:shell/settings/model/types/monitor_setting.serializable.dart';
import 'package:shell/settings/provider/state/monitor_setting_state.dart';
import 'package:shell/settings/provider/util/config_directory.dart';
import 'package:shell/settings/provider/util/configured_settings_json.dart';
import 'package:shell/settings/provider/util/default_settings_json.dart';
import 'package:shell/settings/provider/util/monitor_setting_path.dart';
import 'package:shell/settings/widget/environment/environment_variables_editor.dart';
import 'package:shell/settings/widget/expandable_search_result.dart';
import 'package:shell/settings/widget/keyboard/keyboard_layouts_editor.dart';
import 'package:shell/settings/widget/keyboard/keyboard_options_editor.dart';
import 'package:shell/settings/widget/locale/system_locale_editor.dart';
import 'package:shell/settings/widget/locale/veshell_language_editor.dart';
import 'package:shell/settings/widget/monitor/monitor_mirror_editor.dart';
import 'package:shell/settings/widget/monitor/monitor_mirror_value.dart';
import 'package:shell/settings/widget/monitor/monitor_refresh_rate_editor.dart';
import 'package:shell/settings/widget/monitor/monitor_refresh_rate_value.dart';
import 'package:shell/settings/widget/monitor/monitor_resolution_editor.dart';
import 'package:shell/settings/widget/monitor/monitor_resolution_value.dart';
import 'package:shell/settings/widget/monitor/monitor_transform_editor.dart';
import 'package:shell/settings/widget/monitor/monitor_transform_value.dart';
import 'package:shell/settings/widget/night_light/night_light_editor.dart';
import 'package:shell/settings/widget/power/power_profile_editor.dart';
import 'package:shell/settings/widget/primitive/setting_property_choice_editor.dart';
import 'package:shell/settings/widget/terminal/terminal_font_family_editor.dart';
import 'package:shell/settings/widget/theme/cursor_theme_editor.dart';
import 'package:shell/settings/widget/theme/focus_indicator_editor.dart';
import 'package:shell/settings/widget/theme/icon_theme_editor.dart';
import 'package:shell/settings/widget/theme/status_bar_editor.dart';
import 'package:shell/shared/util/file.dart';
import 'package:shell/shared/util/json_converter/color.dart';
import 'package:shell/shared/util/json_converter/logical_key_set.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/status_bar/model/status_bar_style.dart';
import 'package:shell/vault/widget/settings/vault_profiles_editor.dart';

part 'settings_properties.g.dart';

@Riverpod(keepAlive: true)
class SettingsProperties extends _$SettingsProperties {
  @override
  Map<String, SettingGroup> build() {
    final l10n = ref.watch(shellLocalizationsProvider);
    final monitors = ref.watch(connectedMonitorListProvider);
    return {
      'system': SettingGroup(
        name: l10n.languageAndRegion,
        description: null,
        icon: MdiIcons.translate,
        children: {
          'locale': SettingProperty<void>(
            name: l10n.systemLocale,
            description: l10n.systemLocaleDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<void>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const SystemLocaleValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      const SystemLocaleEditor(),
                ),
          ),
          'language': SettingProperty<String>(
            name: l10n.veshellLanguage,
            description: l10n.veshellLanguageDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const VeshellLanguageValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      const VeshellLanguageEditor(),
                ),
          ),
        },
      ),
      'environment': SettingGroup(
        name: l10n.system,
        description: null,
        icon: MdiIcons.tune,
        children: {
          'variables': SettingProperty<Map<String, String>>(
            name: l10n.environmentVariables,
            description: l10n.environmentVariablesDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<Map<String, String>>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      EnvironmentVariablesValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      EnvironmentVariablesEditor(
                        path: path,
                        property: property,
                      ),
                ),
          ),
        },
      ),
      'display': SettingGroup(
        name: l10n.display,
        description: null,
        icon: MdiIcons.monitor,
        children: {
          // Arranging is only meaningful with more than one monitor.
          if (monitors.length > 1)
            'arrange': SettingProperty<void>(
              name: l10n.arrangeMonitors,
              description: l10n.arrangeMonitorsDescription,
              buildSearchResult: (context, path, property) =>
                  ExpandableSearchResult<void>(
                    path: path,
                    property: property,
                    buildValue: (context, value, {required isExpanded}) =>
                        ShellIcon(
                          isExpanded
                              ? MdiIcons.chevronUp
                              : MdiIcons.chevronDown,
                        ),
                    buildEditor: (context, {required isExpanded}) =>
                        const MonitorArrangementEditor(),
                  ),
            ),
          for (final e in monitors)
            e.name: SettingGroup(
              name: e.name,
              description: e.description,
              children: {
                'resolution': SettingProperty<MonitorResolution>(
                  name: l10n.resolution,
                  description: l10n.resolutionDescription,
                  buildSearchResult: (context, path, property) =>
                      ExpandableSearchResult(
                        path: path,
                        property: property,
                        buildValue: (context, value, {required isExpanded}) =>
                            MonitorResolutionValue(path: path),
                        buildEditor: (context, {required isExpanded}) =>
                            MonitorResolutionEditor(
                              path: path,
                              property: property,
                            ),
                      ),
                ),
                'refreshRate': SettingProperty<MonitorRefreshRate>(
                  name: l10n.refreshRate,
                  description: l10n.refreshRateDescription,
                  buildSearchResult: (context, path, property) =>
                      ExpandableSearchResult(
                        path: path,
                        property: property,
                        buildValue: (context, value, {required isExpanded}) =>
                            MonitorRefreshRateValue(path: path),
                        buildEditor: (context, {required isExpanded}) =>
                            MonitorRefreshRateEditor(
                              path: path,
                              property: property,
                            ),
                      ),
                ),
                'fractionnalScale': SettingProperty<double>(
                  name: l10n.fractionalScale,
                  description: _fractionalScaleDescription(l10n, e),
                ),
                'transform': SettingProperty<MonitorTransform>(
                  name: l10n.transform,
                  description: l10n.transformDescription,
                  buildSearchResult: (context, path, property) =>
                      ExpandableSearchResult<MonitorTransform>(
                        path: path,
                        property: property,
                        buildValue: (context, value, {required isExpanded}) =>
                            MonitorTransformValue(path: path),
                        buildEditor: (context, {required isExpanded}) =>
                            MonitorTransformEditor(
                              path: path,
                              property: property,
                            ),
                      ),
                ),
                'mirrorOf': SettingProperty<String?>(
                  name: l10n.mirror,
                  description: l10n.mirrorDescription,
                  buildSearchResult: (context, path, property) =>
                      ExpandableSearchResult<String?>(
                        path: path,
                        property: property,
                        buildValue: (context, value, {required isExpanded}) =>
                            MonitorMirrorValue(path: path),
                        buildEditor: (context, {required isExpanded}) =>
                            MonitorMirrorEditor(path: path, property: property),
                      ),
                ),
              },
            ),
          'antialiasing': SettingProperty<String>(
            name: l10n.antialiasing,
            description: l10n.antialiasingDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: antialiasingChoices,
                        defaultValue: antialiasingFallback,
                        label: antialiasingLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: antialiasingChoices,
                        defaultValue: antialiasingFallback,
                        label: antialiasingLabel,
                      ),
                ),
          ),
          'nightLight': SettingProperty<void>(
            name: l10n.nightLight,
            description: l10n.nightLightDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<void>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const NightLightValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      const NightLightEditor(),
                ),
          ),
        },
      ),
      'keyboard': SettingGroup(
        name: l10n.keyboard,
        description: null,
        icon: MdiIcons.keyboard,
        children: {
          'layout': SettingProperty<String>(
            name: l10n.layout,
            description: l10n.layoutDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      KeyboardLayoutsValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      KeyboardLayoutsEditor(path: path, property: property),
                ),
          ),
          'superKey': SettingProperty<String>(
            name: l10n.superKey,
            description: l10n.superKeyDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: superKeys,
                        defaultValue: 'leftSuper',
                        label: superKeyLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: superKeys,
                        defaultValue: 'leftSuper',
                        label: superKeyLabel,
                      ),
                ),
          ),
          'capsLock': SettingProperty<String>(
            name: l10n.capsLock,
            description: l10n.capsLockDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: capsLockBehaviors,
                        defaultValue: 'default',
                        label: capsLockLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: capsLockBehaviors,
                        defaultValue: 'default',
                        label: capsLockLabel,
                      ),
                ),
          ),
          'composeKey': SettingProperty<String>(
            name: l10n.composeKey,
            description: l10n.composeKeyDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: composeKeys,
                        defaultValue: 'none',
                        label: composeKeyLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: composeKeys,
                        defaultValue: 'none',
                        label: composeKeyLabel,
                      ),
                ),
          ),
          'options': SettingProperty<List<String>>(
            name: l10n.keyboardOptions,
            description: l10n.keyboardOptionsDescription,
            converter: const KeyboardOptionsConverter(),
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<List<String>>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      KeyboardOptionsValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      KeyboardOptionsEditor(path: path, property: property),
                ),
          ),
          'repeat': SettingProperty<bool>(
            name: l10n.keyRepeat,
            description: l10n.keyRepeatDescription,
          ),
          'repeatDelayMs': SettingProperty<int>(
            name: l10n.keyRepeatDelay,
            description: l10n.keyRepeatDelayDescription,
          ),
          'repeatRate': SettingProperty<int>(
            name: l10n.keyRepeatRate,
            description: l10n.keyRepeatRateDescription,
          ),
          'showKeyPresses': SettingProperty<bool>(
            name: l10n.showKeyPresses,
            description: l10n.showKeyPressesDescription,
          ),
          'keyPressPosition': SettingProperty<String>(
            name: l10n.keyPressPosition,
            description: l10n.keyPressPositionDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: keyPressPositions,
                        defaultValue: 'bottomRight',
                        label: keyPressPositionLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: keyPressPositions,
                        defaultValue: 'bottomRight',
                        label: keyPressPositionLabel,
                      ),
                ),
          ),
          'hotkeys': SettingGroup(
            name: l10n.hotkeys,
            description: l10n.hotkeysDescription,
            children: {
              'system.increaseVolume': SettingProperty<List<LogicalKeySet>>(
                name: l10n.increaseVolume,
                description: l10n.increaseVolumeDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.decreaseVolume': SettingProperty<List<LogicalKeySet>>(
                name: l10n.decreaseVolume,
                description: l10n.decreaseVolumeDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.muteVolume': SettingProperty<List<LogicalKeySet>>(
                name: l10n.muteVolume,
                description: l10n.muteVolumeDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.increaseBrightness': SettingProperty<List<LogicalKeySet>>(
                name: l10n.increaseBrightness,
                description: l10n.increaseBrightnessDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.decreaseBrightness': SettingProperty<List<LogicalKeySet>>(
                name: l10n.decreaseBrightness,
                description: l10n.decreaseBrightnessDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.toggleKeyboardLayout':
                  SettingProperty<List<LogicalKeySet>>(
                    name: l10n.toggleKeyboardLayout,
                    description: l10n.toggleKeyboardLayoutDescription,
                    converter: const LogicalKeySetListConverter(),
                  ),
              'system.lockSession': SettingProperty<List<LogicalKeySet>>(
                name: l10n.lockSession,
                description: l10n.lockSessionDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.toggleKeyPresses': SettingProperty<List<LogicalKeySet>>(
                name: l10n.toggleKeyPresses,
                description: l10n.toggleKeyPressesDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.fillLogin': SettingProperty<List<LogicalKeySet>>(
                name: l10n.fillLogin,
                description: l10n.fillLoginDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.screenshot': SettingProperty<List<LogicalKeySet>>(
                name: l10n.takeScreenshot,
                description: l10n.takeScreenshotDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.recordArea': SettingProperty<List<LogicalKeySet>>(
                name: l10n.recordArea,
                description: l10n.recordAreaDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'system.toggleOverview': SettingProperty<List<LogicalKeySet>>(
                name: l10n.toggleOverview,
                description: l10n.toggleOverviewDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'media.playPause': SettingProperty<List<LogicalKeySet>>(
                name: l10n.playPauseMedia,
                description: l10n.playPauseMediaDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'media.next': SettingProperty<List<LogicalKeySet>>(
                name: l10n.nextTrack,
                description: l10n.nextTrackDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'media.previous': SettingProperty<List<LogicalKeySet>>(
                name: l10n.previousTrack,
                description: l10n.previousTrackDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'media.stop': SettingProperty<List<LogicalKeySet>>(
                name: l10n.stopMedia,
                description: l10n.stopMediaDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              // Navigation is contextual: the same direction drives the
              // workspace selection at the screen, the tileable selection in a
              // workspace and the result list in the overview.
              'navigation.up': SettingProperty<List<LogicalKeySet>>(
                name: l10n.navigateUp,
                description: l10n.navigateUpDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.down': SettingProperty<List<LogicalKeySet>>(
                name: l10n.navigateDown,
                description: l10n.navigateDownDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.left': SettingProperty<List<LogicalKeySet>>(
                name: l10n.navigateLeft,
                description: l10n.navigateLeftDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.right': SettingProperty<List<LogicalKeySet>>(
                name: l10n.navigateRight,
                description: l10n.navigateRightDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.moveUp': SettingProperty<List<LogicalKeySet>>(
                name: l10n.moveUp,
                description: l10n.moveUpDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.moveDown': SettingProperty<List<LogicalKeySet>>(
                name: l10n.moveDown,
                description: l10n.moveDownDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.moveLeft': SettingProperty<List<LogicalKeySet>>(
                name: l10n.moveLeft,
                description: l10n.moveLeftDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.moveRight': SettingProperty<List<LogicalKeySet>>(
                name: l10n.moveRight,
                description: l10n.moveRightDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.activate': SettingProperty<List<LogicalKeySet>>(
                name: l10n.activate,
                description: l10n.activateDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'navigation.close': SettingProperty<List<LogicalKeySet>>(
                name: l10n.closeTileable,
                description: l10n.closeTileableDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              // The focused workspace's visible tiles and the screens of the
              // focused screen's monitor; neither goes below one.
              'layout.increaseVisibleTiles':
                  SettingProperty<List<LogicalKeySet>>(
                    name: l10n.increaseVisibleTiles,
                    description: l10n.increaseVisibleTilesDescription,
                    converter: const LogicalKeySetListConverter(),
                  ),
              'layout.decreaseVisibleTiles':
                  SettingProperty<List<LogicalKeySet>>(
                    name: l10n.decreaseVisibleTiles,
                    description: l10n.decreaseVisibleTilesDescription,
                    converter: const LogicalKeySetListConverter(),
                  ),
              'layout.increaseScreens': SettingProperty<List<LogicalKeySet>>(
                name: l10n.increaseScreens,
                description: l10n.increaseScreensDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'layout.decreaseScreens': SettingProperty<List<LogicalKeySet>>(
                name: l10n.decreaseScreens,
                description: l10n.decreaseScreensDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'layout.toggleZenMode': SettingProperty<List<LogicalKeySet>>(
                name: l10n.zenMode,
                description: l10n.zenModeDescription,
                converter: const LogicalKeySetListConverter(),
              ),
              'layout.toggleStatusBar': SettingProperty<List<LogicalKeySet>>(
                name: l10n.toggleStatusBar,
                description: l10n.toggleStatusBarDescription,
                converter: const LogicalKeySetListConverter(),
              ),
            },
          ),
        },
      ),
      'mouseAndTouchpad': SettingGroup(
        name: l10n.mouseAndTouchpad,
        description: null,
        icon: MdiIcons.mouse,
        children: {
          'focusFollowsMouse': SettingProperty<bool>(
            name: l10n.focusFollowsMouse,
            description: l10n.focusFollowsMouseDescription,
          ),
          'mouseNaturalScrolling': SettingProperty<bool>(
            name: l10n.mouseNaturalScrolling,
            description: l10n.mouseNaturalScrollingDescription,
          ),
          'touchpadNaturalScrolling': SettingProperty<bool>(
            name: l10n.touchpadNaturalScrolling,
            description: l10n.touchpadNaturalScrollingDescription,
          ),
          'wheelScrollFactor': SettingProperty<double>(
            name: l10n.wheelScrollFactor,
            description: l10n.wheelScrollFactorDescription,
          ),
          'touchpadScrollFactor': SettingProperty<double>(
            name: l10n.touchpadScrollFactor,
            description: l10n.touchpadScrollFactorDescription,
          ),
          'touchpadEnabled': _choiceProperty(
            name: l10n.touchpadEnabled,
            description: l10n.touchpadEnabledDescription,
            choices: touchpadEnabledChoices,
            label: touchpadEnabledLabel,
            defaultValue: 'always',
          ),
          'mouseAccelerationProfile': _choiceProperty(
            name: l10n.mouseAccelerationProfile,
            description: l10n.mouseAccelerationProfileDescription,
            choices: accelerationProfiles,
            label: accelerationProfileLabel,
          ),
          'touchpadAccelerationProfile': _choiceProperty(
            name: l10n.touchpadAccelerationProfile,
            description: l10n.touchpadAccelerationProfileDescription,
            choices: accelerationProfiles,
            label: accelerationProfileLabel,
          ),
          'touchpadTapToClick': SettingProperty<bool>(
            name: l10n.touchpadTapToClick,
            description: l10n.touchpadTapToClickDescription,
          ),
          'touchpadTapAndDrag': SettingProperty<bool>(
            name: l10n.touchpadTapAndDrag,
            description: l10n.touchpadTapAndDragDescription,
          ),
          'touchpadDragLock': SettingProperty<bool>(
            name: l10n.touchpadDragLock,
            description: l10n.touchpadDragLockDescription,
          ),
          'touchpadClickMethod': _choiceProperty(
            name: l10n.touchpadClickMethod,
            description: l10n.touchpadClickMethodDescription,
            choices: touchpadClickMethods,
            label: touchpadClickMethodLabel,
          ),
          'touchpadDisableWhileTyping': SettingProperty<bool>(
            name: l10n.touchpadDisableWhileTyping,
            description: l10n.touchpadDisableWhileTypingDescription,
          ),
          'mouseSpeed': SettingProperty<double>(
            name: l10n.mouseSpeed,
            description: l10n.mouseSpeedDescription,
          ),
          'touchpadSpeed': SettingProperty<double>(
            name: l10n.touchpadSpeed,
            description: l10n.touchpadSpeedDescription,
          ),
        },
      ),
      'idle': SettingGroup(
        name: l10n.powerAndIdle,
        description: null,
        icon: MdiIcons.lightningBolt,
        children: {
          'powerProfile': SettingProperty<void>(
            name: l10n.powerProfile,
            description: l10n.powerProfileDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<void>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const PowerProfileValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      const PowerProfileEditor(),
                ),
          ),
          'dimTimeoutSeconds': SettingProperty<int>(
            name: l10n.dimAfter,
            description: l10n.dimAfterDescription,
          ),
          'blankTimeoutSeconds': SettingProperty<int>(
            name: l10n.blankAfter,
            description: l10n.blankAfterDescription,
          ),
          'fadeSeconds': SettingProperty<double>(
            name: l10n.dimFadeDuration,
            description: l10n.dimFadeDurationDescription,
          ),
          'automaticPowerAction': _choiceProperty(
            name: l10n.automaticPowerAction,
            description: l10n.automaticPowerActionDescription,
            choices: automaticPowerActions,
            label: powerActionLabel,
            // The default settings name the action, so only a hand-edited,
            // unknown value falls back: the compositor reads it as disabled.
            defaultValue: 'disabled',
          ),
          'automaticPowerTimeoutSeconds': SettingProperty<int>(
            name: l10n.automaticPowerAfter,
            description: l10n.automaticPowerAfterDescription,
          ),
          'powerButtonAction': _choiceProperty(
            name: l10n.powerButtonAction,
            description: l10n.powerButtonActionDescription,
            choices: powerButtonActions,
            label: powerActionLabel,
            defaultValue: 'suspendThenHibernate',
          ),
        },
      ),
      'notifications': SettingGroup(
        name: l10n.notifications,
        description: null,
        icon: MdiIcons.bell,
        children: {
          'batteryLowThreshold': SettingProperty<int>(
            name: l10n.lowBatteryWarning,
            description: l10n.lowBatteryWarningDescription,
          ),
          'batteryCriticalThreshold': SettingProperty<int>(
            name: l10n.criticalBatteryWarning,
            description: l10n.criticalBatteryWarningDescription,
          ),
        },
      ),
      // Each native application's own settings.
      'defaultApplications': SettingGroup(
        name: l10n.defaultApplications,
        description: null,
        icon: MdiIcons.applicationCogOutline,
        children: {
          for (final (role, name, description) in [
            (
              DefaultApplication.webBrowser,
              l10n.defaultWebBrowser,
              l10n.defaultWebBrowserDescription,
            ),
            (
              DefaultApplication.fileManager,
              l10n.defaultFileManager,
              l10n.defaultFileManagerDescription,
            ),
          ])
            role.name: SettingProperty<String>(
              name: name,
              description: description,
              buildSearchResult: (context, path, property) =>
                  ExpandableSearchResult<String>(
                    path: path,
                    property: property,
                    buildValue: (context, value, {required isExpanded}) =>
                        DefaultApplicationValue(role: role),
                    buildEditor: (context, {required isExpanded}) =>
                        DefaultApplicationEditor(
                          role: role,
                          path: path,
                          property: property,
                        ),
                  ),
            ),
        },
      ),
      for (final app in nativeApplications) app.stateKey: ?app.settings(l10n),
      'passwordManagers': SettingGroup(
        name: l10n.passwordManagers,
        description: null,
        icon: MdiIcons.keyVariant,
        children: {
          'profiles': SettingProperty<List<dynamic>>(
            name: l10n.vaultProfiles,
            description: l10n.vaultProfilesDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<List<dynamic>>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const VaultProfilesValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      VaultProfilesEditor(path: path, property: property),
                ),
          ),
          'lockWithSession': SettingProperty<bool>(
            name: l10n.vaultLockWithSession,
            description: l10n.vaultLockWithSessionDescription,
          ),
        },
      ),
      'files': SettingGroup(
        name: l10n.files,
        description: null,
        icon: MdiIcons.folder,
        children: {
          'showHidden': SettingProperty<bool>(
            name: l10n.showHiddenFiles,
            description: l10n.showHiddenFilesDescription,
          ),
          'sortBy': SettingProperty<String>(
            name: l10n.sortBy,
            description: l10n.sortByDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const FileSortKeyValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      FileSortKeyEditor(path: path, property: property),
                ),
          ),
          'sortDescending': SettingProperty<bool>(
            name: l10n.sortDescending,
            description: l10n.sortDescendingDescription,
          ),
          'foldersFirst': SettingProperty<bool>(
            name: l10n.foldersFirst,
            description: l10n.foldersFirstDescription,
          ),
          'showDetails': SettingProperty<bool>(
            name: l10n.showFileDetails,
            description: l10n.showFileDetailsDescription,
          ),
        },
      ),
      'terminal': SettingGroup(
        name: l10n.terminal,
        description: null,
        icon: MdiIcons.console,
        children: {
          'fontFamily': SettingProperty<String>(
            name: l10n.terminalFontFamily,
            description: l10n.terminalFontFamilyDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const TerminalFontFamilyValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      TerminalFontFamilyEditor(path: path, property: property),
                ),
          ),
          'fontSize': SettingProperty<double>(
            name: l10n.terminalFontSize,
            description: l10n.terminalFontSizeDescription,
          ),
        },
      ),
      'theme': SettingGroup(
        name: l10n.theme,
        description: null,
        icon: MdiIcons.palette,
        children: {
          'color': SettingProperty<Color>(
            name: l10n.color,
            description: l10n.colorDescription,
            converter: const ColorConverter(),
          ),
          'gtkTheme': SettingProperty<String>(
            name: l10n.gtkTheme,
            description: l10n.gtkThemeDescription,
          ),
          'iconTheme': SettingProperty<String>(
            name: l10n.iconTheme,
            description: l10n.iconThemeDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      IconThemeValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      IconThemeEditor(path: path, property: property),
                ),
          ),
          'cursorTheme': SettingProperty<String>(
            name: l10n.cursorTheme,
            description: l10n.cursorThemeDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      CursorThemeValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      CursorThemeEditor(path: path, property: property),
                ),
          ),
          'cursorSize': SettingProperty<int>(
            name: l10n.cursorSize,
            description: l10n.cursorSizeDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<int>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      CursorSizeValue(path: path),
                  buildEditor: (context, {required isExpanded}) =>
                      CursorSizeEditor(path: path, property: property),
                ),
          ),
          'animationSpeed': SettingProperty<double>(
            name: l10n.animationSpeed,
            description: l10n.animationSpeedDescription,
          ),
          'optimizedOverview': SettingProperty<bool>(
            name: l10n.optimizedOverview,
            description: l10n.optimizedOverviewDescription,
          ),
          'statusBar': SettingProperty<String>(
            name: l10n.statusBar,
            description: l10n.statusBarDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: statusBarStyleChoices,
                        defaultValue: StatusBarStyle.none.name,
                        label: statusBarStyleLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: statusBarStyleChoices,
                        defaultValue: StatusBarStyle.none.name,
                        label: statusBarStyleLabel,
                      ),
                ),
          ),
          'statusBarContent': SettingProperty<Map<String, dynamic>>(
            name: l10n.statusBarContent,
            description: l10n.statusBarContentDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<Map<String, dynamic>>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const StatusBarContentValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      StatusBarContentEditor(path: path, property: property),
                ),
          ),
          'focusIndicator': SettingProperty<String>(
            name: l10n.focusIndicator,
            description: l10n.focusIndicatorDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      const FocusIndicatorValue(),
                  buildEditor: (context, {required isExpanded}) =>
                      FocusIndicatorEditor(path: path, property: property),
                ),
          ),
          'workspaceIcon': SettingProperty<String>(
            name: l10n.workspaceIconStyle,
            description: l10n.workspaceIconDescription,
            buildSearchResult: (context, path, property) =>
                ExpandableSearchResult<String>(
                  path: path,
                  property: property,
                  buildValue: (context, value, {required isExpanded}) =>
                      SettingPropertyChoiceValue(
                        path: path,
                        choices: workspaceDisplayModeChoices,
                        defaultValue: workspaceDisplayModeFallback.name,
                        label: workspaceDisplayModeLabel,
                      ),
                  buildEditor: (context, {required isExpanded}) =>
                      SettingPropertyChoiceEditor(
                        path: path,
                        property: property,
                        choices: workspaceDisplayModeChoices,
                        defaultValue: workspaceDisplayModeFallback.name,
                        label: workspaceDisplayModeLabel,
                      ),
                ),
          ),
        },
      ),
    };
  }

  void updateProperty(String path, dynamic newValue) {
    final monitorPath = parseMonitorSettingPath(path);
    if (monitorPath != null) {
      return ref
          .read(monitorSettingStateProvider(monitorPath.monitor).notifier)
          .updateByPath(monitorPath.property, newValue);
    }
    final parts = path.split('.');

    final defaultJson = ref.read(defaultSettingsJsonProvider);
    final json = ref.read(configuredSettingsJsonProvider);
    final configDirectory = ref.read(configDirectoryProvider);

    var currentMap = json;
    var defaultCurrentMap = defaultJson;

    for (var i = 0; i < parts.length - 1; i++) {
      final key = parts[i];
      if (!currentMap.containsKey(key) || currentMap[key] is! Map) {
        currentMap[key] = <String, dynamic>{};
      }
      currentMap = currentMap[key] as Map<String, dynamic>;

      if (!defaultCurrentMap.containsKey(key) ||
          defaultCurrentMap[key] is! Map) {
        throw Exception('Invalid path: $path');
      }
      defaultCurrentMap = defaultCurrentMap[key] as Map<String, dynamic>;
    }

    final lastKey = parts.last;
    final defaultValue = defaultCurrentMap[lastKey];

    // A list-valued setting is compared structurally: `==` on a `List` is
    // identity, so an unchanged list would otherwise be written as a redundant
    // override.
    final isDefault =
        newValue == null ||
        const DeepCollectionEquality().equals(newValue, defaultValue);
    if (isDefault) {
      currentMap.remove(lastKey);
    } else {
      currentMap[lastKey] = newValue;
    }

    // Clean currentMap removing any nested map without any property
    void cleanMap(Map<String, dynamic> map) {
      map.removeWhere((key, value) {
        if (value is Map) {
          cleanMap(value as Map<String, dynamic>);
          return value.isEmpty;
        }
        return false;
      });
    }

    cleanMap(json);

    // Write the updated JSON back to the file with indentation
    const encoder = JsonEncoder.withIndent('  ');
    writeFileAtomically(
      '${configDirectory.path}/settings.json',
      encoder.convert(json),
    );
    ref.read(configuredSettingsJsonProvider.notifier).publish(json);
  }
}

/// The fractional-scale description of [monitor], with the scales that suit
/// its current resolution: those that divide it exactly, and the one
/// recommended for its pixel density (see `scale_recommendation.dart`).
String _fractionalScaleDescription(AppLocalizations l10n, Monitor monitor) {
  final resolution = monitor.currentMode?.size;
  if (resolution == null || resolution.isEmpty) {
    return l10n.fractionalScaleDescription;
  }
  final separator = NumberFormat.decimalPattern(
    l10n.localeName,
  ).symbols.DECIMAL_SEP;
  String format(double scale) => formatScale(scale, separator);
  final lines = [
    l10n.fractionalScaleDescription,
    l10n.fractionalScaleExactValues(
      '${resolution.width.round()} × ${resolution.height.round()}',
      exactScales(resolution).map(format).join(', '),
    ),
  ];
  final recommended = recommendedScale(
    resolution,
    monitor.physicalProperties.size,
    builtIn: isBuiltInConnector(monitor.name),
  );
  if (recommended != null) {
    lines.add(l10n.fractionalScaleRecommended(format(recommended)));
  }
  return lines.join('\n');
}

/// A pointer setting picked among [choices], [defaultValue] when unset.
SettingProperty<String> _choiceProperty({
  required String name,
  required String description,
  required List<String> choices,
  required ChoiceLabel label,
  String defaultValue = 'default',
}) => SettingProperty<String>(
  name: name,
  description: description,
  buildSearchResult: (context, path, property) =>
      ExpandableSearchResult<String>(
        path: path,
        property: property,
        buildValue: (context, value, {required isExpanded}) =>
            SettingPropertyChoiceValue(
              path: path,
              choices: choices,
              defaultValue: defaultValue,
              label: label,
            ),
        buildEditor: (context, {required isExpanded}) =>
            SettingPropertyChoiceEditor(
              path: path,
              property: property,
              choices: choices,
              defaultValue: defaultValue,
              label: label,
            ),
      ),
);
