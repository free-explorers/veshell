import 'dart:async';
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/capture/provider/private_tiles_reporter.dart';
import 'package:shell/capture/provider/screen_cast_consent.dart';
import 'package:shell/capture/provider/screen_cast_indicator.dart';
import 'package:shell/capture/provider/screenshot_prompt.dart';
import 'package:shell/capture/util/veshell_binding.dart';
import 'package:shell/default_applications/provider/default_applications.dart';
import 'package:shell/default_applications/provider/open_requests.dart';
import 'package:shell/dev_tools/probe/probe_service.dart';
import 'package:shell/file_chooser/provider/file_chooser_request.dart';
import 'package:shell/gamepad/provider/gamepad_navigation.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/meta_window/provider/meta_window_manager.dart';
import 'package:shell/monitor/provider/connected_monitor_list.dart';
import 'package:shell/monitor/provider/monitor_manager.dart';
import 'package:shell/monitor/provider/platform_focused_view.dart';
import 'package:shell/monitor/widget/monitor.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/notification/provider/notification_manager.dart';
import 'package:shell/notification/provider/notification_read_tracker.dart';
import 'package:shell/notification/provider/system_notification_manager.dart';
import 'package:shell/overview/helm/control_panel/display/provider/display_brightness.dart';
import 'package:shell/overview/helm/control_panel/display/provider/night_light_state.dart';
import 'package:shell/overview/helm/monitoring_panel/cpu_monitoring/provider/cpu_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/disk_activity.dart';
import 'package:shell/overview/helm/monitoring_panel/gpu_monitoring/provider/gpu_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/memory_monitoring/provider/memory_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/network_monitoring/provider/network_stats.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/battery_notification.dart';
import 'package:shell/overview/helm/monitoring_panel/power_management/provider/upower_client.dart';
import 'package:shell/overview/widget/overview_swipe.dart';
import 'package:shell/platform/model/request/get_environment_variables/get_environment_variables.serializable.dart';
import 'package:shell/platform/model/request/get_monitor_layout/get_monitor_layout.serializable.dart';
import 'package:shell/platform/model/request/shell_ready/shell_ready.serializable.dart';
import 'package:shell/platform/provider/environment_variables.dart';
import 'package:shell/platform/provider/platform_manager.dart';
import 'package:shell/polkit/provider/authentication_agent.dart';
import 'package:shell/screen/provider/hidden_applications_notice.dart';
import 'package:shell/screen/provider/screen_manager.dart';
import 'package:shell/settings/provider/state/animation_speed_setting.dart';
import 'package:shell/shared/provider/persistent_storage_state.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_server_info.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_sink_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_list.dart';
import 'package:shell/shared/util/logger.dart';
import 'package:shell/status_bar/provider/active_keyboard_layout.dart';
import 'package:shell/systemd/provider/session_guard.dart';
import 'package:shell/wayland/provider/surface.manager.dart';
import 'package:shell/wayland/provider/surface_visibility_reporter.dart';
import 'package:shell/window/provider/resume_context_recorder.dart';
import 'package:shell/window/provider/window_manager/matching_engine.dart';
import 'package:shell/window/provider/window_manager/window_manager.dart';

void main() async {
  configureLogs();
  // Widget/framework errors otherwise only paint the red error box and never
  // reach the compositor log, which made a focus-tree crash invisible.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    flutterLog.severe(
      'FlutterError: ${details.exceptionAsString()}'
      '${details.context == null ? '' : ' (${details.context})'}',
      details.exception,
      details.stack,
    );
  };
  // debugRepaintRainbowEnabled = true;
  // debugPrintGestureArenaDiagnostics = true;
  VeshellBinding();
  // Before the first private tile is shown.
  unawaited(PrivateTiles.connect());

  // App-icon availability is bounded by these two caches, and both outlive any
  // widget or provider, so an icon that scrolled out of view is re-shown from
  // the cache instead of being decoded again:
  //  - Flutter's global `ImageCache` holds decoded raster frames, keyed by
  //    `ResizeImage(FileImage, width: bucket)`.
  //  - flutter_svg's cache holds the compiled form of each SVG.
  // A launcher can show a few hundred icons, which churns the default
  // 100-entry SVG cache, so raise it to cover a full grid.
  PaintingBinding.instance.imageCache
    ..maximumSize = 1000
    ..maximumSizeBytes = 100 << 20; // 100 MiB
  svg.cache.maximumSize = 512;

  FocusManager.instance.addListener(() {
    focusLog.info(
      'FocusManager.instance.primaryFocus ${FocusManager.instance.primaryFocus}',
    );
  });
  runWidget(
    ProviderScope(
      overrides: [
        veshellLanguagePreferenceProvider.overrideWith(
          configuredVeshellLanguagePreference,
        ),
      ],
      child: _EagerInitialization(child: Veshell(key: globalVeshellKey)),
    ),
  );
}

final GlobalKey<State<StatefulWidget>> globalVeshellKey = GlobalKey();

class Veshell extends ConsumerStatefulWidget {
  const Veshell({super.key});

  @override
  ConsumerState<Veshell> createState() => _VeshellState();
}

