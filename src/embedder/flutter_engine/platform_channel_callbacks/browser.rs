//! The shell's requests about the Browser's pages (see
//! `docs/specifications/browser.md`), each named by its tile's uuid.

use serde::Deserialize;
use smithay::utils::Size;

use crate::backend::Backend;
use crate::browser::{
    self,
    ipc::{Answer, Labels, Navigation, Settings},
};
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PagePayload {
    tile_id: String,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    action: Option<Navigation>,
    #[serde(default)]
    private: bool,
    #[serde(default)]
    block_ads: Option<bool>,
    #[serde(default)]
    labels: Labels,
    /// The tile's size, in logical pixels: the page's window opens at it.
    #[serde(default)]
    width: Option<f64>,
    #[serde(default)]
    height: Option<f64>,
}

fn payload(method_call: &MethodCall<serde_json::Value>) -> Option<PagePayload> {
    arguments(method_call)
}

fn arguments<T: serde::de::DeserializeOwned>(
    method_call: &MethodCall<serde_json::Value>,
) -> Option<T> {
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

fn answer(mut result: Box<dyn MethodResult<serde_json::Value>>, outcome: Result<(), String>) {
    match outcome {
        Ok(()) => result.success(None),
        Err(error) => result.error("browser_failed".to_owned(), error, None),
    }
}

/// `{tileId, url, private?, blockAds?, labels?}`: opens the tile's page; its window
/// comes tagged with the tile.
pub fn browser_open<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        url: Some(url),
        private,
        block_ads,
        labels,
        width,
        height,
        ..
    }) = payload(&method_call)
    else {
        return invalid(result, "browser_open");
    };
    let size = match (width, height) {
        (Some(width), Some(height)) if width >= 1.0 && height >= 1.0 => {
            Some(Size::from((width.round() as i32, height.round() as i32)))
        }
        _ => None,
    };
    answer(
        result,
        browser::open(
            data,
            &tile_id,
            &url,
            private,
            block_ads.unwrap_or(true),
            size,
            labels,
        ),
    );
}

/// `{tileId, url}`: loads another page in the tile.
pub fn browser_load<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        url: Some(url),
        ..
    }) = payload(&method_call)
    else {
        return invalid(result, "browser_load");
    };
    answer(result, browser::load(data, &tile_id, &url));
}

/// `{cookies}`: the shell's Browser settings, sent as the shell starts and
/// as they change.
pub fn browser_configure<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(settings) = method_call
        .arguments()
        .cloned()
        .and_then(|arguments| serde_json::from_value::<Settings>(arguments).ok())
    else {
        return invalid(result, "browser_configure");
    };
    answer(result, browser::configure(data, settings));
}

/// `{tileId, action}`: `back`, `forward`, `reload` or `stop`.
pub fn browser_navigate<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        action: Some(action),
        ..
    }) = payload(&method_call)
    else {
        return invalid(result, "browser_navigate");
    };
    answer(result, browser::navigate(data, &tile_id, action));
}

/// `{tileId, blockAds}`: whether the tile's page blocks ads.
pub fn browser_block_ads<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        block_ads: Some(block_ads),
        ..
    }) = payload(&method_call)
    else {
        return invalid(result, "browser_block_ads");
    };
    answer(result, browser::block_ads(data, &tile_id, block_ads));
}

/// `{id, answer}`: the user's answer to what a page asked.
pub fn browser_answer<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        id: u64,
        answer: Answer,
    }
    let Some(Payload { id, answer: given }) = arguments(&method_call) else {
        return invalid(result, "browser_answer");
    };
    answer(result, browser::answer(data, id, given));
}

/// `{id, opened}`: a page's notification was opened, or dismissed.
pub fn browser_notification<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        id: u64,
        opened: bool,
    }
    let Some(Payload { id, opened }) = arguments(&method_call) else {
        return invalid(result, "browser_notification");
    };
    answer(result, browser::notification(data, id, opened));
}

/// `{id}`: the user cancels a download.
pub fn browser_cancel_download<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        id: String,
    }
    let Some(Payload { id }) = arguments(&method_call) else {
        return invalid(result, "browser_cancel_download");
    };
    answer(result, browser::cancel_download(data, id));
}

/// `{tileId, shown}`: whether the shell shows its list of accounts below the
/// login field of the tile's page.
pub fn browser_login_list<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Payload {
        tile_id: String,
        shown: bool,
    }
    let Some(Payload { tile_id, shown }) = arguments(&method_call) else {
        return invalid(result, "browser_login_list");
    };
    answer(result, browser::login_list(data, &tile_id, shown));
}

/// `{tileId}`: removes the tile's back and forward history.
pub fn browser_forget<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload { tile_id, .. }) = payload(&method_call) else {
        return invalid(result, "browser_forget");
    };
    answer(result, browser::forget(data, &tile_id));
}

/// `{tileId}`: closes the tile's page, its window and its web process.
pub fn browser_close<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload { tile_id, .. }) = payload(&method_call) else {
        return invalid(result, "browser_close");
    };
    browser::close(data, &tile_id);
    result.success(None);
}
