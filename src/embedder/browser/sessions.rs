//! The back and forward history of each Browser tile, kept in a file of its
//! own (`veshell/browser/sessions/<uuid>` under the user's data): its page
//! opens with it again. WebKit writes it (addresses, titles, scroll
//! positions, what was typed in forms). A private page has none.

use std::fs;
use std::path::{Path, PathBuf};

use tracing::warn;

fn directory() -> Option<PathBuf> {
    let data_home = std::env::var_os("XDG_DATA_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/share"))
        })?;
    Some(data_home.join("veshell").join("browser").join("sessions"))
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
    use std::io::Write;
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};

    // What was typed and visited is the user's alone.
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(directory)?;
    let partial = path.with_extension("partial");
    fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&partial)?
        .write_all(session)?;
    fs::rename(&partial, path)
}

/// Removes tile [uuid]'s history: the tile is gone, or forgot its page.
pub fn forget(uuid: &str) {
    if let Some(path) = directory().and_then(|directory| file(&directory, uuid)) {
        let _ = fs::remove_file(path);
    }
}

/// Removes the histories of tiles that no longer exist (their state file,
/// `persistent_window_<uuid>.json` in [persistence_directory], is gone): a
/// crash between the tile's removal and its history's would leave them.
pub fn sweep_orphans(persistence_directory: &Path) {
    if let Some(directory) = directory() {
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
            || persistence_directory
                .join(format!("persistent_window_{uuid}.json"))
                .exists()
        {
            continue;
        }
        if let Err(error) = fs::remove_file(&path) {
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
        fs::write(
            persistence.join(format!("persistent_window_{KEPT}.json")),
            "{}",
        )
        .unwrap();

        sweep(&sessions, &persistence);

        assert_eq!(fs::read(sessions.join(KEPT)).unwrap(), b"history");
        assert!(!sessions.join(GONE).exists());
        fs::remove_dir_all(root).unwrap();
    }
}
