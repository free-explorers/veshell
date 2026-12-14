use crate::backend::Backend;
use crate::state::State;
use calloop_notify::notify::{RecursiveMode, Watcher};
use calloop_notify::NotifySource;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use smithay::input::keyboard::XkbConfig;
use smithay::output::Mode;
use smithay::reexports::calloop::LoopHandle;
use smithay::utils::{Logical, Physical, Point, Size, Transform};
use std::collections::HashMap;
use std::fs::File;
use std::path::Path;
use tracing::info;

mod calloop_notify;

type SettingsCallback<BackendData> = fn(&mut State<BackendData>);
type MonitorSettingsCallback<BackendData> = fn(&mut State<BackendData>, &str);

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KeyboardSettings {
    pub layout: String,
    /// The key that acts as Super, trading places with the left Super key.
    #[serde(default, deserialize_with = "deserialize_super_key")]
    pub super_key: SuperKey,
    /// What the Caps Lock key does, implemented as an xkb option.
    #[serde(default, deserialize_with = "deserialize_caps_lock_behavior")]
    pub caps_lock: CapsLockBehavior,
    /// The key that starts a compose sequence, implemented as an xkb option.
    #[serde(default, deserialize_with = "deserialize_compose_key")]
    pub compose_key: ComposeKey,
    /// Further xkb options, in xkb-native names (`grp:alt_shift_toggle`).
    #[serde(default, deserialize_with = "deserialize_xkb_options")]
    pub options: Vec<String>,
    /// Whether holding a key repeats it.
    #[serde(default = "default_keyboard_repeat")]
    pub repeat: bool,
    /// Milliseconds a key must be held before repeating starts.
    #[serde(
        default = "default_keyboard_repeat_delay_ms",
        deserialize_with = "deserialize_u64_saturating"
    )]
    pub repeat_delay_ms: u64,
    /// Repeats per second while a key is held. `0` disables repeating.
    #[serde(
        default = "default_keyboard_repeat_rate",
        deserialize_with = "deserialize_u64_saturating"
    )]
    pub repeat_rate: u64,
}

impl KeyboardSettings {
    /// The repeat rate to advertise and run, honouring the on/off switch.
    ///
    /// A disabled repeat is a rate of `0` — the `wl_keyboard.repeat_info`
    /// convention — which also turns off the shell's own repeater.
    pub fn effective_repeat_rate(&self) -> u64 {
        if self.repeat {
            self.repeat_rate
        } else {
            0
        }
    }

    /// The keymap the seat is compiled with, both when it is created and when
    /// the settings change, so the shell and clients share one keymap.
    pub fn xkb_config(&self) -> XkbConfig<'_> {
        XkbConfig {
            layout: &self.layout,
            options: self.xkb_options(),
            ..XkbConfig::default()
        }
    }

    /// The comma-separated xkb option list the seat keymap is compiled with:
    /// the Caps Lock and compose options first, then [`Self::options`], each
    /// option once. `None` when no option is set.
    pub fn xkb_options(&self) -> Option<String> {
        let mut options: Vec<&str> = Vec::new();
        let curated = [self.caps_lock.xkb_option(), self.compose_key.xkb_option()];
        for option in curated
            .into_iter()
            .flatten()
            .chain(self.options.iter().map(String::as_str))
        {
            if !options.contains(&option) {
                options.push(option);
            }
        }
        (!options.is_empty()).then(|| options.join(","))
    }
}

/// The key that acts as Super: the shell's shortcuts, the overview toggle and
/// the tile grab all follow it.
///
/// The chosen key and the left Super key trade places, as an event-level
/// keycode swap applied before the keymap (see
/// `crate::keyboard::swap_super_key`): every keyboard has a left Super key, so
/// the chosen key's own role (AltGr for Right Alt) moves there rather than
/// being lost. The shell and forwarded clients both see the swap.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SuperKey {
    /// The left Super key itself: nothing is swapped.
    #[default]
    LeftSuper,
    LeftAlt,
    RightAlt,
    RightCtrl,
    CapsLock,
    Menu,
}

/// Reads a [`SuperKey`], falling back to the default for an unknown value so a
/// hand-edited `settings.json` cannot take the settings load down.
fn deserialize_super_key<'de, D>(deserializer: D) -> Result<SuperKey, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "leftAlt" => SuperKey::LeftAlt,
        "rightAlt" => SuperKey::RightAlt,
        "rightCtrl" => SuperKey::RightCtrl,
        "capsLock" => SuperKey::CapsLock,
        "menu" => SuperKey::Menu,
        _ => SuperKey::LeftSuper,
    })
}

/// What the Caps Lock key does.
///
/// Unlike [`KeyboardSettings::super_key`] — an event-level keycode swap —
/// this is applied through an xkb *option* on the seat keymap, so the remap is
/// one-way and reaches both the shell and forwarded clients.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum CapsLockBehavior {
    /// Caps Lock keeps its normal behavior.
    #[default]
    Default,
    /// Caps Lock acts as an additional Control (`ctrl:nocaps`).
    Control,
    /// Caps Lock acts as Escape (`caps:escape`).
    Escape,
    /// Caps Lock and Escape are swapped (`caps:swapescape`).
    Swapescape,
    /// Caps Lock is disabled (`caps:none`).
    Disabled,
}

impl CapsLockBehavior {
    /// The xkb option that implements this behavior, or `None` for the default.
    pub fn xkb_option(self) -> Option<&'static str> {
        match self {
            Self::Default => None,
            Self::Control => Some("ctrl:nocaps"),
            Self::Escape => Some("caps:escape"),
            Self::Swapescape => Some("caps:swapescape"),
            Self::Disabled => Some("caps:none"),
        }
    }
}

/// Reads a [`CapsLockBehavior`], falling back to the default for an unknown
/// value so a hand-edited `settings.json` cannot take the settings load down.
fn deserialize_caps_lock_behavior<'de, D>(deserializer: D) -> Result<CapsLockBehavior, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "control" => CapsLockBehavior::Control,
        "escape" => CapsLockBehavior::Escape,
        "swapescape" => CapsLockBehavior::Swapescape,
        "disabled" => CapsLockBehavior::Disabled,
        _ => CapsLockBehavior::Default,
    })
}

/// The key that starts a compose sequence (`Multi_key`), like GNOME's
/// "Compose Key" picker. Each value is one option of the xkb `compose` group.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
pub enum ComposeKey {
    /// No compose key: the default, as on GNOME and KDE.
    #[default]
    #[serde(rename = "none")]
    None,
    #[serde(rename = "ralt")]
    RightAlt,
    #[serde(rename = "lwin")]
    LeftSuper,
    #[serde(rename = "rwin")]
    RightSuper,
    #[serde(rename = "menu")]
    Menu,
    #[serde(rename = "lctrl")]
    LeftControl,
    #[serde(rename = "rctrl")]
    RightControl,
    #[serde(rename = "caps")]
    CapsLock,
    /// The `< >` key next to the left Shift on ISO keyboards.
    #[serde(rename = "102")]
    LessGreater,
    #[serde(rename = "prsc")]
    PrintScreen,
    #[serde(rename = "sclk")]
    ScrollLock,
    #[serde(rename = "paus")]
    Pause,
    #[serde(rename = "ins")]
    Insert,
}

impl ComposeKey {
    const ALL: [Self; 13] = [
        Self::None,
        Self::RightAlt,
        Self::LeftSuper,
        Self::RightSuper,
        Self::Menu,
        Self::LeftControl,
        Self::RightControl,
        Self::CapsLock,
        Self::LessGreater,
        Self::PrintScreen,
        Self::ScrollLock,
        Self::Pause,
        Self::Insert,
    ];

