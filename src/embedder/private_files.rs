//! Files that are the user's alone, kept for a tile: the directories they
//! live under, their atomic writes, and whether their tile still exists.

use std::ffi::OsString;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

/// The user's data directory: `$XDG_DATA_HOME`, else `~/.local/share`.
pub fn data_home() -> Option<PathBuf> {
    Environment(|name| std::env::var_os(name)).home("XDG_DATA_HOME", ".local/share")
}

/// Veshell's data directory: what its tiles keep, apart from their state in
/// the configuration directory, and lost with it. `veshell/` in the user's,
/// or `data/` in another configuration directory than the default one
/// (`VESHELL_CONFIG_DIR`): two instances with their own tiles share neither
/// them nor what they keep, which each removes as its tiles go.
pub fn data_directory() -> Option<PathBuf> {
    Environment(|name| std::env::var_os(name)).data_directory()
}

/// Veshell's cache directory, which goes with [`data_directory`]:
/// `VESHELL_CACHE_DIR`, else `veshell/` in the user's, or `cache/` in another
/// configuration directory.
pub fn cache_directory() -> Option<PathBuf> {
    Environment(|name| std::env::var_os(name)).cache_directory()
}

/// The variables the directories come from.
struct Environment<F: Fn(&str) -> Option<OsString>>(F);

impl<F: Fn(&str) -> Option<OsString>> Environment<F> {
    fn path(&self, name: &str) -> Option<PathBuf> {
        self.0(name)
            .filter(|value| !value.is_empty())
            .and_then(|value| std::path::absolute(value).ok())
    }

    /// The user's directory [variable] names, else [fallback] in the home.
    fn home(&self, variable: &str, fallback: &str) -> Option<PathBuf> {
        self.path(variable)
            .or_else(|| Some(self.path("HOME")?.join(fallback)))
    }

    /// The configuration directory, when it is not the default one, which the
    /// compositor also gives what it starts.
    fn other_configuration(&self) -> Option<PathBuf> {
        let default = self
            .home("XDG_CONFIG_HOME", ".config")
            .map(|home| home.join("veshell"));
        self.path("VESHELL_CONFIG_DIR")
            .filter(|directory| !default.is_some_and(|default| is_same(directory, &default)))
    }

    fn data_directory(&self) -> Option<PathBuf> {
        match self.other_configuration() {
            Some(configuration) => Some(configuration.join("data")),
            None => Some(self.home("XDG_DATA_HOME", ".local/share")?.join("veshell")),
        }
    }

    fn cache_directory(&self) -> Option<PathBuf> {
        let default = self
            .home("XDG_CACHE_HOME", ".cache")
            .map(|home| home.join("veshell"));
        let given = self.path("VESHELL_CACHE_DIR");
        match self.other_configuration() {
            // The default one was not chosen for this configuration: it comes
            // from the session this instance is started in.
            Some(configuration) => given
                .filter(|given| !default.is_some_and(|default| is_same(given, &default)))
                .or_else(|| Some(configuration.join("cache"))),
            None => given.or(default),
        }
    }
}

/// Whether [a] and [b] are one directory, by a link or not.
fn is_same(a: &Path, b: &Path) -> bool {
    a == b || matches!((a.canonicalize(), b.canonicalize()), (Ok(a), Ok(b)) if a == b)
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

#[cfg(test)]
mod tests {
    use super::*;

    fn directories(variables: &[(&str, &str)]) -> (String, String) {
        let environment = Environment(|name| {
            variables
                .iter()
                .find(|(variable, _)| *variable == name)
                .map(|(_, value)| OsString::from(value))
        });
        let text = |path: Option<PathBuf>| path.unwrap().to_string_lossy().into_owned();
        (
            text(environment.data_directory()),
            text(environment.cache_directory()),
        )
    }

    fn pair(data: &str, cache: &str) -> (String, String) {
        (data.to_owned(), cache.to_owned())
    }

    #[test]
    fn the_default_configuration_keeps_the_users_directories() {
        let default = pair("/h/.local/share/veshell", "/h/.cache/veshell");
        assert_eq!(directories(&[("HOME", "/h")]), default);
        // As the compositor gives them to what it starts.
        assert_eq!(
            directories(&[
                ("HOME", "/h"),
                ("VESHELL_CONFIG_DIR", "/h/.config/veshell"),
                ("VESHELL_CACHE_DIR", "/h/.cache/veshell"),
            ]),
            default
        );
        assert_eq!(
            directories(&[
                ("HOME", "/h"),
                ("XDG_DATA_HOME", "/d"),
                ("XDG_CACHE_HOME", "/c"),
            ]),
            pair("/d/veshell", "/c/veshell")
        );
    }

    #[test]
    fn another_configuration_keeps_its_own() {
        let own = pair("/w/.veshell/data", "/w/.veshell/cache");
        assert_eq!(
            directories(&[("HOME", "/h"), ("VESHELL_CONFIG_DIR", "/w/.veshell")]),
            own
        );
        // Started in a session of the default one.
        assert_eq!(
            directories(&[
                ("HOME", "/h"),
                ("VESHELL_CONFIG_DIR", "/w/.veshell"),
                ("VESHELL_CACHE_DIR", "/h/.cache/veshell"),
            ]),
            own
        );
        assert_eq!(
            directories(&[
                ("HOME", "/h"),
                ("VESHELL_CONFIG_DIR", "/w/.veshell"),
                ("VESHELL_CACHE_DIR", "/chosen"),
            ]),
            pair("/w/.veshell/data", "/chosen")
        );
    }
}
