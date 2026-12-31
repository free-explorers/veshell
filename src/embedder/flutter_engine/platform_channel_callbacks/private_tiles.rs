use std::collections::HashSet;

use serde_json::{json, Value};

use super::{arguments, invalid_arguments};
use crate::backend::Backend;
use crate::capture::private_mask::{self, MaskStylePayload};
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct PrivateWindowsPayload {
    meta_window_ids: HashSet<String>,
}

/// What captures hide of private tiles (see [`private_mask`]).
pub fn private_tiles<BackendData: Backend + 'static>(
    method_call: MethodCall<Value>,
    mut result: Box<dyn MethodResult<Value>>,
    data: &mut State<BackendData>,
) {
    match method_call.method() {
        // The address of the function the shell calls before each frame: a
        // message could come after the frame it is about.
        "private_tiles_reporter" => {
            let address = private_mask::report as *const () as usize;
            result.success(Some(json!(address)));
        }
        "private_tiles_style" => match arguments::<MaskStylePayload>(&method_call) {
            Some(style) => {
                data.capture_state.mask_style = style.into();
                result.success(None);
            }
            None => invalid_arguments(result, "private_tiles_style"),
        },
        "private_tiles_windows" => match arguments::<PrivateWindowsPayload>(&method_call) {
            Some(PrivateWindowsPayload { meta_window_ids }) => {
                crate::capture::set_private_windows(data, meta_window_ids);
                result.success(None);
            }
            None => invalid_arguments(result, "private_tiles_windows"),
        },
        _ => result.not_implemented(),
    }
}
