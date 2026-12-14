//! `org.freedesktop.FileManager1`: what applications call to show a folder,
//! or a file in its folder ("Show in folder" after a download). The bus
//! would otherwise start whichever installed file manager claims the name.
//! The shell opens the user's file manager, Files or another.

use smithay::reexports::calloop::channel;
use zbus::connection::Builder;
use zbus::{interface, Connection};

use super::OpenRequest;

const NAME: &str = "org.freedesktop.FileManager1";
const PATH: &str = "/org/freedesktop/FileManager1";

struct FileManager {
    requests: channel::Sender<OpenRequest>,
}

impl FileManager {
    fn open(&self, uris: Vec<String>, startup_id: String, select: bool) -> zbus::fdo::Result<()> {
        self.requests
            .send(OpenRequest {
                app: None,
                uris,
                select,
                token: Some(startup_id),
            })
            .map_err(|_| zbus::fdo::Error::Failed("the session is ending".into()))
    }
}

#[interface(name = "org.freedesktop.FileManager1")]
impl FileManager {
    fn show_folders(&self, uris: Vec<String>, startup_id: String) -> zbus::fdo::Result<()> {
        self.open(uris, startup_id, false)
    }

    fn show_items(&self, uris: Vec<String>, startup_id: String) -> zbus::fdo::Result<()> {
        self.open(uris, startup_id, true)
    }

    /// Files shows the properties of the selected file next to it.
    fn show_item_properties(&self, uris: Vec<String>, startup_id: String) -> zbus::fdo::Result<()> {
        self.open(uris, startup_id, true)
    }
}

/// Owns the name on the session bus for as long as the connection is kept.
pub fn serve(requests: channel::Sender<OpenRequest>) -> zbus::Result<Connection> {
    zbus::block_on(async {
        Builder::session()?
            .name(NAME)?
            .serve_at(PATH, FileManager { requests })?
            .build()
            .await
    })
}