    /// The settings value, which is also the key name in the xkb option.
    fn name(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::RightAlt => "ralt",
            Self::LeftSuper => "lwin",
            Self::RightSuper => "rwin",
            Self::Menu => "menu",
            Self::LeftControl => "lctrl",
            Self::RightControl => "rctrl",
            Self::CapsLock => "caps",
            Self::LessGreater => "102",
            Self::PrintScreen => "prsc",
            Self::ScrollLock => "sclk",
            Self::Pause => "paus",
            Self::Insert => "ins",
        }
    }

    /// The xkb option that implements this key, or `None` when unset.
    pub fn xkb_option(self) -> Option<&'static str> {
        match self {
            Self::None => None,
            Self::RightAlt => Some("compose:ralt"),
            Self::LeftSuper => Some("compose:lwin"),
            Self::RightSuper => Some("compose:rwin"),
            Self::Menu => Some("compose:menu"),
            Self::LeftControl => Some("compose:lctrl"),
            Self::RightControl => Some("compose:rctrl"),
            Self::CapsLock => Some("compose:caps"),
            Self::LessGreater => Some("compose:102"),
            Self::PrintScreen => Some("compose:prsc"),
            Self::ScrollLock => Some("compose:sclk"),
            Self::Pause => Some("compose:paus"),
            Self::Insert => Some("compose:ins"),
        }
    }
}

/// Reads a [`ComposeKey`], falling back to none for an unknown value so a
/// hand-edited `settings.json` cannot take the settings load down.
fn deserialize_compose_key<'de, D>(deserializer: D) -> Result<ComposeKey, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?.unwrap_or_default();
    Ok(ComposeKey::ALL
        .into_iter()
        .find(|key| key.name() == value)
        .unwrap_or_default())
}

/// Whether `option` looks like an xkb option name (`group:name`), so a
/// malformed entry never reaches the keymap compiler.
fn is_xkb_option_name(option: &str) -> bool {
    let Some((group, name)) = option.split_once(':') else {
        return false;
    };
    let valid = |part: &str| {
        !part.is_empty()
            && part
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '+' | '.'))
    };
    valid(group) && valid(name)
}

/// Reads the extra xkb options: a list of option names, or the xkb-native
/// comma-separated string. Malformed entries are dropped instead of failing
/// the settings load.
fn deserialize_xkb_options<'de, D>(deserializer: D) -> Result<Vec<String>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let entries: Vec<String> = match Value::deserialize(deserializer)? {
        Value::String(list) => list.split(',').map(str::to_owned).collect(),
        Value::Array(items) => items
            .into_iter()
            .filter_map(|item| item.as_str().map(str::to_owned))
            .collect(),
        _ => Vec::new(),
    };
    Ok(entries
        .into_iter()
        .map(|entry| entry.trim().to_owned())
        .filter(|entry| is_xkb_option_name(entry))
        .collect())
}

/// Reads a non-negative integer, clamping negative values to `0`.
///
/// The settings UI's number field can produce a negative value; a raw `u64`
/// would otherwise fail deserialization and take the whole settings load (and
/// the compositor) down with it.
fn deserialize_u64_saturating<'de, D>(deserializer: D) -> Result<u64, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Ok(i64::deserialize(deserializer)?.max(0) as u64)
}

fn deserialize_u32_saturating<'de, D>(deserializer: D) -> Result<u32, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Ok(i64::deserialize(deserializer)?.clamp(0, i64::from(u32::MAX)) as u32)
}

/// A string where `null` means unset, so a cleared value cannot fail the
/// whole settings file.
fn deserialize_string_or_null<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Ok(Option::<String>::deserialize(deserializer)?.unwrap_or_default())
}

fn default_keyboard_repeat() -> bool {
    true
}

fn default_keyboard_repeat_delay_ms() -> u64 {
    500
}

fn default_keyboard_repeat_rate() -> u64 {
    30
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MouseAndTouchpadSettings {
    /// Reverse the scroll direction on mice.
    ///
    /// Defaults off, matching libinput, GNOME, Windows and KDE: a mouse wheel
    /// scrolls content in the traditional direction.
    #[serde(default)]
    pub mouse_natural_scrolling: bool,
    /// Reverse the two-finger scroll direction on touchpads.
    ///
    /// Defaults on, matching GNOME and libinput's Apple-touchpad default.
    #[serde(default = "default_touchpad_natural_scrolling")]
    pub touchpad_natural_scrolling: bool,
    /// Multiplier applied to the mouse wheel's scroll distance. `1.0` is the
    /// neutral default.
    ///
    /// The shell turns it into `DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT` logical
    /// pixels per detent and forwards the same factor to client apps (whose
    /// scroll units are toolkit-relative, so only a factor can reach them).
    /// This mirrors the `scroll_factor` knobs in KWin, Hyprland and labwc.
    #[serde(default = "default_wheel_scroll_factor")]
    pub wheel_scroll_factor: f64,
    /// Multiplier applied to the touchpad's scroll distance, for the shell and
    /// client apps alike. `1.0` is the neutral default; libinput has none.
    #[serde(default = "default_touchpad_scroll_factor")]
    pub touchpad_scroll_factor: f64,
    /// When touchpads are used.
    #[serde(default, deserialize_with = "deserialize_touchpad_enabled")]
    pub touchpad_enabled: TouchpadEnabled,
    /// libinput pointer acceleration profile for mice.
    #[serde(default, deserialize_with = "deserialize_acceleration_profile")]
    pub mouse_acceleration_profile: AccelerationProfile,
    /// libinput pointer acceleration profile for touchpads.
    #[serde(default, deserialize_with = "deserialize_acceleration_profile")]
    pub touchpad_acceleration_profile: AccelerationProfile,
    /// Tap-to-click on touchpads.
    ///
    /// Defaults on, matching libinput on most modern touchpads and GNOME's
    /// default for tap-capable pads. The compositor used to force it on with
    /// no way to turn it off.
    #[serde(default = "default_touchpad_tap_to_click")]
    pub touchpad_tap_to_click: bool,
    /// Touching again after a tap and moving drags. Only while tapping clicks.
    ///
    /// Defaults on, like libinput and GNOME.
    #[serde(default = "default_touchpad_tap_and_drag")]
    pub touchpad_tap_and_drag: bool,
    /// A tap and drag goes on when the finger briefly leaves the touchpad.
    ///
    /// Defaults off, like libinput and GNOME.
    #[serde(default)]
    pub touchpad_drag_lock: bool,
    /// What makes a press of the touchpad a right or middle click.
    #[serde(default, deserialize_with = "deserialize_click_method")]
    pub touchpad_click_method: ClickMethod,
    /// Ignore touchpad input while typing (libinput disable-while-typing).
    ///
    /// Defaults on, like libinput and GNOME.
    #[serde(default = "default_touchpad_disable_while_typing")]
    pub touchpad_disable_while_typing: bool,
    /// libinput pointer speed for mice, from -1.0 (slowest) to 1.0 (fastest).
    /// `0.0` is the device's default.
    #[serde(default)]
    pub mouse_speed: f64,
    /// libinput pointer speed for touchpads, from -1.0 to 1.0. `0.0` is the
    /// device's default.
    #[serde(default)]
    pub touchpad_speed: f64,
}

fn default_touchpad_natural_scrolling() -> bool {
    true
}

fn default_touchpad_tap_to_click() -> bool {
    true
}

fn default_touchpad_tap_and_drag() -> bool {
    true
}

fn default_touchpad_scroll_factor() -> f64 {
    1.0
}

fn default_touchpad_disable_while_typing() -> bool {
    true
}

/// When touchpads are used, like the `send-events` key of GNOME and the
/// `events` option of Sway.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum TouchpadEnabled {
    #[default]
    Always,
    /// Only while no mouse is connected.
    WithoutMouse,
    Never,
}

/// Reads a [`TouchpadEnabled`], falling back to the default for an unknown
/// value so a hand-edited `settings.json` cannot take the settings load down.
fn deserialize_touchpad_enabled<'de, D>(deserializer: D) -> Result<TouchpadEnabled, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(match value.as_deref() {
        Some("withoutMouse") => TouchpadEnabled::WithoutMouse,
        Some("never") => TouchpadEnabled::Never,
        _ => TouchpadEnabled::Always,
    })
}

/// How libinput turns device movement into pointer movement, like the
/// `accel-profile` key of GNOME and the `accel_profile` option of Hyprland
/// and Sway.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum AccelerationProfile {
    /// The device's own libinput default (adaptive for most devices).
    #[default]
    Default,
    /// Acceleration grows with the speed of the movement.
    Adaptive,
    /// A constant factor regardless of speed: no acceleration curve, as
    /// usually preferred for games.
    Flat,
}

