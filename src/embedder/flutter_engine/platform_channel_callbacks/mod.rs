use smithay::reexports::calloop::channel::Event;
use smithay::reexports::calloop::channel::Event::Msg;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;

use crate::state::State;

/// A request's arguments, deserialized as `T`; `None` if they are missing or
/// do not fit.
fn arguments<T: serde::de::DeserializeOwned>(
    method_call: &MethodCall<serde_json::Value>,
) -> Option<T> {
    method_call
        .arguments()
        .and_then(|arguments| T::deserialize(arguments).ok())
}

/// Answers a request whose arguments did not fit.
fn invalid_arguments(mut result: Box<dyn MethodResult<serde_json::Value>>, method: &str) {
    result.error(
        "invalid_arguments".to_owned(),
        format!("{method}: unexpected arguments"),
        None,
    );
}

pub(crate) mod activate_window;
mod adjust_brightness;
mod browser;
mod clipboard_files;
mod close_window;
mod file_chooser_decision;
pub mod get_environment_variables;
mod get_keyboard_layouts;
mod get_keyboard_options;
mod get_monitor_layout;
mod get_process_info;
mod get_system_cursor_theme;
mod lock_auth_respond;
mod lock_screen_shown;
mod lock_session;
mod media_player;
mod meta_popup_patches;
mod meta_window_patches;
mod mouse_buttons_event;
mod notification_action_invoked;
mod notification_activation_token;
mod notification_closed;
mod notification_notify_result;
mod notification_ready;
mod on_shell_ready;
mod opening_token;
mod pointer_exit;
mod pointer_focus;
mod private_tiles;
mod release_texture;
mod screen_cast_consent_decision;
mod screen_cast_stop;
mod screenshot_prompt_decision;
mod set_brightness;
mod set_night_light;
mod start_capture;
mod start_move_window;
mod start_resize_window;
mod surface_visibility;
pub mod switch_keyboard_layout;
mod system_tray_activation_token;
mod system_tray_ready;
mod terminal;
mod touch_down;
mod vault;
mod window_preview;

use self::activate_window::activate_window;
use self::adjust_brightness::adjust_brightness;
use self::clipboard_files::{
    cancel_files_drag_request, drop_files_drag_request, get_clipboard_files, set_clipboard_files,
    start_files_drag_request,
};
use self::close_window::close_window;
use self::get_environment_variables::get_environment_variables;
use self::get_keyboard_layouts::get_keyboard_layouts;
use self::get_keyboard_options::get_keyboard_options;
use self::get_monitor_layout::get_monitor_layout;
use self::get_process_info::get_process_info;
use self::get_system_cursor_theme::get_system_cursor_theme;
use self::meta_popup_patches::meta_popup_patches;
use self::meta_window_patches::meta_window_patches;
use self::mouse_buttons_event::mouse_buttons_event;
use self::on_shell_ready::on_shell_ready;
use self::pointer_exit::pointer_exit;
use self::pointer_focus::pointer_focus;
use self::start_capture::start_capture;
use self::start_move_window::start_move_window;
use self::start_resize_window::start_resize_window;
use self::switch_keyboard_layout::switch_keyboard_layout;
use self::touch_down::touch_down;

