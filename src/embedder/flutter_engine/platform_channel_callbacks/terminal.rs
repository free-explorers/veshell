//! The shell's requests about its native terminals (`terminal_*`), see
//! `crate::terminal`.

use serde::Deserialize;
use serde_json::{json, Value};
use smithay::input::keyboard::ModifiersState;

use crate::backend::Backend;
use crate::clipboard::{read_primary_text, set_native_primary};
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;
use crate::terminal::{self, encode::MouseEvent, render::ThemePalette, OpenRequest};

/// The fields the requests share: each reads the ones it needs.
#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Payload {
    id: Option<String>,
    columns: usize,
    rows: usize,
    cell_width: f64,
    cell_height: f64,
    column: usize,
    row: usize,
    lines: i32,
    pages: i32,
    text: String,
    pattern: String,
    backwards: bool,
    right: bool,
    action: Option<terminal::SelectionAction>,
    /// `press`, `release` or `motion`.
    kind: String,
    /// 0 left, 1 middle, 2 right; none for a motion without a button.
    button: Option<u8>,
    shift: bool,
    ctrl: bool,
    alt: bool,
    palette: Option<ThemePalette>,
}

impl Payload {
    fn mods(&self) -> ModifiersState {
        ModifiersState {
            shift: self.shift,
            ctrl: self.ctrl,
            alt: self.alt,
            ..Default::default()
        }
    }
}

pub fn terminal<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let method = method_call.method().to_owned();
    let arguments = method_call.arguments().cloned().unwrap_or(Value::Null);

    if method == "terminal_open" {
        return match serde_json::from_value::<OpenRequest>(arguments) {
            Ok(request) => match terminal::open(data, request) {
                Ok(()) => result.success(None),
                Err(error) => result.error("terminal_failed".to_owned(), error, None),
            },
            Err(error) => result.error("invalid_arguments".to_owned(), error.to_string(), None),
        };
    }

    // Answered once the owner of the primary selection wrote it.
    if method == "terminal_primary_text" {
        return read_primary_text(data, move |text| {
            result.success(text.map(|text| json!(text)));
        });
    }

    let Ok(payload) = serde_json::from_value::<Payload>(arguments) else {
        return super::invalid_arguments(result, &method);
    };
    let id = payload.id.clone().unwrap_or_default();
    let answer: Option<Value> = match method.as_str() {
        "terminal_close" => {
            terminal::close(data, &id);
            None
        }
        "terminal_forget" => {
            terminal::close(data, &id);
            terminal::forget(&id);
            None
        }
        "terminal_make_private" => {
            terminal::make_private(data, &id);
            None
        }
        "terminal_saved_at" => terminal::saved_at(&id).map(|millis| json!(millis)),
        "terminal_resize" => {
            terminal::resize(
                data,
                &id,
                payload.columns,
                payload.rows,
                payload.cell_width,
                payload.cell_height,
            );
            None
        }
        "terminal_focus" => {
            terminal::focus(data, payload.id);
            None
        }
        "terminal_palette" => {
            if let Some(palette) = payload.palette {
                terminal::set_palette(data, palette);
            }
            None
        }
        "terminal_paste" => {
            terminal::paste(data, &id, &payload.text);
            None
        }
        "terminal_scroll" => {
            terminal::scroll(
                data,
                &id,
                payload.lines,
                payload.column,
                payload.row,
                payload.mods(),
            );
            None
        }
        "terminal_scroll_pages" => {
            terminal::scroll_pages(data, &id, payload.pages);
            None
        }
        "terminal_mouse" => {
            let event = match (payload.kind.as_str(), payload.button) {
                ("press", Some(button)) => Some(MouseEvent::Press(button)),
                ("release", Some(button)) => Some(MouseEvent::Release(button)),
                ("motion", held) => Some(MouseEvent::Motion(held)),
                _ => None,
            };
            let reported = event.is_some_and(|event| {
                terminal::mouse(
                    data,
                    &id,
                    event,
                    payload.column,
                    payload.row,
                    payload.mods(),
                )
            });
            Some(json!(reported))
        }
        "terminal_select" => {
            if let Some(action) = payload.action {
                terminal::select(
                    data,
                    &id,
                    action,
                    payload.column,
                    payload.row,
                    payload.right,
                );
            }
            None
        }
        "terminal_selection_text" => terminal::selection_text(data, &id).map(|text| json!(text)),
        // The selection is made: a middle click pastes it, here or in any
        // application. An empty one (a click) leaves the previous text.
        "terminal_select_primary" => {
            if let Some(text) = terminal::selection_text(data, &id) {
                set_native_primary(data, text);
            }
            None
        }
        "terminal_search" => Some(json!(terminal::search(
            data,
            &id,
            &payload.pattern,
            payload.backwards
        ))),
        "terminal_foreground" => terminal::foreground(data, &id).map(|name| json!(name)),
        _ => {
            return result.error(
                "method_not_found".to_owned(),
                format!("Method {method} not found"),
                None,
            )
        }
    };
    result.success(answer);
}