/// What makes a press of a touchpad without separate buttons a right or middle
/// click, like the `click-method` key of GNOME and the `click_method` option
/// of Sway.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum ClickMethod {
    /// The device's own libinput default (areas for most touchpads).
    #[default]
    Default,
    /// The place pressed: the bottom right corner is a right click, the bottom
    /// middle a middle click.
    Areas,
    /// The number of fingers: two are a right click, three a middle click.
    Fingers,
}

/// Reads a [`ClickMethod`], falling back to the default for an unknown value
/// so a hand-edited `settings.json` cannot take the settings load down.
fn deserialize_click_method<'de, D>(deserializer: D) -> Result<ClickMethod, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(match value.as_deref() {
        Some("areas") => ClickMethod::Areas,
        Some("fingers") => ClickMethod::Fingers,
        _ => ClickMethod::Default,
    })
}

/// Reads an [`AccelerationProfile`], falling back to the default for an
/// unknown value so a hand-edited `settings.json` cannot take the settings
/// load down.
fn deserialize_acceleration_profile<'de, D>(
    deserializer: D,
) -> Result<AccelerationProfile, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(match value.as_deref() {
        Some("adaptive") => AccelerationProfile::Adaptive,
        Some("flat") => AccelerationProfile::Flat,
        _ => AccelerationProfile::Default,
    })
}

/// Shipped default for the shell's wheel step, in logical pixels per detent.
///
/// 53 is GTK+'s wheel step (copied by Chromium's X11 code and Flutter's GTK
/// embedder). `mouseAndTouchpad.wheelScrollFactor` scales it.
pub const DEFAULT_WHEEL_SCROLL_PIXELS_PER_DETENT: u32 = 53;

fn default_wheel_scroll_factor() -> f64 {
    1.0
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeSettings {
    color: String,
    /// Kept optional: the packaged defaults no longer hardcode a theme, and the
    /// shell resolves the best installed one at launch.
    #[serde(default)]
    pub gtk_theme: String,
    #[serde(default)]
    pub icon_theme: String,
    /// Xcursor theme name. Empty keeps the session's `XCURSOR_THEME`.
    #[serde(default, deserialize_with = "deserialize_string_or_null")]
    pub cursor_theme: String,
    /// Nominal cursor size in logical pixels. `0` keeps the session's
    /// `XCURSOR_SIZE`.
    #[serde(default, deserialize_with = "deserialize_u32_saturating")]
    pub cursor_size: u32,
}

/// The `display` settings: what applies to every output. Each monitor's own
/// geometry lives in `monitor/<connector>.json` (see
/// [`SettingsManager::get_monitor_configuration`]).
#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct DisplaySettings {
    /// Multisampling of the shell's rendering.
    #[serde(deserialize_with = "deserialize_antialiasing")]
    pub antialiasing: Antialiasing,
    pub night_light: NightLightSettings,
}

/// How much the shell's rendering is multisampled: what smooths the edges
/// that are not analytically antialiased (clips, paths, charts). See
/// `GlesFramebufferImporter`.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Antialiasing {
    /// 4x on a dedicated GPU, 2x on an integrated one, off when rendering
    /// in software.
    #[default]
    Auto,
    Off,
    #[serde(rename = "2x")]
    X2,
    #[serde(rename = "4x")]
    X4,
}

/// Reads an [`Antialiasing`], falling back to `auto` for an unknown value so a
/// hand-edited `settings.json` cannot take the settings load down.
fn deserialize_antialiasing<'de, D>(deserializer: D) -> Result<Antialiasing, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(match value.as_deref() {
        Some("off") => Antialiasing::Off,
        Some("2x") => Antialiasing::X2,
        Some("4x") => Antialiasing::X4,
        _ => Antialiasing::Auto,
    })
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
#[derive(Default)]
pub enum AutomaticPowerAction {
    Disabled,
    Suspend,
    Hibernate,
    /// Ask logind to suspend, then hibernate after its configured delay.
    #[default]
    SuspendThenHibernate,
}

fn deserialize_automatic_power_action<'de, D>(
    deserializer: D,
) -> Result<AutomaticPowerAction, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "suspend" => AutomaticPowerAction::Suspend,
        "hibernate" => AutomaticPowerAction::Hibernate,
        "suspendThenHibernate" => AutomaticPowerAction::SuspendThenHibernate,
        _ => AutomaticPowerAction::Disabled,
    })
}

/// What the hardware power button does, like `HandlePowerKey=` in
/// `logind.conf` and the power button setting of GNOME and KDE. The
/// compositor holds logind's `handle-power-key` inhibitor, so this setting is
/// the only one that applies while Veshell runs.
#[derive(Serialize, Clone, Copy, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum PowerButtonAction {
    /// The button is ignored.
    Disabled,
    Suspend,
    Hibernate,
    /// Suspend, then hibernate after logind's delay (plain suspend where
    /// logind cannot): the same default as
    /// [`IdleSettings::automatic_power_action`].
    #[default]
    SuspendThenHibernate,
    PowerOff,
}

/// Reads a [`PowerButtonAction`], falling back to the default for an unknown
/// value so a hand-edited `settings.json` cannot take the settings load down.
fn deserialize_power_button_action<'de, D>(deserializer: D) -> Result<PowerButtonAction, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(match value.as_deref() {
        Some("disabled") => PowerButtonAction::Disabled,
        Some("suspend") => PowerButtonAction::Suspend,
        Some("hibernate") => PowerButtonAction::Hibernate,
        Some("powerOff") => PowerButtonAction::PowerOff,
        _ => PowerButtonAction::SuspendThenHibernate,
    })
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct IdleSettings {
    /// Seconds of inactivity before the dim fade starts. `0` disables dimming.
    pub dim_timeout_seconds: u32,
    /// Seconds of inactivity before the outputs are powered down.
    /// `0` disables blanking.
    pub blank_timeout_seconds: u32,
    /// Fade duration in seconds, from nothing to fully black.
    pub fade_seconds: f32,
    /// Automatic power action after the machine has remained idle.
    #[serde(deserialize_with = "deserialize_automatic_power_action")]
    pub automatic_power_action: AutomaticPowerAction,
    /// Seconds idle before the automatic power action; `0` disables it.
    pub automatic_power_timeout_seconds: u32,
    /// What pressing the hardware power button does.
    #[serde(default, deserialize_with = "deserialize_power_button_action")]
    pub power_button_action: PowerButtonAction,
}
impl Default for IdleSettings {
    fn default() -> Self {
        Self {
            dim_timeout_seconds: 300,
            blank_timeout_seconds: 600,
            fade_seconds: 3.0,
            automatic_power_action: AutomaticPowerAction::default(),
            automatic_power_timeout_seconds: 600,
            power_button_action: PowerButtonAction::default(),
        }
    }
}

/// User-configured environment variables.
///
/// They are merged into the launch environment reported to the shell
/// (`get_environment_variables`), applied to the compositor's own process
/// environment so spawned children inherit them, and imported into the
/// session's systemd user manager and D-Bus activation environment (so portals,
/// xdg-autostart units and other launchers see them). The shipped default is an
/// empty map.
#[derive(Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct EnvironmentSettings {
    /// Variable names to values. Names follow `[A-Za-z_][A-Za-z0-9_]*`.
    #[serde(default)]
    pub variables: HashMap<String, String>,
}

/// Environment variables the compositor owns because they describe the live
/// session: the Wayland socket and the X11 display.
///
/// User settings must never override them — doing so would leave every launched
/// application unable to connect — so both the launch environment and the
/// compositor's own process environment keep the session-derived values.
pub const SESSION_DERIVED_ENVIRONMENT_VARIABLES: [&str; 2] = ["WAYLAND_DISPLAY", "DISPLAY"];

/// The `XDG_CURRENT_DESKTOP` advertised to applications and the session.
///
/// This stays Veshell's own name: xdg-desktop-portal picks the first
/// `${desktop}-portals.conf` it finds, and it must keep using
/// `veshell-portals.conf` rather than another desktop's configuration.
pub const CURRENT_DESKTOP: &str = "veshell";