pub fn platform_channel_method_handler<BackendData: Backend + 'static>(
    event: Event<(
        MethodCall<serde_json::Value>,
        Box<dyn MethodResult<serde_json::Value>>,
    )>,
    _: &mut (),
    data: &mut State<BackendData>,
) {
    if let Msg((method_call, mut result)) = event {
        match method_call.method() {
            "pointer_exit" => pointer_exit(method_call, result, data),
            "pointer_focus" => pointer_focus(method_call, result, data),
            "mouse_buttons_event" => mouse_buttons_event(method_call, result, data),
            "touch_down" => touch_down(method_call, result, data),
            "activate_window" => activate_window(method_call, result, data),
            "start_move_window" => start_move_window(method_call, result, data),
            "start_resize_window" => start_resize_window(method_call, result, data),
            "close_window" => close_window(method_call, result, data),
            "release_texture" => self::release_texture::release_texture(method_call, result, data),
            method if method.starts_with("media_player_") => {
                self::media_player::media_player(method_call, result, data)
            }
            method if method.starts_with("browser_") => {
                self::browser::browser(method_call, result, data)
            }
            method if method.starts_with("private_tiles_") => {
                self::private_tiles::private_tiles(method_call, result, data)
            }
            method if method.starts_with("vault_") => self::vault::vault(method_call, result, data),
            "surface_visibility" => {
                self::surface_visibility::surface_visibility(method_call, result, data)
            }
            "window_preview" => self::window_preview::window_preview(method_call, result, data),
            "adjust_brightness" => adjust_brightness(method_call, result, data),
            "start_capture" => start_capture(method_call, result, data),
            "set_brightness" => self::set_brightness::set_brightness(method_call, result, data),
            "set_night_light" => self::set_night_light::set_night_light(method_call, result, data),
            "switch_keyboard_layout" => switch_keyboard_layout(method_call, result, data),
            "get_monitor_layout" => get_monitor_layout(method_call, result, data),
            "get_environment_variables" => get_environment_variables(method_call, result, data),
            "get_keyboard_layouts" => get_keyboard_layouts(method_call, result, data),
            "get_keyboard_options" => get_keyboard_options(method_call, result, data),
            "get_system_cursor_theme" => get_system_cursor_theme(method_call, result, data),
            "get_process_info" => get_process_info(method_call, result, data),
            "set_clipboard_files" => set_clipboard_files(method_call, result, data),
            "get_clipboard_files" => get_clipboard_files(method_call, result, data),
            "start_files_drag" => start_files_drag_request(method_call, result, data),
            "drop_files_drag" => drop_files_drag_request(method_call, result, data),
            "cancel_files_drag" => cancel_files_drag_request(method_call, result, data),
            "meta_window_patches" => meta_window_patches(method_call, result, data),
            "meta_popup_patches" => meta_popup_patches(method_call, result, data),
            "shell_ready" => on_shell_ready(method_call, result, data),
            "lock_session" => self::lock_session::lock_session(method_call, result, data),
            "lock_auth_respond" => {
                self::lock_auth_respond::lock_auth_respond(method_call, result, data)
            }
            "lock_screen_shown" => {
                self::lock_screen_shown::lock_screen_shown(method_call, result, data)
            }
            "screen_cast_consent_decision" => {
                self::screen_cast_consent_decision::screen_cast_consent_decision(
                    method_call,
                    result,
                    data,
                )
            }
            "screenshot_prompt_decision" => {
                self::screenshot_prompt_decision::screenshot_prompt_decision(
                    method_call,
                    result,
                    data,
                )
            }
            "file_chooser_decision" => {
                self::file_chooser_decision::file_chooser_decision(method_call, result, data)
            }
            "screen_cast_stop" => {
                self::screen_cast_stop::screen_cast_stop(method_call, result, data)
            }
            "notification_notify_result" => {
                self::notification_notify_result::notification_notify_result(
                    method_call,
                    result,
                    data,
                )
            }
            "notification_action_invoked" => {
                self::notification_action_invoked::notification_action_invoked(
                    method_call,
                    result,
                    data,
                )
            }
            "notification_activation_token" => {
                self::notification_activation_token::notification_activation_token(
                    method_call,
                    result,
                    data,
                )
            }
            "notification_closed" => {
                self::notification_closed::notification_closed(method_call, result, data)
            }
            "notification_ready" => {
                self::notification_ready::notification_ready(method_call, result, data)
            }
            "system_tray_ready" => {
                self::system_tray_ready::system_tray_ready(method_call, result, data)
            }
            "opening_token" => self::opening_token::opening_token(method_call, result, data),
            "system_tray_activation_token" => {
                self::system_tray_activation_token::system_tray_activation_token(
                    method_call,
                    result,
                    data,
                )
            }
            method if method.starts_with("terminal_") => {
                self::terminal::terminal(method_call, result, data)
            }
            _ => result.error(
                "method_not_found".to_string(),
                format!("Method {} not found", method_call.method()),
                None,
            ),
        }
    }
}
