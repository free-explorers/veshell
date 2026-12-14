use serde_json::{json, Value};

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct OpeningTokenPayload {
    /// The window the user opens something from.
    meta_window_id: String,
}

/// The user opens a file from a window: answers the activation token to start
/// its application with, so that the window it opens says where it comes from
/// and the shell shows it there. Null when the window is gone.
pub fn opening_token<BackendData: Backend + 'static>(
    method_call: MethodCall<Value>,
    mut result: Box<dyn MethodResult<Value>>,
    data: &mut State<BackendData>,
) {
    let payload: OpeningTokenPayload =
        match serde_json::from_value(method_call.arguments().cloned().unwrap_or_default()) {
            Ok(payload) => payload,
            Err(error) => {
                result.error(
                    "invalid_opening_token".to_string(),
                    format!("Opening token payload is invalid: {error}"),
                    None,
                );
                return;
            }
        };
    let token = data.mint_opening_token(&payload.meta_window_id);
    result.success(Some(json!(token)));
}