/// The legacy `DESKTOP_SESSION` value exposed to applications.
///
/// Electron and Chromium do not query the Secret Service; they guess a keyring
/// backend from the desktop environment and only recognise a fixed list of
/// desktops. `XDG_CURRENT_DESKTOP` always takes precedence, so they fall back
/// to this variable when they see `veshell`, and `gnome` selects their
/// **libsecret** backend.
///
/// That is not a claim that the session is GNOME: libsecret is
/// provider-agnostic and talks to whatever implements
/// `org.freedesktop.secrets` — gnome-keyring, KWallet, oo7, and so on. Without
/// the hint Electron selects `unknown`/`basic_text`, and Element aborts with
/// "Your system has an unsupported keyring".
///
/// Users who need a native desktop backend instead of libsecret can override
/// `XDG_CURRENT_DESKTOP` (for example `veshell:KDE` with
/// `KDE_SESSION_VERSION=6`) in the environment-variable settings; the user
/// value wins over this built-in.
pub const LEGACY_DESKTOP_SESSION: &str = "gnome";

/// Whether `name` is a portable POSIX environment variable name
/// (`[A-Za-z_][A-Za-z0-9_]*`).
///
/// The shell validates names in its editor, but a hand-edited `settings.json`
/// bypasses it, so the compositor re-checks before forwarding a name to the
/// launch environment or to `systemd`/`dbus`.
pub fn is_valid_environment_variable_name(name: &str) -> bool {
    let mut characters = name.chars();
    match characters.next() {
        Some(first) if first == '_' || first.is_ascii_alphabetic() => {}
        _ => return false,
    }
    characters.all(|character| character == '_' || character.is_ascii_alphanumeric())
}

impl EnvironmentSettings {
    /// The valid user variable names, skipping anything malformed.
    pub fn variable_names(&self) -> impl Iterator<Item = &str> {
        self.variables
            .keys()
            .filter(|name| is_valid_environment_variable_name(name))
            .map(String::as_str)
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VeshellSettings {
    pub keyboard: KeyboardSettings,
    pub mouse_and_touchpad: MouseAndTouchpadSettings,
    pub theme: ThemeSettings,
    #[serde(default)]
    pub idle: IdleSettings,
    #[serde(default)]
    pub environment: EnvironmentSettings,
    #[serde(default)]
    pub display: DisplaySettings,
}

/// Settings that moved, as `(old path, new path)`: a user `settings.json`
/// written before the move still applies (see [`migrate_legacy_settings`]).
const MOVED_SETTINGS: &[(&[&str], &[&str])] = &[
    (&["theme", "antialiasing"], &["display", "antialiasing"]),
    (&["nightLight"], &["display", "nightLight"]),
];

/// Moves the settings of [`MOVED_SETTINGS`] in a user `settings.json` to their
/// new path. A value already at the new path wins over the old one, which is
/// then dropped; a parent object left empty is removed, since the file only
/// stores overrides. A value with no room at the new path (a parent there is
/// not an object) stays where it is. Returns whether anything changed.
fn migrate_legacy_settings(settings: &mut Value) -> bool {
    let mut changed = migrate_swap_alt_and_win(settings);
    for (old_path, new_path) in MOVED_SETTINGS {
        if !can_insert_path(settings, new_path) {
            continue;
        }
        let Some(value) = take_path(settings, old_path) else {
            continue;
        };
        changed = true;
        insert_path(settings, new_path, value);
    }
    changed
}

/// The `keyboard.swapAltAndWin` switch became one value of the
/// `keyboard.superKey` choice: `true` is `leftAlt`, `false` the default. An
/// explicit `superKey` wins. Returns whether anything changed.
fn migrate_swap_alt_and_win(settings: &mut Value) -> bool {
    const OLD: &[&str] = &["keyboard", "swapAltAndWin"];
    const NEW: &[&str] = &["keyboard", "superKey"];
    if !can_insert_path(settings, NEW) {
        return false;
    }
    let Some(swap) = take_path(settings, OLD) else {
        return false;
    };
    if swap.as_bool() == Some(true) {
        insert_path(settings, NEW, Value::String("leftAlt".to_string()));
    }
    true
}

/// Whether [`insert_path`] can reach `path`: every parent on it is an object
/// or missing.
fn can_insert_path(target: &Value, path: &[&str]) -> bool {
    let Some((first, rest)) = path.split_first() else {
        return false;
    };
    let Some(object) = target.as_object() else {
        return false;
    };
    rest.is_empty()
        || object
            .get(*first)
            .is_none_or(|child| can_insert_path(child, rest))
}

/// Puts `value` at `path`, creating the parent objects, unless a value is
/// already there.
fn insert_path(target: &mut Value, path: &[&str], value: Value) {
    let Some((first, rest)) = path.split_first() else {
        return;
    };
    let Some(object) = target.as_object_mut() else {
        return;
    };
    if rest.is_empty() {
        object.entry(first.to_string()).or_insert(value);
        return;
    }
    let child = object
        .entry(first.to_string())
        .or_insert_with(|| Value::Object(Default::default()));
    insert_path(child, rest, value);
}

/// Removes the value at `path`, and its parent objects left empty.
fn take_path(value: &mut Value, path: &[&str]) -> Option<Value> {
    let (first, rest) = path.split_first()?;
    let object = value.as_object_mut()?;
    if rest.is_empty() {
        return object.remove(*first);
    }
    let child = object.get_mut(*first)?;
    let taken = take_path(child, rest)?;
    if child.as_object().is_some_and(|child| child.is_empty()) {
        object.remove(*first);
    }
    Some(taken)
}

/// Rewrites the user's `settings.json` with [`migrate_legacy_settings`]
/// applied, so the shell, which reads the file itself, finds the moved
/// settings at their new path. Written atomically; a file that cannot be read
/// or parsed is left alone (loading it reports the problem).
fn migrate_settings_file(path: &Path) {
    let Ok(contents) = std::fs::read_to_string(path) else {
        return;
    };
    let Ok(mut settings) = serde_json::from_str::<Value>(&contents) else {
        return;
    };
    if !migrate_legacy_settings(&mut settings) {
        return;
    }
    let Ok(migrated) = serde_json::to_string_pretty(&settings) else {
        return;
    };
    let temporary = path.with_extension("json.migrating");
    let written = std::fs::write(&temporary, migrated + "\n")
        .and_then(|()| std::fs::rename(&temporary, path));
    match written {
        Ok(()) => info!("Moved settings to their new paths in {}", path.display()),
        Err(err) => {
            tracing::warn!(
                "Failed to rewrite {} with moved settings: {err}",
                path.display()
            );
            let _ = std::fs::remove_file(&temporary);
        }
    }
}

/// When Night Light turns on by itself.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum NightLightSchedule {
    /// Only the Helm toggle turns it on.
    Off,
    /// Every day from [`NightLightSettings::from`] to [`NightLightSettings::to`].
    Manual,
    /// Every day from sunset to sunrise at the time zone's location: the
    /// default, so Night Light works out of the box.
    #[default]
    SunsetToSunrise,
}

/// Night Light: warms the outputs' colour temperature, on a daily schedule or
/// from the Helm toggle. See `docs/specifications/night_light.md`.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct NightLightSettings {
    #[serde(deserialize_with = "deserialize_night_light_schedule")]
    pub schedule: NightLightSchedule,
    /// Start of the daily window, in minutes after midnight (`HH:MM` on disk).
    #[serde(
        serialize_with = "serialize_time_of_day",
        deserialize_with = "deserialize_night_light_from"
    )]
    pub from: u16,
    /// End of the daily window, in minutes after midnight (`HH:MM` on disk).
    #[serde(
        serialize_with = "serialize_time_of_day",
        deserialize_with = "deserialize_night_light_to"
    )]
    pub to: u16,
    /// The warm colour temperature, in kelvin.
    #[serde(deserialize_with = "deserialize_night_light_temperature")]
    pub temperature: u32,
}

const NIGHT_LIGHT_DEFAULT_FROM: u16 = 20 * 60;
const NIGHT_LIGHT_DEFAULT_TO: u16 = 6 * 60;
const NIGHT_LIGHT_DEFAULT_TEMPERATURE: u32 = 2700;

impl Default for NightLightSettings {
    fn default() -> Self {
        Self {
            schedule: NightLightSchedule::default(),
            from: NIGHT_LIGHT_DEFAULT_FROM,
            to: NIGHT_LIGHT_DEFAULT_TO,
            temperature: NIGHT_LIGHT_DEFAULT_TEMPERATURE,
        }
    }
}