class _VeshellState extends ConsumerState<Veshell> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // One knob for every animation of the shell (see `theme.animationSpeed`).
    ref.listenManual(
      animationSpeedSettingProvider,
      (_, speed) => timeDilation = timeDilationForAnimationSpeed(speed),
      fireImmediately: true,
    );

    // What the native applications need while the shell runs.
    for (final app in nativeApplications) {
      app.start(ref);
    }

    // `veshell-probe`'s service extensions; registers nothing in release
    // builds.
    registerProbeExtensions(ProviderScope.containerOf(context, listen: false));

    // Listen before the compositor, told the shell is ready, reports the
    // active keyboard layout, the brightness and Night Light (the Helm's
    // Display card is built long after).
    ref
      ..read(activeKeyboardLayoutProvider)
      ..read(displayBrightnessProvider)
      ..read(nightLightStateProvider);

    ref.read(platformManagerProvider.notifier)
      ..request(
        GetEnvironmentVariablesRequest(
          message: GetEnvironmentVariablesMessage(),
        ),
      )
      ..request(GetMonitorLayoutRequest(message: GetMonitorLayoutMessage()))
      ..request(const ShellReadyRequest());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    print('didChangeMetrics');
    setState(() {});
  }

  /// The compositor is the single source of truth for which monitor holds the
  /// keyboard. Platform view focus follows clicks (and keyboard view
  /// transitions), and the pointer only when the focus follows it; record it so `focusedScreenProvider`
  /// derives from it.
  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state != ViewFocusState.focused) {
      return;
    }
    ref.read(platformFocusedViewIdProvider.notifier).set(event.viewId);
  }

  @override
  Widget build(BuildContext context) {
    final views = RendererBinding.instance.platformDispatcher.views
        .where(
          (view) =>
              view != RendererBinding.instance.platformDispatcher.implicitView,
        )
        .toList();
    print('views: $views');

    return OverviewSwipeGesture(
      child: ViewCollection(
        views: views
            .map(
              (view) => View(
                view: view,
                // `MonitorWidget` owns the shortcut manager: it lives inside
                // the monitor's `MaterialApp` so the shell's chords beat the
                // framework's default shortcuts (see `MonitorWidget`).
                child: MonitorWidget(viewId: view.viewId),
              ),
            )
            .toList(),
      ),
    );
  }
}

class _EagerInitialization extends ConsumerWidget {
  const _EagerInitialization({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Eagerly initialize providers by watching them.
    // By using "watch", the provider will stay alive and not be disposed.
    final results = [
      ref.watch(persistentStorageStateProvider),
      ref.watch(pulseClientProvider),
      ref.watch(pulseServerInfoProvider),
      ref.watch(pulseSinkListProvider),
      ref.watch(pulseSourceListProvider),
      ref.watch(upowerClientProvider),
    ];

    // Keep the monitor registry (and its hotplug reconcile listener) alive from
    // startup, even before any screen UI mounts. Prime the system monitors too,
    // so their graphs describe the recent past before the overview is first
    // opened; `listen` rather than `watch` so a sample does not rebuild the app
    // root (the providers are keep-alive).
    ref
      ..watch(connectedMonitorListProvider)
      ..watch(monitorManagerProvider)
      ..listen(cpuStatsStateProvider, (_, _) {})
      ..listen(memoryStatsStateProvider, (_, _) {})
      ..listen(gpuStatsStateProvider, (_, _) {})
      ..listen(networkStatsStateProvider, (_, _) {})
      ..listen(diskActivityProvider, (_, _) {})
      // Tell the compositor which windows are on screen from the first frame.
      ..listen(surfaceVisibilityReporterProvider, (_, _) {})
      // And what captures hide.
      ..listen(privateTilesReporterProvider, (_, _) {});

    // Handle error states and loading states
    if (results.any((element) => element.isLoading)) {
      return InitializationStatus(
        asyncValue: const AsyncLoading(),
        child: child,
      );
    } else if (results.any((element) => element.hasError)) {
      return InitializationStatus(
        asyncValue: AsyncError(Error(), StackTrace.current),
        child: child,
      );
    }

    ref
      ..watch(platformManagerProvider)
      ..watch(environmentVariablesProvider)
      ..watch(surfaceManagerProvider)
      ..watch(screenManagerProvider)
      ..watch(windowManagerProvider)
      ..watch(metaWindowManagerProvider)
      ..watch(sessionGuardProvider)
      ..watch(resumeContextRecorderProvider)
      ..watch(polkitAuthenticationAgentStateProvider)
      ..watch(matchingEngineProvider)
      ..watch(notificationManagerProvider)
      ..watch(notificationReadTrackerProvider)
      // System notifications (volume/brightness/battery) subscribe to platform
      // events and UPower at startup, so an alert raised before the shell is
      // first interacted with is not missed.
      ..listen(systemNotificationManagerProvider, (_, _) {})
      // The gamepad drives navigation from the first frame, before any
      // widget asks for it.
      ..listen(gamepadNavigationProvider, (_, _) {})
      // Links and folders other applications open.
      ..listen(mimeAppsWriterProvider, (_, _) {})
      ..listen(openRequestsProvider, (_, _) {})
      ..listen(batteryNotificationProvider, (_, _) {})
      ..listen(hiddenApplicationsNoticeProvider, (_, _) {})
      // Capture consent/prompt/indicator subscribe at shell start so a
      // portal flow is never dropped while a view is being rebuilt.
      ..watch(screenCastConsentProvider)
      ..watch(screenCastIndicatorProvider)
      ..watch(screenCastRecordingTargetsProvider)
      ..watch(screenshotPromptProvider)
      ..watch(fileChooserRequestProvider);

    return InitializationStatus(
      asyncValue: const AsyncData(true),
      child: child,
    );
  }
}

class InitializationStatus extends InheritedWidget {
  const InitializationStatus({
    required this.asyncValue,
    required super.child,
    super.key,
  });

  final AsyncValue<bool> asyncValue;

  static AsyncValue<bool> of(BuildContext context) {
    final provider = context
        .dependOnInheritedWidgetOfExactType<InitializationStatus>();
    if (provider == null) {
      throw FlutterError('InitializationStatus not found in the widget tree');
    }
    return provider.asyncValue;
  }

  @override
  bool updateShouldNotify(InitializationStatus oldWidget) =>
      asyncValue != oldWidget.asyncValue;
}
