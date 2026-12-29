//! The back and forward history of each Browser tile, kept in a file of its
//! own (`browser/sessions/<uuid>` in [`private_files::data_directory`]): its page
//! opens with it again. WebKit writes it (addresses, titles, scroll
//! positions, what was typed in forms). A private page has none.
//!
//! What is kept of a tile goes from here with it, its own session included
//! ([`tile_session`]).

use std::fs;
use std::path::{Path, PathBuf};

use tracing::warn;

use super::tile_session;
use crate::private_files;

fn directory() -> Option<PathBuf> {
    Some(
        private_files::data_directory()?
            .join("browser")
            .join("sessions"),
    )
}

/// The file of tile [uuid] in [directory], refused for anything but a uuid.
fn file(directory: &Path, uuid: &str) -> Option<PathBuf> {
    uuid::Uuid::parse_str(uuid).ok()?;
    Some(directory.join(uuid))
}

pub fn load(uuid: &str) -> Option<Vec<u8>> {
    fs::read(file(&directory()?, uuid)?).ok()
}

/// Written aside, then moved: a crash never leaves half a file.
pub fn save(uuid: &str, session: &[u8]) {
    let Some(directory) = directory() else {
        return;
    };
    if let Some(path) = file(&directory, uuid) {
        if let Err(error) = write(&directory, &path, session) {
            eprintln!(
                "veshell browser: unable to save {}: {error}",
                path.display()
            );
        }
    }
}

fn write(directory: &Path, path: &Path, session: &[u8]) -> std::io::Result<()> {
    // What was typed and visited is the user's alone.
    private_files::create_private_directory(directory)?;
    private_files::write_private(path, session)
}

/// Removes tile [uuid]'s history and session: the tile is gone.
pub fn forget(uuid: &str) {
    tile_session::forget(uuid);
    forget_history(uuid);
}

/// Removes tile [uuid]'s history alone.
pub fn forget_history(uuid: &str) {
    if let Some(path) = directory().and_then(|directory| file(&directory, uuid)) {
        let _ = fs::remove_file(path);
    }
}

/// Removes the histories and sessions of tiles that no longer exist (their state file,
/// `persistent_window_<uuid>.json` in [persistence_directory], is gone): a
/// crash between the tile's removal and its history's would leave them.
pub fn sweep_orphans(persistence_directory: &Path) {
    if let Some(directory) = directory() {
        sweep(&directory, persistence_directory);
    }
    for directory in tile_session::roots() {
        sweep(&directory, persistence_directory);
    }
}

fn sweep(directory: &Path, persistence_directory: &Path) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(uuid) = path.file_stem().and_then(|stem| stem.to_str()) else {
            continue;
        };
        if uuid::Uuid::parse_str(uuid).is_err()
            || private_files::tile_exists(persistence_directory, uuid)
        {
            continue;
        }
        let removed = if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
        if let Err(error) = removed {
            warn!("Unable to remove {}: {error}", path.display());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEPT: &str = "8c5d0f4e-8c0e-4f0c-9a53-0d0f1b0a7a11";
    const GONE: &str = "8c5d0f4e-8c0e-4f0c-9a53-0d0f1b0a7a12";

    #[test]
    fn only_a_uuid_names_a_file() {
        let directory = Path::new("/sessions");
        assert_eq!(file(directory, "../../etc/passwd"), None);
        assert_eq!(file(directory, KEPT), Some(directory.join(KEPT)));
    }

    #[test]
    fn histories_without_a_tile_are_swept() {
        let root = std::env::temp_dir().join(format!("veshell-sessions-{}", uuid::Uuid::new_v4()));
        let sessions = root.join("sessions");
        let persistence = root.join("persistence");
        fs::create_dir_all(&persistence).unwrap();
        for uuid in [KEPT, GONE] {
            write(&sessions, &sessions.join(uuid), b"history").unwrap();
        }
        let tiles = root.join("tiles");
        for uuid in [KEPT, GONE] {
            fs::create_dir_all(tiles.join(uuid).join("storage")).unwrap();
        }
        fs::write(
            persistence.join(format!("persistent_window_{KEPT}.json")),
            "{}",
        )
        .unwrap();

        sweep(&sessions, &persistence);

        assert_eq!(fs::read(sessions.join(KEPT)).unwrap(), b"history");
        assert!(!sessions.join(GONE).exists());
        sweep(&tiles, &persistence);
        assert!(tiles.join(KEPT).join("storage").exists());
        assert!(!tiles.join(GONE).exists());
        fs::remove_dir_all(root).unwrap();
    }
}
