use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;

use crate::state::State;

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct StartCapturePayload {
    /// Whether the area is recorded rather than taken a screenshot of.
    record: bool,
}

/// One of the shell's capture hotkeys fired: does what the Print key does.
pub fn start_capture<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let payload = method_call
        .arguments()
        .cloned()
        .and_then(|args| serde_json::from_value::<StartCapturePayload>(args).ok());
    let Some(payload) = payload else {
        super::invalid_arguments(result, "start_capture");
        return;
    };
    crate::capture::on_capture_hotkey(data, payload.record);
    result.success(None);
}