fn serialize_time_of_day<S>(minutes: &u16, serializer: S) -> Result<S::Ok, S::Error>
where
    S: serde::Serializer,
{
    serializer.serialize_str(&crate::night_light::schedule::format_time(*minutes))
}

/// Reads a `HH:MM` time, falling back to `fallback` for a malformed value so a
/// hand-edited `settings.json` cannot take the settings load down.
fn deserialize_time_of_day<'de, D>(deserializer: D, fallback: u16) -> Result<u16, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<Value>::deserialize(deserializer)?;
    Ok(value
        .as_ref()
        .and_then(Value::as_str)
        .and_then(crate::night_light::schedule::parse_time)
        .unwrap_or(fallback))
}

fn deserialize_night_light_from<'de, D>(deserializer: D) -> Result<u16, D::Error>
where
    D: serde::Deserializer<'de>,
{
    deserialize_time_of_day(deserializer, NIGHT_LIGHT_DEFAULT_FROM)
}

fn deserialize_night_light_to<'de, D>(deserializer: D) -> Result<u16, D::Error>
where
    D: serde::Deserializer<'de>,
{
    deserialize_time_of_day(deserializer, NIGHT_LIGHT_DEFAULT_TO)
}

/// Reads the schedule, falling back to the default (sunset to sunrise) for an
/// unknown value.
fn deserialize_night_light_schedule<'de, D>(deserializer: D) -> Result<NightLightSchedule, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<Value>::deserialize(deserializer)?;
    Ok(match value.as_ref().and_then(Value::as_str) {
        Some("off") => NightLightSchedule::Off,
        Some("manual") => NightLightSchedule::Manual,
        _ => NightLightSchedule::SunsetToSunrise,
    })
}

/// Reads the temperature, clamped to what the conversion supports; a
/// malformed value falls back to the default.
fn deserialize_night_light_temperature<'de, D>(deserializer: D) -> Result<u32, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<Value>::deserialize(deserializer)?;
    Ok(value
        .as_ref()
        .and_then(Value::as_f64)
        .filter(|kelvin| kelvin.is_finite())
        .map(|kelvin| {
            kelvin.clamp(
                crate::night_light::temperature::MIN_KELVIN,
                crate::night_light::temperature::NEUTRAL_KELVIN,
            ) as u32
        })
        .unwrap_or(NIGHT_LIGHT_DEFAULT_TEMPERATURE))
}
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MonitorResolution {
    /// horizontal coordinate
    pub width: i32,
    /// vertical coordinate
    pub height: i32,
}
impl From<MonitorResolution> for Size<i32, Physical> {
    fn from(resolution: MonitorResolution) -> Self {
        (resolution.width, resolution.height).into()
    }
}

