use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

#[derive(Debug, serde::Deserialize)]
struct Offset {
    x: f64,
    y: f64,
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct TouchDownPayload {
    surface_id: u64,
    touch_id: i32,
    global_offset: Offset,
}

/// A touch landed on a client surface (see `crate::touch`).
pub fn touch_down<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let args = method_call.arguments().unwrap().clone();
    let payload: TouchDownPayload = serde_json::from_value(args).unwrap();
    data.claim_touch(
        payload.touch_id,
        payload.surface_id,
        (payload.global_offset.x, payload.global_offset.y).into(),
    );
    result.success(None);
}
