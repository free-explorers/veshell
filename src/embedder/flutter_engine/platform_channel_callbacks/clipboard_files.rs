//! Files on the clipboard, for the shell's Files application: copied or cut
//! there and pasted in any file manager, or the other way round.

use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::backend::Backend;
use crate::clipboard::{read_clipboard_files, set_native_clipboard, CopiedFiles, NativeSelection};
use crate::files_drag::{cancel_files_drag, drop_files_drag, start_files_drag};
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetClipboardFilesPayload {
    uris: Vec<String>,
    paths: Vec<String>,
    cut: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ClipboardFilesResponse {
    uris: Vec<String>,
    cut: bool,
}

/// `{"uris": [...], "paths": [...], "cut": bool}`: makes these files the
/// clipboard.
pub fn set_clipboard_files<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let payload = method_call
        .arguments()
        .cloned()
        .map(serde_json::from_value::<SetClipboardFilesPayload>);
    let payload = match payload {
        Some(Ok(payload)) if !payload.uris.is_empty() => payload,
        Some(Err(error)) => {
            result.error("invalid_arguments".to_string(), error.to_string(), None);
            return;
        }
        _ => {
            result.error(
                "missing_arguments".to_string(),
                "uris are required".to_string(),
                None,
            );
            return;
        }
    };
    set_native_clipboard(
        data,
        NativeSelection::Files(Arc::new(CopiedFiles {
            uris: payload.uris,
            paths: payload.paths,
            cut: payload.cut,
        })),
    );
    result.success(None);
}

/// Answers `{"uris": [...], "cut": bool}`, or null when the clipboard holds
/// no files.
pub fn get_clipboard_files<BackendData: Backend + 'static>(
    _method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    read_clipboard_files(data, move |files| {
        result.success(files.map(|files| {
            json!(ClipboardFilesResponse {
                uris: files.uris,
                cut: files.cut,
            })
        }));
    });
}

/// `{"uris": [...], "paths": [...]}`: carries the shell's drag of these files
/// into the client under the pointer. Answers whether it did.
pub fn start_files_drag_request<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let payload = method_call
        .arguments()
        .cloned()
        .map(serde_json::from_value::<SetClipboardFilesPayload>);
    let payload = match payload {
        Some(Ok(payload)) if !payload.uris.is_empty() => payload,
        Some(Err(error)) => {
            result.error("invalid_arguments".to_string(), error.to_string(), None);
            return;
        }
        _ => {
            result.error(
                "missing_arguments".to_string(),
                "uris are required".to_string(),
                None,
            );
            return;
        }
    };
    let started = start_files_drag(
        data,
        CopiedFiles {
            uris: payload.uris,
            paths: payload.paths,
            cut: false,
        },
    );
    result.success(Some(json!(started)));
}

/// Drops the carried drag into the client under the pointer.
pub fn drop_files_drag_request<BackendData: Backend + 'static>(
    _method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    drop_files_drag(data);
    result.success(None);
}

/// Takes the carried drag back from the client.
pub fn cancel_files_drag_request<BackendData: Backend + 'static>(
    _method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    cancel_files_drag(data);
    result.success(None);
}