impl From<Size<i32, Physical>> for MonitorResolution {
    fn from(size: Size<i32, Physical>) -> Self {
        MonitorResolution {
            width: size.w,
            height: size.h,
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MonitorMode {
    /// The size of the mode, in pixels
    pub size: MonitorResolution,
    /// The refresh rate in millihertz
    ///
    /// `1000` is one fps (frame per second), `2000` is 2 fps, etc...
    pub refresh_rate: i32,
}
impl From<Mode> for MonitorMode {
    fn from(mode: Mode) -> Self {
        MonitorMode {
            size: MonitorResolution::from(mode.size),
            refresh_rate: mode.refresh,
        }
    }
}
impl From<MonitorMode> for Mode {
    fn from(monitor_mode: MonitorMode) -> Self {
        Mode {
            size: monitor_mode.size.into(), // Assuming you can convert between these types
            refresh: monitor_mode.refresh_rate,
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct MonitorLocation {
    /// horizontal coordinate
    pub x: i32,
    /// vertical coordinate
    pub y: i32,
}
impl From<MonitorLocation> for Point<i32, Logical> {
    fn from(location: MonitorLocation) -> Self {
        (location.x, location.y).into()
    }
}

impl From<Point<i32, Logical>> for MonitorLocation {
    fn from(point: Point<i32, Logical>) -> Self {
        MonitorLocation {
            x: point.x,
            y: point.y,
        }
    }
}

/// User-facing display transform of one monitor.
///
/// Exposes the full set of Smithay output transforms. `Normal` is the panel's
/// native orientation; `Rotate90/180/270` turn it clockwise and the `Flipped*`
/// variants additionally mirror it. The transform is applied to the live
/// `Output`; the Flutter view is sized to the transformed size, so the
/// 90/270 variants (a quarter turn) lay out a portrait surface while the
/// others keep the mode's dimensions.
#[derive(Serialize, Deserialize, Default, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum MonitorTransform {
    #[default]
    Normal,
    Rotate90,
    Rotate180,
    Rotate270,
    Flipped,
    Flipped90,
    Flipped180,
    Flipped270,
}

impl From<MonitorTransform> for Transform {
    fn from(transform: MonitorTransform) -> Self {
        match transform {
            MonitorTransform::Normal => Transform::Normal,
            MonitorTransform::Rotate90 => Transform::_90,
            MonitorTransform::Rotate180 => Transform::_180,
            MonitorTransform::Rotate270 => Transform::_270,
            MonitorTransform::Flipped => Transform::Flipped,
            MonitorTransform::Flipped90 => Transform::Flipped90,
            MonitorTransform::Flipped180 => Transform::Flipped180,
            MonitorTransform::Flipped270 => Transform::Flipped270,
        }
    }
}

/// Desired geometry for one monitor, persisted as `monitor/<connector>.json`.
///
/// This is the single Rust-side consumer of the desired-geometry store written
/// by Dart's `MonitorSettingState`. Actual hardware state lives in the live
/// `Output`; see `docs/specifications/monitor.md` (section "State ownership").
///
/// New fields are `#[serde(default)]` so files written before the field existed
/// keep deserializing: `transform` defaults to normal and `mirror_of` defaults
/// to "not mirrored" (a regular display).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MonitorConfiguration {
    pub mode: MonitorMode,
    pub location: MonitorLocation,
    pub fractionnal_scale: f64,
    #[serde(default)]
    pub transform: MonitorTransform,
    /// Connector name of the monitor this one mirrors, if any. The mirror is
    /// best-effort: when the target is absent (or is itself mirroring) the
    /// monitor falls back to a regular display.
    #[serde(default)]
    pub mirror_of: Option<String>,
}

pub struct SettingsManager<BackendData: Backend + 'static> {
    _loop_handle: LoopHandle<'static, State<BackendData>>,
    default_settings_folder: String,
    config_folder_path: String,
    cache_folder_path: String,
}
impl<BackendData: Backend + 'static> SettingsManager<BackendData> {
    /// The user's cache directory: data the shell can lose without harm, such
    /// as the tiles' last-frame previews. Shared with the shell as
    /// `VESHELL_CACHE_DIR`.
    pub fn cache_folder_path(&self) -> &str {
        &self.cache_folder_path
    }

    pub fn new(
        loop_handle: LoopHandle<'static, State<BackendData>>,
        on_settings_changed: SettingsCallback<BackendData>,
        on_monitor_settings_changed: MonitorSettingsCallback<BackendData>,
    ) -> Self {
        let mut default_settings_folder = option_env!("VESHELL_DEFAULT_CONFIG_DIR")
            .unwrap_or("/usr/share/veshell/settings/default")
            .to_owned();

        if let Ok(executable_path) = std::env::current_exe() {
            if option_env!("VESHELL_DEFAULT_CONFIG_DIR").is_none()
                && executable_path.starts_with("/usr/local/bin")
            {
                default_settings_folder = "/usr/local/share/veshell/settings/default".to_string();
            }
        }

        if std::env::var("VESHELL_DEFAULT_CONFIG_DIR").is_err() {
            std::env::set_var(
                "VESHELL_DEFAULT_CONFIG_DIR",
                default_settings_folder.clone(),
            );
        } else {
            default_settings_folder = std::env::var("VESHELL_DEFAULT_CONFIG_DIR").unwrap();
        }

        let config_folder_path = std::env::var("VESHELL_CONFIG_DIR")
            .or_else(|_| {
                std::env::var("XDG_CONFIG_HOME")
                    .map(|xdg_config_home| format!("{}/veshell", xdg_config_home))
                    .or_else(|_| {
                        std::env::var("HOME").map(|home| format!("{}/.config/veshell", home))
                    })
            })
            .unwrap();

        if std::env::var("VESHELL_CONFIG_DIR").is_err() {
            std::env::set_var("VESHELL_CONFIG_DIR", &config_folder_path);
        }
        let config_folder = Path::new(&config_folder_path);

        let cache_folder_path = std::env::var("VESHELL_CACHE_DIR")
            .or_else(|_| {
                std::env::var("XDG_CACHE_HOME")
                    .map(|xdg_cache_home| format!("{}/veshell", xdg_cache_home))
                    .or_else(|_| {
                        std::env::var("HOME").map(|home| format!("{}/.cache/veshell", home))
                    })
            })
            .unwrap();
        if std::env::var("VESHELL_CACHE_DIR").is_err() {
            std::env::set_var("VESHELL_CACHE_DIR", &cache_folder_path);
        }
        // The previews of tiles removed while their window was still writing
        // one would otherwise stay forever.
        crate::capture::window_preview::sweep_orphan_previews(
            Path::new(&cache_folder_path),
            &config_folder.join("persistence"),
        );
        // Likewise the saved terminals of removed tiles.
        crate::terminal::sweep_orphans(&config_folder.join("persistence"));
        crate::browser::sessions::sweep_orphans(&config_folder.join("persistence"));

        if !config_folder.exists() {
            std::fs::create_dir_all(config_folder).expect("Unable to create user settings folder");
        }
        // Before anything reads it: the shell reads the file itself.
        migrate_settings_file(&config_folder.join("settings.json"));

        let mut config_source = NotifySource::new().unwrap();
        config_source
            .watch(config_folder, RecursiveMode::NonRecursive)
            .unwrap();

        let settings_path = config_folder.join("settings.json");

        let monitor_path = config_folder.join("monitor");

        if monitor_path.exists() {
            watch_monitors_changes(
                config_folder_path.clone(),
                loop_handle.clone(),
                on_monitor_settings_changed,
            );
        } else {
            std::fs::create_dir_all(monitor_path.clone())
                .expect("Unable to create user settings folder");
        }

        loop_handle
            .clone()
            .insert_source(config_source, move |event, _, data| match event.kind {
                notify::EventKind::Create(_) | notify::EventKind::Modify(_) => {
                    if event.paths.contains(&settings_path) {
                        on_settings_changed(data);
                    }
                    if event.paths.contains(&monitor_path) {
                        watch_monitors_changes(
                            data.settings_manager.config_folder_path.clone(),
                            data.loop_handle.clone(),
                            on_monitor_settings_changed,
                        );
                    }
                }
                _ => {}
            })
            .unwrap();

        Self {
            _loop_handle: loop_handle.clone(),
            default_settings_folder,
            config_folder_path: config_folder.to_str().unwrap().to_string(),
            cache_folder_path,
        }
    }

    pub fn get_settings(&self) -> VeshellSettings {
        let default_settings_path = Path::new(&self.default_settings_folder).join("settings.json");
        info!("Loading settings from {}", default_settings_path.display());
        let default_settings_file = File::open(default_settings_path).expect("Unable to open file");
        let mut settings_json: Value =
            serde_json::from_reader(default_settings_file).expect("Unable to parse JSON");

        let configured_settings_path = Path::new(&self.config_folder_path).join("settings.json");

        if configured_settings_path.exists() {
            let configured_settings_file =
                File::open(configured_settings_path).expect("Unable to open file");
            let mut configured_settings_json: Value =
                serde_json::from_reader(configured_settings_file).expect("Unable to parse JSON");
            // A file edited back to an old path still applies.
            migrate_legacy_settings(&mut configured_settings_json);

            merge_json(&mut settings_json, configured_settings_json);
        }

        serde_json::from_value(settings_json).expect("Unable to convert JSON to VeshellSettings")
    }

    /// Reads the desired geometry written by Dart `MonitorSettingState`.
    ///
    /// Single consumer of `monitor/<connector>.json`; the returned
    /// [`MonitorConfiguration`] is applied best-effort and may be rejected by
    /// the hardware. See `docs/specifications/monitor.md` (section "State
    /// ownership").
    pub fn get_monitor_configuration(&self, monitor_id: &str) -> Option<MonitorConfiguration> {
        let monitor_configuration_path = Path::new(&self.config_folder_path)
            .join("monitor")
            .join(format!("{}.json", monitor_id));
        if !monitor_configuration_path.exists() {
            return None;
        }
        let monitor_configuration_file =
            File::open(monitor_configuration_path.clone()).expect("Unable to open file");
        // print content of file
        info!(
            "{}",
            std::fs::read_to_string(monitor_configuration_path.clone())
                .expect("Unable to read file")
        );
        match serde_json::from_reader(monitor_configuration_file) {
            Ok(config) => Some(config),
            Err(e) => {
                info!("Failed to parse JSON: {}", e);
                None
            }
        }
    }
}

fn merge_json(target: &mut Value, source: Value) {
    match (target, source) {
        (Value::Object(ref mut t_obj), Value::Object(s_obj)) => {
            for (key, value) in s_obj {
                if let Some(t_value) = t_obj.get_mut(&key) {
                    merge_json(t_value, value);
                } else {
                    t_obj.insert(key, value);
                }
            }
        }
        (target, source) => {
            *target = source;
        }
    }
}

fn watch_monitors_changes<BackendData: Backend + 'static>(
    config_folder_path: String,
    loop_handle: LoopHandle<'static, State<BackendData>>,
    on_monitor_settings_changed: MonitorSettingsCallback<BackendData>,
) {
    let config_folder = Path::new(&config_folder_path);
    let monitor_path = config_folder.join("monitor");
    if monitor_path.exists() {
        let mut monitor_source = NotifySource::new().unwrap();
        monitor_source
            .watch(&monitor_path, RecursiveMode::Recursive)
            .unwrap();
        loop_handle
            .insert_source(monitor_source, move |event, _, data| match event.kind {
                notify::EventKind::Create(_) | notify::EventKind::Modify(_) => {
                    for path in event.paths {
                        // only check json files to ignore temp files
                        if path.extension().is_some() && path.extension().unwrap() == "json" {
                            info!("Settings file changed, reloading..., {:?}", event.kind);
                            let monitor_name = path.file_stem().unwrap().to_str().unwrap();
                            on_monitor_settings_changed(data, monitor_name);
                        }
                    }
                }
                _ => {}
            })
            .unwrap();
    }
}

#[cfg(test)]
mod moved_settings_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn old_paths_move_to_display() {
        let mut settings = json!({
            "theme": {"antialiasing": "4x", "color": "0xFF000000"},
            "nightLight": {"schedule": "manual", "from": "21:00"},
        });
        assert!(migrate_legacy_settings(&mut settings));
        assert_eq!(
            settings,
            json!({
                "theme": {"color": "0xFF000000"},
                "display": {
                    "antialiasing": "4x",
                    "nightLight": {"schedule": "manual", "from": "21:00"},
                },
            })
        );
    }

    #[test]
    fn emptied_parents_are_dropped_and_new_values_win() {
        let mut settings = json!({
            "theme": {"antialiasing": "off"},
            "display": {"antialiasing": "2x"},
        });
        assert!(migrate_legacy_settings(&mut settings));
        assert_eq!(settings, json!({"display": {"antialiasing": "2x"}}));
    }

    #[test]
    fn swap_alt_and_win_becomes_a_super_key() {
        let mut swapped = json!({"keyboard": {"layout": "fr", "swapAltAndWin": true}});
        assert!(migrate_legacy_settings(&mut swapped));
        assert_eq!(
            swapped,
            json!({"keyboard": {"layout": "fr", "superKey": "leftAlt"}})
        );

        let mut unswapped = json!({"keyboard": {"swapAltAndWin": false}});
        assert!(migrate_legacy_settings(&mut unswapped));
        assert_eq!(unswapped, json!({}));

        let mut chosen = json!({"keyboard": {"swapAltAndWin": true, "superKey": "capsLock"}});
        assert!(migrate_legacy_settings(&mut chosen));
        assert_eq!(chosen, json!({"keyboard": {"superKey": "capsLock"}}));
    }

