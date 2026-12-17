use serde::Deserialize;
use serde_json::json;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::media_player;
use crate::state::State;

use super::{arguments, invalid_arguments};

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct OpenPayload {
    path: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PlayerPayload {
    player_id: i64,
    #[serde(default)]
    command: Option<String>,
    #[serde(default)]
    position_ms: Option<u64>,
    #[serde(default)]
    volume: Option<f64>,
}

/// Routes a `media_player_*` request.
pub fn media_player<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    match method_call.method() {
        "media_player_open" => media_player_open(method_call, result, data),
        "media_player_command" => media_player_command(method_call, result, data),
        "media_player_state" => media_player_state(method_call, result, data),
        "media_player_close" => media_player_close(method_call, result, data),
        method => result.error(
            "method_not_found".to_owned(),
            format!("Method {method} not found"),
            None,
        ),
    }
}

/// Opens a file in a new player, paused: `{path}` → `{playerId, textureId}`.
fn media_player_open<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(OpenPayload { path }) = arguments(&method_call) else {
        return invalid_arguments(result, "media_player_open");
    };
    match media_player::open(data, std::path::Path::new(&path)) {
        Ok((player_id, texture_id)) => result.success(Some(json!({
            "playerId": player_id,
            "textureId": texture_id,
        }))),
        Err(error) => result.error("media_player_failed".to_owned(), error, None),
    }
}

/// `{playerId, command: play|pause|seek|volume, positionMs?, volume?}`.
fn media_player_command<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload {
        player_id,
        command: Some(command),
        position_ms,
        volume,
    }) = arguments(&method_call)
    else {
        return invalid_arguments(result, "media_player_command");
    };
    match media_player::command(data, player_id, &command, position_ms, volume) {
        Ok(()) => result.success(None),
        Err(error) => result.error("media_player_failed".to_owned(), error, None),
    }
}

/// `{playerId}` → the player's state, or null once it is closed.
fn media_player_state<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload { player_id, .. }) = arguments(&method_call) else {
        return invalid_arguments(result, "media_player_state");
    };
    let state = media_player::player_state(data, player_id)
        .and_then(|state| serde_json::to_value(state).ok());
    result.success(state);
}

/// `{playerId}`: stops the player and releases its texture.
fn media_player_close<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload { player_id, .. }) = arguments(&method_call) else {
        return invalid_arguments(result, "media_player_close");
    };
    media_player::close(data, player_id);
    result.success(None);
}
