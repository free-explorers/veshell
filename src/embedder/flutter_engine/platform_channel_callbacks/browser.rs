//! The shell's requests about the Browser's pages (see
//! `docs/specifications/browser.md`), each named by its tile's uuid.

use serde::Deserialize;
use smithay::utils::Size;

use crate::backend::Backend;
use crate::browser::{
    self,
    ipc::{Answer, Navigation, Settings},
};
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

use super::{arguments, invalid_arguments};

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
    third_party_cookies: Option<bool>,
    /// The tile's size, in logical pixels: the page's window opens at it.
    #[serde(default)]
    width: Option<f64>,
    #[serde(default)]
    height: Option<f64>,
}

/// Routes a `browser_*` request.
pub fn browser<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    match method_call.method() {
        "browser_open" => browser_open(method_call, result, data),
        "browser_load" => browser_load(method_call, result, data),
        "browser_navigate" => browser_navigate(method_call, result, data),
        "browser_block_ads" => browser_block_ads(method_call, result, data),
        "browser_third_party_cookies" => browser_third_party_cookies(method_call, result, data),
        "browser_private" => browser_private(method_call, result, data),
        "browser_answer" => browser_answer(method_call, result, data),
        "browser_notification" => browser_notification(method_call, result, data),
        "browser_cancel_download" => browser_cancel_download(method_call, result, data),
        "browser_login_list" => browser_login_list(method_call, result, data),
        "browser_forget" => browser_forget(method_call, result, data),
        "browser_close" => browser_close(method_call, result, data),
        "browser_configure" => browser_configure(method_call, result, data),
        method => result.error(
            "method_not_found".to_owned(),
            format!("Method {method} not found"),
            None,
        ),
    }
}

fn answer(mut result: Box<dyn MethodResult<serde_json::Value>>, outcome: Result<(), String>) {
    match outcome {
        Ok(()) => result.success(None),
        Err(error) => result.error("browser_failed".to_owned(), error, None),
    }
}

/// `{tileId, url, private?, blockAds?, thirdPartyCookies?, width?, height?}`: opens
/// the tile's page; its window comes tagged with the tile.
fn browser_open<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        url: Some(url),
        private,
        block_ads,
        third_party_cookies,
        width,
        height,
        ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_open");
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
            third_party_cookies.unwrap_or(false),
            size,
        ),
    );
}

/// `{tileId, url}`: loads another page in the tile.
fn browser_load<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        url: Some(url),
        ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_load");
    };
    answer(result, browser::load(data, &tile_id, &url));
}

/// `{cookies}`: the shell's Browser settings, sent as the shell starts and
/// as they change.
fn browser_configure<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(settings) = arguments::<Settings>(&method_call) else {
        return invalid_arguments(result, "browser_configure");
    };
    answer(result, browser::configure(data, settings));
}

/// `{tileId, action}`: `back`, `forward`, `reload` or `stop`.
fn browser_navigate<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        action: Some(action),
        ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_navigate");
    };
    answer(result, browser::navigate(data, &tile_id, action));
}

/// `{tileId, blockAds}`: whether the tile's page blocks ads.
fn browser_block_ads<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        block_ads: Some(block_ads),
        ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_block_ads");
    };
    answer(result, browser::block_ads(data, &tile_id, block_ads));
}

/// `{tileId, thirdPartyCookies}`: whether the tile's page takes third-party
/// cookies.
fn browser_third_party_cookies<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id,
        third_party_cookies: Some(allowed),
        ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_third_party_cookies");
    };
    answer(
        result,
        browser::third_party_cookies(data, &tile_id, allowed),
    );
}

/// `{tileId, private}`: whether the tile is private.
fn browser_private<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload {
        tile_id, private, ..
    }) = arguments::<PagePayload>(&method_call)
    else {
        return invalid_arguments(result, "browser_private");
    };
    answer(result, browser::set_private(data, &tile_id, private));
}

/// `{id, answer}`: the user's answer to what a page asked.
fn browser_answer<BackendData: Backend + 'static>(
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
        return invalid_arguments(result, "browser_answer");
    };
    answer(result, browser::answer(data, id, given));
}

/// `{id, opened}`: a page's notification was opened, or dismissed.
fn browser_notification<BackendData: Backend + 'static>(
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
        return invalid_arguments(result, "browser_notification");
    };
    answer(result, browser::notification(data, id, opened));
}

/// `{id}`: the user cancels a download.
fn browser_cancel_download<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        id: String,
    }
    let Some(Payload { id }) = arguments(&method_call) else {
        return invalid_arguments(result, "browser_cancel_download");
    };
    answer(result, browser::cancel_download(data, id));
}

/// `{tileId, shown}`: whether the shell shows its list of accounts below the
/// login field of the tile's page.
fn browser_login_list<BackendData: Backend + 'static>(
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
        return invalid_arguments(result, "browser_login_list");
    };
    answer(result, browser::login_list(data, &tile_id, shown));
}

/// `{tileId}`: removes the tile's back and forward history.
fn browser_forget<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload { tile_id, .. }) = arguments::<PagePayload>(&method_call) else {
        return invalid_arguments(result, "browser_forget");
    };
    answer(result, browser::forget(data, &tile_id));
}

/// `{tileId}`: closes the tile's page, its window and its web process.
fn browser_close<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut result: Box<dyn MethodResult<serde_json::Value>>,
    data: &mut State<BackendData>,
) {
    let Some(PagePayload { tile_id, .. }) = arguments::<PagePayload>(&method_call) else {
        return invalid_arguments(result, "browser_close");
    };
    browser::close(data, &tile_id);
    result.success(None);
}