    #[test]
    fn super_key_reads_its_values() {
        let read = |value: &str| {
            serde_json::from_str::<KeyboardSettings>(&format!(
                r#"{{"layout":"us","superKey":"{value}"}}"#
            ))
            .unwrap()
            .super_key
        };
        assert_eq!(read("leftSuper"), SuperKey::LeftSuper);
        assert_eq!(read("leftAlt"), SuperKey::LeftAlt);
        assert_eq!(read("rightAlt"), SuperKey::RightAlt);
        assert_eq!(read("rightCtrl"), SuperKey::RightCtrl);
        assert_eq!(read("capsLock"), SuperKey::CapsLock);
        assert_eq!(read("menu"), SuperKey::Menu);
        assert_eq!(read("nonsense"), SuperKey::LeftSuper);
        let missing: KeyboardSettings = serde_json::from_str(r#"{"layout":"us"}"#).unwrap();
        assert_eq!(missing.super_key, SuperKey::LeftSuper);
    }

    #[test]
    fn current_files_are_untouched() {
        let mut settings = json!({"display": {"antialiasing": "2x"}, "theme": {"color": "x"}});
        let before = settings.clone();
        assert!(!migrate_legacy_settings(&mut settings));
        assert_eq!(settings, before);
    }

    #[test]
    fn a_value_with_no_room_at_its_new_path_stays() {
        let mut settings = json!({"display": null, "theme": {"antialiasing": "off"}});
        let before = settings.clone();
        assert!(!migrate_legacy_settings(&mut settings));
        assert_eq!(settings, before);
    }

    #[test]
    fn display_settings_read_their_new_paths() {
        let display: DisplaySettings = serde_json::from_value(json!({
            "antialiasing": "off",
            "nightLight": {"schedule": "manual", "temperature": 3000},
        }))
        .unwrap();
        assert_eq!(display.antialiasing, Antialiasing::Off);
        assert_eq!(display.night_light.schedule, NightLightSchedule::Manual);
        assert_eq!(display.night_light.temperature, 3000);
        let missing: DisplaySettings = serde_json::from_value(json!({})).unwrap();
        assert_eq!(missing, DisplaySettings::default());
    }

    #[test]
    fn the_settings_file_is_rewritten_once() {
        let directory =
            std::env::temp_dir().join(format!("veshell-moved-settings-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("settings.json");
        std::fs::write(&path, r#"{"theme": {"antialiasing": "off"}}"#).unwrap();
        migrate_settings_file(&path);
        let migrated: Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(migrated, json!({"display": {"antialiasing": "off"}}));
        assert!(!directory.join("settings.json.migrating").exists());
        std::fs::remove_dir_all(&directory).unwrap();
    }
}

#[cfg(test)]
mod monitor_configuration_tests {
    use super::*;

    /// A configuration written before transform / mirror existed must keep
    /// deserializing, defaulting to a normal regular display.
    #[test]
    fn legacy_monitor_configuration_defaults_new_fields() {
        let json = r#"{
            "mode": { "size": { "width": 1920, "height": 1080 }, "refreshRate": 60000 },
            "fractionnalScale": 1.5,
            "location": { "x": 10, "y": 20 }
        }"#;

        let config: MonitorConfiguration = serde_json::from_str(json).unwrap();

        assert_eq!(config.transform, MonitorTransform::Normal);
        assert_eq!(config.mirror_of, None);
        assert_eq!(config.fractionnal_scale, 1.5);
    }

    #[test]
    fn transform_maps_to_output_transform() {
        assert_eq!(Transform::from(MonitorTransform::Normal), Transform::Normal);
        assert_eq!(Transform::from(MonitorTransform::Rotate90), Transform::_90);
        assert_eq!(
            Transform::from(MonitorTransform::Rotate180),
            Transform::_180
        );
        assert_eq!(
            Transform::from(MonitorTransform::Rotate270),
            Transform::_270
        );
        assert_eq!(
            Transform::from(MonitorTransform::Flipped),
            Transform::Flipped
        );
        assert_eq!(
            Transform::from(MonitorTransform::Flipped90),
            Transform::Flipped90
        );
        assert_eq!(
            Transform::from(MonitorTransform::Flipped180),
            Transform::Flipped180
        );
        assert_eq!(
            Transform::from(MonitorTransform::Flipped270),
            Transform::Flipped270
        );
    }

    #[test]
    fn monitor_configuration_round_trips_new_fields() {
        let config = MonitorConfiguration {
            mode: MonitorMode {
                size: MonitorResolution {
                    width: 1080,
                    height: 1920,
                },
                refresh_rate: 60_000,
            },
            location: MonitorLocation { x: 0, y: 0 },
            fractionnal_scale: 1.0,
            transform: MonitorTransform::Rotate90,
            mirror_of: Some("DP-2".to_string()),
        };

        let value = serde_json::to_value(config).unwrap();
        assert_eq!(value["transform"], "rotate90");
        assert_eq!(value["mirrorOf"], "DP-2");

        let decoded: MonitorConfiguration = serde_json::from_value(value).unwrap();
        assert_eq!(decoded.transform, MonitorTransform::Rotate90);
        assert_eq!(decoded.mirror_of.as_deref(), Some("DP-2"));
    }
}

#[cfg(test)]
mod keyboard_settings_tests {
    use super::*;

    /// A settings file written before the repeat fields existed must keep
    /// deserializing, defaulting to repetition enabled at 500 ms / 30 cps.
    #[test]
    fn legacy_keyboard_settings_default_repeat_fields() {
        let settings: KeyboardSettings = serde_json::from_str(r#"{"layout":"us"}"#).unwrap();
        assert!(settings.repeat);
        assert_eq!(settings.repeat_delay_ms, 500);
        assert_eq!(settings.repeat_rate, 30);
        assert_eq!(settings.effective_repeat_rate(), 30);
    }

    #[test]
    fn disabled_repeat_reports_a_zero_rate() {
        let settings: KeyboardSettings =
            serde_json::from_str(r#"{"layout":"us","repeat":false,"repeatRate":45}"#).unwrap();
        // The configured rate is remembered, but the effective one is disabled.
        assert_eq!(settings.repeat_rate, 45);
        assert_eq!(settings.effective_repeat_rate(), 0);
    }

    #[test]
    fn negative_repeat_values_are_clamped() {
        let settings: KeyboardSettings =
            serde_json::from_str(r#"{"layout":"us","repeatDelayMs":-10,"repeatRate":-1}"#).unwrap();
        assert_eq!(settings.repeat_delay_ms, 0);
        assert_eq!(settings.repeat_rate, 0);
    }

    /// A settings file written before the field existed keeps deserializing.
    #[test]
    fn caps_lock_defaults_when_missing() {
        let settings: KeyboardSettings = serde_json::from_str(r#"{"layout":"us"}"#).unwrap();
        assert_eq!(settings.caps_lock, CapsLockBehavior::Default);
        assert_eq!(settings.caps_lock.xkb_option(), None);
    }

    #[test]
    fn caps_lock_reads_each_behavior() {
        for (value, behavior, option) in [
            ("default", CapsLockBehavior::Default, None),
            ("control", CapsLockBehavior::Control, Some("ctrl:nocaps")),
            ("escape", CapsLockBehavior::Escape, Some("caps:escape")),
            (
                "swapescape",
                CapsLockBehavior::Swapescape,
                Some("caps:swapescape"),
            ),
            ("disabled", CapsLockBehavior::Disabled, Some("caps:none")),
        ] {
            let settings: KeyboardSettings =
                serde_json::from_str(&format!(r#"{{"layout":"us","capsLock":"{value}"}}"#))
                    .unwrap();
            assert_eq!(settings.caps_lock, behavior);
            assert_eq!(settings.caps_lock.xkb_option(), option);
        }
    }

    #[test]
    fn compose_key_defaults_to_none() {
        let settings: KeyboardSettings = serde_json::from_str(r#"{"layout":"us"}"#).unwrap();
        assert_eq!(settings.compose_key, ComposeKey::None);
        assert!(settings.options.is_empty());
        assert_eq!(settings.xkb_options(), None);
    }

    #[test]
    fn compose_key_reads_each_value() {
        for key in ComposeKey::ALL {
            let settings: KeyboardSettings = serde_json::from_str(&format!(
                r#"{{"layout":"us","composeKey":"{}"}}"#,
                key.name()
            ))
            .unwrap();
            assert_eq!(settings.compose_key, key);
            assert_eq!(
                serde_json::to_value(key).unwrap(),
                Value::String(key.name().to_owned())
            );
            match key.xkb_option() {
                None => assert_eq!(key, ComposeKey::None),
                Some(option) => assert_eq!(option, format!("compose:{}", key.name())),
            }
        }
    }

    #[test]
    fn unknown_or_null_compose_key_falls_back_to_none() {
        for value in [r#""nonsense""#, "null"] {
            let settings: KeyboardSettings =
                serde_json::from_str(&format!(r#"{{"layout":"us","composeKey":{value}}}"#))
                    .unwrap();
            assert_eq!(settings.compose_key, ComposeKey::None);
        }
    }

    #[test]
    fn options_keep_well_formed_entries_only() {
        let settings: KeyboardSettings = serde_json::from_str(
            r#"{"layout":"us",                "options":[" grp:alt_shift_toggle ","", "nonsense", 3, "lv3:ralt_switch", "a:b,c:d"]}"#,
        )
        .unwrap();
        assert_eq!(
            settings.options,
            ["grp:alt_shift_toggle", "lv3:ralt_switch"]
        );
    }

    #[test]
    fn options_accept_the_xkb_native_string() {
        let settings: KeyboardSettings =
            serde_json::from_str(r#"{"layout":"us","options":"ctrl:nocaps, compose:ralt"}"#)
                .unwrap();
        assert_eq!(settings.options, ["ctrl:nocaps", "compose:ralt"]);
    }

    #[test]
    fn xkb_options_merge_curated_and_extra_options_once() {
        let settings: KeyboardSettings = serde_json::from_str(
            r#"{"layout":"us","capsLock":"escape","composeKey":"ralt",
                "options":["compose:ralt","grp:alt_shift_toggle","grp:alt_shift_toggle"]}"#,
        )
        .unwrap();
        assert_eq!(
            settings.xkb_options().as_deref(),
            Some("caps:escape,compose:ralt,grp:alt_shift_toggle")
        );
    }

    #[test]
    fn unknown_caps_lock_falls_back_to_the_default() {
        let settings: KeyboardSettings =
            serde_json::from_str(r#"{"layout":"us","capsLock":"nonsense"}"#).unwrap();
        assert_eq!(settings.caps_lock, CapsLockBehavior::Default);
    }
}

#[cfg(test)]
mod mouse_and_touchpad_settings_tests {
    use super::*;

    /// A settings file written before the split kept a single
    /// `naturalScrolling` flag. It is dropped when merged with the shipped
    /// defaults, and the per-device split falls back to mouse off / touchpad on.
    #[test]
    fn legacy_natural_scrolling_key_falls_back_to_the_split_defaults() {
        let settings: MouseAndTouchpadSettings =
            serde_json::from_str(r#"{"naturalScrolling":true}"#).unwrap();

        assert!(!settings.mouse_natural_scrolling);
        assert!(settings.touchpad_natural_scrolling);
        assert_eq!(settings.wheel_scroll_factor, 1.0);
    }

    #[test]
    fn wheel_scroll_factor_defaults_to_one_and_reads_custom_values() {
        let defaulted: MouseAndTouchpadSettings =
            serde_json::from_str(r#"{"mouseNaturalScrolling":false}"#).unwrap();
        assert_eq!(defaulted.wheel_scroll_factor, 1.0);

        let custom: MouseAndTouchpadSettings =
            serde_json::from_str(r#"{"wheelScrollFactor":1.5}"#).unwrap();
        assert_eq!(custom.wheel_scroll_factor, 1.5);
    }

    #[test]
    fn acceleration_profiles_default_and_tolerate_unknown_values() {
        let defaulted: MouseAndTouchpadSettings = serde_json::from_str("{}").unwrap();
        assert_eq!(
            defaulted.mouse_acceleration_profile,
            AccelerationProfile::Default
        );
        assert_eq!(
            defaulted.touchpad_acceleration_profile,
            AccelerationProfile::Default
        );

        let custom: MouseAndTouchpadSettings = serde_json::from_str(
            r#"{"mouseAccelerationProfile":"flat","touchpadAccelerationProfile":"adaptive"}"#,
        )
        .unwrap();
        assert_eq!(custom.mouse_acceleration_profile, AccelerationProfile::Flat);
        assert_eq!(
            custom.touchpad_acceleration_profile,
            AccelerationProfile::Adaptive
        );

        let unknown: MouseAndTouchpadSettings = serde_json::from_str(
            r#"{"mouseAccelerationProfile":"custom","touchpadAccelerationProfile":null}"#,
        )
        .unwrap();
        assert_eq!(
            unknown.mouse_acceleration_profile,
            AccelerationProfile::Default
        );
        assert_eq!(
            unknown.touchpad_acceleration_profile,
            AccelerationProfile::Default
        );
    }

    #[test]
    fn touchpad_click_method_falls_back_to_the_device_default() {
        let click_method = |json: &str| {
            serde_json::from_str::<MouseAndTouchpadSettings>(json)
                .unwrap()
                .touchpad_click_method
        };
        assert_eq!(click_method("{}"), ClickMethod::Default);
        assert_eq!(
            click_method(r#"{"touchpadClickMethod":"areas"}"#),
            ClickMethod::Areas
        );
        assert_eq!(
            click_method(r#"{"touchpadClickMethod":"fingers"}"#),
            ClickMethod::Fingers
        );
        for unknown in [
            r#"{"touchpadClickMethod":"custom"}"#,
            r#"{"touchpadClickMethod":null}"#,
        ] {
            assert_eq!(click_method(unknown), ClickMethod::Default);
        }
    }

    #[test]
    fn touchpad_enabled_falls_back_to_always() {
        let enabled = |json: &str| {
            serde_json::from_str::<MouseAndTouchpadSettings>(json)
                .unwrap()
                .touchpad_enabled
        };
        assert_eq!(
            enabled(r#"{"touchpadEnabled":"withoutMouse"}"#),
            TouchpadEnabled::WithoutMouse
        );
        assert_eq!(
            enabled(r#"{"touchpadEnabled":"never"}"#),
            TouchpadEnabled::Never
        );
        for other in [
            "{}",
            r#"{"touchpadEnabled":"always"}"#,
            r#"{"touchpadEnabled":"custom"}"#,
            r#"{"touchpadEnabled":null}"#,
        ] {
            assert_eq!(enabled(other), TouchpadEnabled::Always);
        }
    }

    #[test]
    fn touchpad_drag_and_scroll_options_are_read() {
        let defaulted: MouseAndTouchpadSettings = serde_json::from_str("{}").unwrap();
        assert!(defaulted.touchpad_tap_and_drag);
        assert!(!defaulted.touchpad_drag_lock);
        assert_eq!(defaulted.touchpad_scroll_factor, 1.0);

        let custom: MouseAndTouchpadSettings = serde_json::from_str(
            r#"{"touchpadTapAndDrag":false,"touchpadDragLock":true,"touchpadScrollFactor":0.5}"#,
        )
        .unwrap();
        assert!(!custom.touchpad_tap_and_drag);
        assert!(custom.touchpad_drag_lock);
        assert_eq!(custom.touchpad_scroll_factor, 0.5);
    }

    #[test]
    fn touchpad_options_default_on_and_speeds_to_neutral() {
        let defaulted: MouseAndTouchpadSettings = serde_json::from_str("{}").unwrap();
        assert!(defaulted.touchpad_tap_to_click);
        assert!(defaulted.touchpad_disable_while_typing);
        assert_eq!(defaulted.mouse_speed, 0.0);
        assert_eq!(defaulted.touchpad_speed, 0.0);

        let custom: MouseAndTouchpadSettings = serde_json::from_str(
            r#"{"touchpadTapToClick":false,"touchpadDisableWhileTyping":false,"mouseSpeed":-0.5,"touchpadSpeed":0.75}"#,
        )
        .unwrap();
        assert!(!custom.touchpad_tap_to_click);
        assert!(!custom.touchpad_disable_while_typing);
        assert_eq!(custom.mouse_speed, -0.5);
        assert_eq!(custom.touchpad_speed, 0.75);
    }
}
