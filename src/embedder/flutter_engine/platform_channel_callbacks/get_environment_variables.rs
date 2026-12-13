use std::collections::HashMap;

use serde_json::json;

use crate::flutter_engine::wayland_messages::EnvironmentVariables;
use crate::state::{State, BUILTIN_ENVIRONMENT_DEFAULTS};

use crate::flutter_engine::platform_channels::method_result::MethodResult;

use crate::flutter_engine::platform_channels::method_call::MethodCall;

use crate::backend::Backend;
use crate::settings::{is_valid_environment_variable_name, SESSION_DERIVED_ENVIRONMENT_VARIABLES};

/// The user-configured variables that may override the launch environment,
/// as `(name, value)` pairs.
///
/// [`SESSION_DERIVED_ENVIRONMENT_VARIABLES`] are filtered out (see above), as
/// are names a hand-edited `settings.json` could sneak past the shell's editor;
/// every other variable wins over the compositor's built-in default, which is
/// the whole point of the setting (toolkit themes, driver selection, `XDG_*`,
/// ...).
fn overridable_environment(
    variables: &HashMap<String, String>,
) -> impl Iterator<Item = (&str, &str)> {
    variables
        .iter()
        .filter(|(key, _)| {
            !SESSION_DERIVED_ENVIRONMENT_VARIABLES.contains(&key.as_str())
                && is_valid_environment_variable_name(key)
        })
        .map(|(key, value)| (key.as_str(), value.as_str()))
}

/// The environment of the applications the shell launches, beyond the
/// compositor's own: the session's display sockets and `PATH`, the cursor, the
/// built-in defaults and the user's variables. The native Terminal starts its
/// shell in it too.
pub fn launch_environment<BackendData: Backend + 'static>(
    data: &State<BackendData>,
) -> HashMap<String, Option<String>> {
    let user_variables = data.settings_manager.get_settings().environment.variables;

    // The cursor from the theme settings, so launched toolkits draw the same
    // cursor as the compositor.
    let (cursor_theme, cursor_size) = {
        let cursor_state = data.cursor_state.lock().unwrap();
        (
            cursor_state.theme_name().to_owned(),
            cursor_state.size().to_string(),
        )
    };

    // The compositor's own `PATH`. Tracked launches go through the systemd
    // user manager, whose environment is the system default whenever the
    // compositor was not started by the session wrapper (for example the
    // development workflow: `cargo run` from a shell). Forwarding the
    // session's `PATH` explicitly keeps toolchains installed under the user's
    // home (`~/.cargo/bin`, `~/.local/bin`, ...) available to launched
    // applications, including editors and their debug adapters.
    let path = std::env::var("PATH").ok();

    // Environment shared with application launched by the shell.
    // Tracked launches go through the systemd user manager, which has its own
    // session environment, so these values must be forwarded explicitly.
    let mut environment_variables: HashMap<String, Option<String>> = HashMap::from([
        (
            "WAYLAND_DISPLAY".to_owned(),
            data.wayland_socket_name.clone(),
        ),
        (
            "DISPLAY".to_owned(),
            data.x11_display.map(|display| format!(":{display}")),
        ),
        ("PATH".to_owned(), path),
        ("XCURSOR_THEME".to_owned(), Some(cursor_theme)),
        ("XCURSOR_SIZE".to_owned(), Some(cursor_size)),
    ]);
    for (key, value) in BUILTIN_ENVIRONMENT_DEFAULTS {
        environment_variables.insert(key.to_owned(), Some(value.to_owned()));
    }

    // User settings override the defaults above, except the session-derived
    // variables that describe this compositor's socket and display.
    for (key, value) in overridable_environment(&user_variables) {
        environment_variables.insert(key.to_owned(), Some(value.to_owned()));
    }
    environment_variables
}

pub fn get_environment_variables<BackendData: Backend + 'static>(
    _method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let owned = launch_environment(data);
    let environment_variables: HashMap<&str, Option<&str>> = owned
        .iter()
        .map(|(key, value)| (key.as_str(), value.as_deref()))
        .collect();

    data.flutter_engine
        .as_mut()
        .unwrap()
        .set_environment_variables(environment_variables.clone());

    result.success(Some(json!(EnvironmentVariables {
        environment_variables,
    })));
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::settings::{CURRENT_DESKTOP, LEGACY_DESKTOP_SESSION};

    fn variables(pairs: &[(&str, &str)]) -> HashMap<String, String> {
        pairs
            .iter()
            .map(|(key, value)| (key.to_string(), value.to_string()))
            .collect()
    }

    #[test]
    fn user_variables_override_defaults() {
        let variables = variables(&[
            ("QT_QPA_PLATFORM", "xcb"),
            ("QT_STYLE_OVERRIDE", "Adwaita"),
            ("XDG_CURRENT_DESKTOP", "GNOME"),
        ]);
        let overrides: HashMap<&str, &str> = overridable_environment(&variables).collect();

        assert_eq!(overrides.get("QT_QPA_PLATFORM"), Some(&"xcb"));
        assert_eq!(overrides.get("QT_STYLE_OVERRIDE"), Some(&"Adwaita"));
        assert_eq!(overrides.get("XDG_CURRENT_DESKTOP"), Some(&"GNOME"));
    }

    #[test]
    fn session_derived_variables_are_never_overridden() {
        let variables = variables(&[
            ("WAYLAND_DISPLAY", "wayland-bogus"),
            ("DISPLAY", ":99"),
            ("QT_QPA_PLATFORM", "xcb"),
        ]);
        let overrides: HashMap<&str, &str> = overridable_environment(&variables).collect();

        assert!(!overrides.contains_key("WAYLAND_DISPLAY"));
        assert!(!overrides.contains_key("DISPLAY"));
        assert_eq!(overrides.get("QT_QPA_PLATFORM"), Some(&"xcb"));
    }

    #[test]
    fn current_desktop_stays_veshell_with_a_legacy_keyring_hint() {
        // `XDG_CURRENT_DESKTOP` selects the portal config and must stay
        // `veshell`. Electron/Chromium only fall back to `DESKTOP_SESSION`
        // when they do not recognise the former; `gnome` there selects
        // libsecret, which is provider-agnostic.
        assert_eq!(CURRENT_DESKTOP, "veshell");
        assert_eq!(LEGACY_DESKTOP_SESSION, "gnome");
        assert!(!CURRENT_DESKTOP.contains("GNOME"));
    }

    #[test]
    fn malformed_names_are_ignored() {
        let variables = variables(&[
            ("VALID_NAME", "ok"),
            ("has-dash", "nope"),
            ("has space", "nope"),
            ("1LEADING", "nope"),
            ("", "nope"),
        ]);
        let overrides: HashMap<&str, &str> = overridable_environment(&variables).collect();

        assert_eq!(overrides.len(), 1);
        assert_eq!(overrides.get("VALID_NAME"), Some(&"ok"));
    }
}
