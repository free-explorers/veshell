use serde::Deserialize;
use serde_json::json;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::media_player;
use crate::state::State;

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

fn payload<T: for<'de> Deserialize<'de>>(method_call: &MethodCall<serde_json::Value>) -> Option<T> {
    method_call
        .arguments()
        .cloned()
        .and_then(|arguments| serde_json::from_value(arguments).ok())
}

fn invalid(mut result: Box<dyn MethodResult<serde_json::Value>>, method: &str) {
    result.error(
        "invalid_arguments".to_owned(),
        format!("{method}: unexpected arguments"),
        None,
    );
}

/// Opens a file in a new player, paused: `{path}` → `{playerId, textureId}`.
pub fn media_player_open<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(OpenPayload { path }) = payload(&method_call) else {
        return invalid(result, "media_player_open");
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
pub fn media_player_command<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload {
        player_id,
        command: Some(command),
        position_ms,
        volume,
    }) = payload(&method_call)
    else {
        return invalid(result, "media_player_command");
    };
    match media_player::command(data, player_id, &command, position_ms, volume) {
        Ok(()) => result.success(None),
        Err(error) => result.error("media_player_failed".to_owned(), error, None),
    }
}

/// `{playerId}` → the player's state, or null once it is closed.
pub fn media_player_state<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload { player_id, .. }) = payload(&method_call) else {
        return invalid(result, "media_player_state");
    };
    let state = media_player::player_state(data, player_id)
        .and_then(|state| serde_json::to_value(state).ok());
    result.success(state);
}

/// `{playerId}`: stops the player and releases its texture.
pub fn media_player_close<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PlayerPayload { player_id, .. }) = payload(&method_call) else {
        return invalid(result, "media_player_close");
    };
    media_player::close(data, player_id);
    result.success(None);
}
