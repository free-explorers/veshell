//! Files that are the user's alone, kept for a tile: the data directory they
//! live under, their atomic writes, and whether their tile still exists.

use std::ffi::OsString;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

/// The user's data directory: `$XDG_DATA_HOME`, else `~/.local/share`.
pub fn data_home() -> Option<PathBuf> {
    std::env::var_os("XDG_DATA_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/share")))
}

/// Creates [path] and its parents, readable by the user only.
pub fn create_private_directory(path: &Path) -> std::io::Result<()> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)
}

/// Writes [content] to [path], readable by the user only: written aside to
/// `<path>.part`, then moved, so a crash never leaves half a file.
pub fn write_private(path: &Path, content: &[u8]) -> std::io::Result<()> {
    let mut part = OsString::from(path.as_os_str());
    part.push(".part");
    let part = PathBuf::from(part);
    let written = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&part)
        .and_then(|mut file| file.write_all(content))
        .and_then(|()| fs::rename(&part, path));
    if written.is_err() {
        let _ = fs::remove_file(&part);
    }
    written
}

/// Whether tile [uuid] still exists: its state file,
/// `persistent_window_<uuid>.json`, is in [persistence_directory].
pub fn tile_exists(persistence_directory: &Path, uuid: &str) -> bool {
    persistence_directory
        .join(format!("persistent_window_{uuid}.json"))
        .exists()
}
