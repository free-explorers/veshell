# Veshell - Specifications

This is Veshell technical specifications for high level components

## Service boundary

Freedesktop D-Bus services (the xdg-desktop-portal backend, the notifications
server, the system tray's StatusNotifierWatcher, screensaver inhibition) are
owned by the Rust compositor: it claims the well-known names, serves the
interfaces and emits the signals. The Dart shell
owns state and interaction — routing, persistence and UI. Rust forwards accepted
calls over the platform channel and completes the D-Bus reply from the shell's
answer. Each service specification records its exact split.

## Components

- [Display](/specifications/display.md)
  - [Renderer](/specifications/renderer.md)
  - [Multi-GPU](/specifications/multi_gpu.md)
  - [Night Light](/specifications/night_light.md)
  - [Monitor](/specifications/monitor.md)
    - [Screen](/specifications/screen.md)
      - [ScreenPanel](/specifications/screen_panel.md)
      - [Workspace](/specifications/workspace.md)
        - [WorkspacePanel](/specifications/workspace_panel.md)
        - [Tileable](/specifications/tileable.md) ( [PersistentWindow](/specifications/persistent_window.md), [PersistentApplicationLauncher](/specifications/persistent_application_launcher.md) )
          - [NativeApplication](/specifications/native_application.md) ( [Files](/specifications/file_explorer.md), [Terminal](/specifications/terminal.md), [Browser](/specifications/browser.md) )
      - [Overview](/specifications/overview.md)
        - [EphemeralApplicationLauncher](/specifications/ephemeral_application_launcher.md)
        - [EphemeralWindow](/specifications/ephemeral_window.md)
        - [FileExplorer](/specifications/file_explorer.md)
- [WindowManager](/specifications/window_manager.md)
  - [Floating window](/specifications/floating_window.md)
  - [Gaming mode](/specifications/gaming_mode.md)
  - [Surface pacing](/specifications/surface_pacing.md)
- [Keyboard](/specifications/keyboard.md)
- [Gamepad](/specifications/gamepad.md)
- [Touchscreen](/specifications/touch.md)
- [Clipboard](/specifications/clipboard.md)
- [Lock screen](/specifications/lock_screen.md)
- [Navigation and actions](/specifications/navigation.md)
  - [Tile grab](/specifications/tile_grab.md)
- [Environment variables](/specifications/environment_variables.md)
- [Build identity and version reporting](/specifications/build_identity.md)
- [Notification](/specifications/notification.md)
- [SystemNotification](/specifications/system_notification.md)
- [MediaPlayer](/specifications/media_player.md)
- [Network](/specifications/network.md)
- [Audio](/specifications/audio.md)
- [SystemTray](/specifications/system_tray.md)
- [Monitoring](/specifications/monitoring.md)
- [StateManager](/specifications/state_manager.md)

## Developer tooling

- [Veshell probe](/specifications/veshell_probe.md): see, measure, drive and
  verify a running Veshell
