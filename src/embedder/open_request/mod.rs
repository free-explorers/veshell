//! What other applications open in the shell's own ones (see
//! `docs/specifications/default_applications.md`): links in Web, folders in
//! Files. Requests come two ways:
//!
//! - `veshell open <application> <uri>...`, which the desktop files of the
//!   shell's applications run ([`client`]), on the Unix socket
//!   `$XDG_RUNTIME_DIR/veshell-open-<wayland socket>.sock`: named after the
//!   Wayland socket, it reaches the compositor the caller is shown by, not
//!   another one of the same user;
//! - `org.freedesktop.FileManager1` on the session bus ([`file_manager`]),
//!   which applications call to show a file in its folder.
//!
//! Either way the event loop finds the window the request comes from, and
//! the shell opens it there ([`handle`]).

pub mod client;
pub mod file_manager;

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::json;
use smithay::reexports::calloop::{channel, LoopHandle};
use smithay::wayland::xdg_activation::XdgActivationToken;
use tracing::warn;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::json_method_codec::JsonMethodCodec;
use crate::flutter_engine::platform_channels::method_channel::MethodChannel;
use crate::state::State;
use crate::wayland::wayland::get_surface_id;

/// The channel the shell hears of the requests on.
const CHANNEL: &str = "veshell/open";

/// The longest request read: far more than any link or selection of files.
const MAX_REQUEST: u64 = 1 << 20;

/// How long a caller may take to send its request.
const READ_TIMEOUT: Duration = Duration::from_secs(5);

/// What an application asks to open.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpenRequest {
    /// The shell's application to open it in (`veshell.browser`); none for
    /// the user's file manager.
    pub app: Option<String>,
    pub uris: Vec<String>,
    /// Shows each file selected in its folder, rather than what it holds.
    #[serde(default)]
    pub select: bool,
    /// The activation token the caller was given, which names the window the
    /// user acted in.
    #[serde(default)]
    pub token: Option<String>,
}

fn socket_path(runtime_directory: &Path, socket_name: &str) -> PathBuf {
    runtime_directory.join(format!("veshell-open-{socket_name}.sock"))
}

/// Keeps the file manager's bus name while the compositor runs.
pub struct OpenRequests {
    _file_manager: Option<zbus::Connection>,
}

/// Takes the requests of the applications shown on Wayland socket
/// [socket_name].
pub fn install<BackendData: Backend + 'static>(
    loop_handle: &LoopHandle<'static, State<BackendData>>,
    socket_name: &str,
) -> OpenRequests {
    let (sender, receiver) = channel::channel::<OpenRequest>();
    if let Err(error) = loop_handle.insert_source(receiver, |event, _, state| {
        if let channel::Event::Msg(request) = event {
            handle(state, request);
        }
    }) {
        warn!("Opening links and folders is unavailable: {error}");
        return OpenRequests {
            _file_manager: None,
        };
    }

    if let Some(directory) = std::env::var_os("XDG_RUNTIME_DIR") {
        let path = socket_path(Path::new(&directory), socket_name);
        if let Err(error) = listen(&path, sender.clone()) {
            warn!("Cannot listen on {}: {error}", path.display());
        }
    } else {
        warn!("No XDG_RUNTIME_DIR: `veshell open` cannot reach this session");
    }

    // As the notification server: a nested run leaves the host session's bus
    // alone, and the probe's isolated instance has one of its own.
    let owns_session_bus = <BackendData as Backend>::RUNS_NOTIFICATION_SERVER
        || std::env::var_os("VESHELL_PROBE_ISOLATED").is_some_and(|value| value == "1");
    let file_manager = owns_session_bus
        .then(|| file_manager::serve(sender))
        .and_then(|served| {
            served
                .inspect_err(|error| warn!("The file manager service did not start: {error}"))
                .ok()
        });
    OpenRequests {
        _file_manager: file_manager,
    }
}

/// Serves the socket at [path], on a thread of its own.
fn listen(path: &Path, sender: channel::Sender<OpenRequest>) -> std::io::Result<()> {
    // Left by a previous run on the same Wayland socket name.
    let _ = std::fs::remove_file(path);
    let listener = UnixListener::bind(path)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    std::thread::Builder::new()
        .name("open-requests".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let sender = sender.clone();
                std::thread::spawn(move || {
                    if let Err(error) = serve(stream, &sender) {
                        warn!("Bad open request: {error}");
                    }
                });
            }
        })?;
    Ok(())
}

/// Reads one request, hands it to the event loop and acknowledges it.
fn serve(mut stream: UnixStream, sender: &channel::Sender<OpenRequest>) -> std::io::Result<()> {
    stream.set_read_timeout(Some(READ_TIMEOUT))?;
    let mut line = String::new();
    BufReader::new((&stream).take(MAX_REQUEST)).read_line(&mut line)?;
    let request = serde_json::from_str(&line)?;
    sender
        .send(request)
        .map_err(|_| std::io::Error::other("the compositor is stopping"))?;
    stream.write_all(b"ok\n")
}

/// Asks the shell to open [request], from the window its token names.
fn handle<BackendData: Backend + 'static>(state: &mut State<BackendData>, request: OpenRequest) {
    let origin = request
        .token
        .filter(|token| !token.is_empty())
        .and_then(|token| {
            let token = XdgActivationToken::from(token);
            let surface = state
                .xdg_activation_state
                .data_for_token(&token)
                .and_then(|data| data.surface.clone());
            state.xdg_activation_state.remove_token(&token);
            state
                .meta_window_state
                .meta_window_id_per_surface_id
                .get(&get_surface_id(&surface?))
                .cloned()
        });
    let Some(engine) = state.flutter_engine.as_mut() else {
        return;
    };
    MethodChannel::new(
        engine.binary_messenger.clone(),
        CHANNEL.to_owned(),
        Rc::new(JsonMethodCodec::new()),
    )
    .invoke_method(
        "open",
        Some(Box::new(json!({
            "appId": request.app,
            "uris": request.uris,
            "select": request.select,
            "originMetaWindowId": origin,
        }))),
        None,
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_request_goes_from_the_command_to_the_loop() {
        let directory = std::env::temp_dir().join(format!("veshell-open-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&directory).unwrap();
        let path = socket_path(&directory, "wayland-9");
        let (sender, receiver) = channel::channel::<OpenRequest>();
        listen(&path, sender).unwrap();

        let request = OpenRequest {
            app: Some("veshell.browser".to_owned()),
            uris: vec!["https://example.com/?a=1&b=é".to_owned()],
            select: false,
            token: Some("token".to_owned()),
        };
        client::send(&path, &request).unwrap();

        assert_eq!(receiver.try_recv().unwrap(), request);
        let mode = std::fs::metadata(&path).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn nothing_is_sent_without_a_session() {
        let request = OpenRequest {
            app: None,
            uris: vec![],
            select: false,
            token: None,
        };
        assert!(client::send(Path::new("/nonexistent/veshell.sock"), &request).is_err());
    }
}
