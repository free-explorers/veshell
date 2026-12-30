//! The shell a terminal runs, and the small scripts that give it a history of
//! its own and have it report its working directory.
//!
//! bash, zsh and fish are integrated: the script is loaded the way each shell
//! allows (an rc file, `ZDOTDIR`, `XDG_DATA_DIRS`) and then reads the user's
//! own configuration. Any other shell runs as is.

use std::collections::HashMap;
use std::ffi::CStr;
use std::fs;
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

const BASH_SCRIPT: &str = include_str!("integration/veshell.bash");
const ZSH_SCRIPT: &str = include_str!("integration/zsh/.zshenv");
const FISH_SCRIPT: &str = include_str!("integration/fish/vendor_conf.d/veshell.fish");

/// The shells with an integration script.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShellKind {
    Bash,
    Zsh,
    Fish,
    Other,
}

impl ShellKind {
    pub fn of(program: &str) -> Self {
        match Path::new(program)
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or_default()
        {
            "bash" => Self::Bash,
            "zsh" => Self::Zsh,
            "fish" => Self::Fish,
            _ => Self::Other,
        }
    }
}

/// The user's login shell: `SHELL`, else the passwd entry, else `/bin/sh`.
pub fn user_shell() -> String {
    if let Ok(shell) = std::env::var("SHELL") {
        if !shell.is_empty() {
            return shell;
        }
    }
    // SAFETY: getpwuid returns a pointer into static storage, read at once.
    unsafe {
        let entry = libc::getpwuid(libc::getuid());
        if !entry.is_null() && !(*entry).pw_shell.is_null() {
            if let Ok(shell) = CStr::from_ptr((*entry).pw_shell).to_str() {
                if !shell.is_empty() {
                    return shell.to_owned();
                }
            }
        }
    }
    "/bin/sh".to_owned()
}

/// The name of the fish history session of the tile [uuid]: letters, digits
/// and underscores only, as fish requires.
pub fn fish_history_name(uuid: &str) -> String {
    format!("veshell_{}", uuid.replace('-', ""))
}

/// Writes the scripts into [directory], replacing older versions.
pub fn install_scripts(directory: &Path) -> io::Result<()> {
    for (path, content) in [
        (directory.join("veshell.bash"), BASH_SCRIPT),
        (directory.join("zsh/.zshenv"), ZSH_SCRIPT),
        (
            directory.join("fish/fish/vendor_conf.d/veshell.fish"),
            FISH_SCRIPT,
        ),
    ] {
        if fs::read_to_string(&path).is_ok_and(|current| current == content) {
            continue;
        }
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&path, content)?;
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644))?;
    }
    Ok(())
}

/// How to start [shell] with its integration: its arguments and the variables
/// to set, given the scripts' [scripts] directory, the tile's [history] file
/// and the [fish_history] session name.
///
/// The scripts keep commands only while [history] exists: a private tile has
/// none, and one that becomes private while its shell runs loses it.
pub fn shell_invocation(
    shell: &str,
    scripts: &Path,
    history: &Path,
    fish_history: &str,
    environment: &HashMap<String, String>,
) -> (Vec<String>, HashMap<String, String>) {
    let mut variables = HashMap::new();
    let mut arguments = Vec::new();
    let history = history.to_string_lossy().into_owned();
    match ShellKind::of(shell) {
        ShellKind::Bash => {
            arguments.push("--rcfile".to_owned());
            arguments.push(scripts.join("veshell.bash").to_string_lossy().into_owned());
            variables.insert("VESHELL_TERMINAL_HISTORY".to_owned(), history);
        }
        ShellKind::Zsh => {
            if let Some(zdotdir) = environment.get("ZDOTDIR") {
                variables.insert("VESHELL_ZDOTDIR".to_owned(), zdotdir.clone());
            }
            variables.insert(
                "ZDOTDIR".to_owned(),
                scripts.join("zsh").to_string_lossy().into_owned(),
            );
            variables.insert("VESHELL_TERMINAL_HISTORY".to_owned(), history);
        }
        ShellKind::Fish => {
            let original = environment
                .get("XDG_DATA_DIRS")
                .cloned()
                .unwrap_or_default();
            let ours = scripts.join("fish").to_string_lossy().into_owned();
            let data_dirs = if original.is_empty() {
                // fish falls back to these when the variable is unset.
                format!("{ours}:/usr/local/share:/usr/share")
            } else {
                format!("{ours}:{original}")
            };
            variables.insert("XDG_DATA_DIRS".to_owned(), data_dirs);
            variables.insert("VESHELL_XDG_DATA_DIRS".to_owned(), original);
            variables.insert("VESHELL_FISH_HISTORY".to_owned(), fish_history.to_owned());
            variables.insert("VESHELL_TERMINAL_HISTORY".to_owned(), history);
        }
        // It has no script to look at the file: one that keeps its commands
        // where `HISTFILE` says loses them.
        ShellKind::Other => {
            if !Path::new(&history).exists() {
                variables.insert("HISTFILE".to_owned(), "/dev/null".to_owned());
            }
        }
    }
    (arguments, variables)
}

/// Where fish keeps the history session [name].
pub fn fish_history_file(name: &str) -> Option<PathBuf> {
    Some(
        crate::private_files::data_home()?
            .join("fish")
            .join(format!("{name}_history")),
    )
}

#[cfg(test)]
mod tests {
    use std::os::unix::process::CommandExt;

    use super::*;

    #[test]
    fn each_shell_loads_its_script() {
        let scripts = Path::new("/data/terminal/integration");
        let history = Path::new("/data/terminal/u/history");
        let environment = HashMap::from([("ZDOTDIR".to_owned(), "/home/me/.zsh".to_owned())]);

        let (arguments, variables) =
            shell_invocation("/bin/bash", scripts, history, "veshell_u", &environment);
        assert_eq!(
            arguments,
            ["--rcfile", "/data/terminal/integration/veshell.bash"]
        );
        assert_eq!(
            variables["VESHELL_TERMINAL_HISTORY"],
            "/data/terminal/u/history"
        );

        let (arguments, variables) =
            shell_invocation("/usr/bin/zsh", scripts, history, "veshell_u", &environment);
        assert!(arguments.is_empty());
        assert_eq!(variables["ZDOTDIR"], "/data/terminal/integration/zsh");
        assert_eq!(variables["VESHELL_ZDOTDIR"], "/home/me/.zsh");

        let (_, variables) =
            shell_invocation("/usr/bin/fish", scripts, history, "veshell_u", &environment);
        assert_eq!(
            variables["XDG_DATA_DIRS"],
            "/data/terminal/integration/fish:/usr/local/share:/usr/share"
        );
        assert_eq!(variables["VESHELL_XDG_DATA_DIRS"], "");
        assert_eq!(variables["VESHELL_FISH_HISTORY"], "veshell_u");
        assert_eq!(
            variables["VESHELL_TERMINAL_HISTORY"],
            "/data/terminal/u/history"
        );

        let (arguments, variables) =
            shell_invocation("/bin/dash", scripts, history, "veshell_u", &environment);
        assert!(arguments.is_empty());
        // Nothing keeps its commands: the tile's file does not exist.
        assert_eq!(
            variables,
            HashMap::from([("HISTFILE".to_owned(), "/dev/null".to_owned())])
        );
    }

    /// Runs `echo first`, then `echo second`, in an interactive [shell] with its
    /// script, in a home of its own; the tile is private from the start, or
    /// becomes so between the two. Gives the tile's history and the user's, or
    /// `None` without that shell here.
    fn commands_kept(
        shell: &str,
        starts_private: bool,
        becomes_private: bool,
    ) -> Option<(String, String)> {
        use std::io::Write;
        use std::process::{Command, Stdio};

        let home = std::env::temp_dir().join(format!(
            "veshell-history-{shell}-{starts_private}-{becomes_private}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&home);
        let scripts = home.join("scripts");
        install_scripts(&scripts).unwrap();
        let (history, global) = (home.join("tile"), home.join("global"));
        let configuration = format!(
            "HISTFILE='{}'\nHISTSIZE=100\nSAVEHIST=100\n",
            global.display()
        );
        for file in [".bashrc", ".zshrc"] {
            fs::write(home.join(file), &configuration).unwrap();
        }
        if !starts_private {
            fs::write(&history, "").unwrap();
        }
        let (arguments, variables) =
            shell_invocation(shell, &scripts, &history, "veshell_u", &HashMap::new());
        let spawned = Command::new(shell)
            .args(arguments)
            .arg("-i")
            .env_clear()
            .env("PATH", std::env::var_os("PATH").unwrap_or_default())
            .env("HOME", &home)
            .env("TERM", "dumb")
            .envs(variables)
            .current_dir(&home)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            // Out of the terminal the tests may run in.
            .process_group(0)
            .spawn();
        let Ok(mut child) = spawned else {
            fs::remove_dir_all(&home).unwrap();
            return None;
        };
        let remove = if becomes_private {
            format!(" command rm -f '{}'\n", history.display())
        } else {
            String::new()
        };
        child
            .stdin
            .take()
            .unwrap()
            .write_all(format!("echo first\n{remove}echo second\nexit\n").as_bytes())
            .unwrap();
        child.wait().unwrap();
        let read = |path: &Path| fs::read_to_string(path).unwrap_or_default();
        let kept = (read(&history), read(&global));
        if starts_private || becomes_private {
            assert!(!history.exists(), "{shell} made the tile's file again");
        }
        fs::remove_dir_all(&home).unwrap();
        Some(kept)
    }

    #[test]
    fn a_private_tile_keeps_no_command() {
        for shell in ["bash", "zsh"] {
            let Some((tile, global)) = commands_kept(shell, false, false) else {
                eprintln!("skipped: no {shell} here");
                continue;
            };
            assert!(tile.contains("echo first") && tile.contains("echo second"));
            assert!(global.contains("echo first") && global.contains("echo second"));

            let (_, global) = commands_kept(shell, true, false).unwrap();
            assert_eq!(global, "", "{shell} kept a private command");

            // What bash wrote before stays; zsh writes as it ends, so nothing.
            let (_, global) = commands_kept(shell, false, true).unwrap();
            assert_eq!(global.contains("echo first"), shell == "bash", "{global}");
            assert!(!global.contains("echo second"), "{shell}: {global}");
        }
    }

    #[test]
    fn fish_history_names_are_words() {
        assert_eq!(fish_history_name("0f8a-11ee-b9d1"), "veshell_0f8a11eeb9d1");
    }

    #[test]
    fn installs_the_scripts() {
        let directory =
            std::env::temp_dir().join(format!("veshell-terminal-scripts-{}", std::process::id()));
        install_scripts(&directory).unwrap();
        assert_eq!(
            fs::read_to_string(directory.join("zsh/.zshenv")).unwrap(),
            ZSH_SCRIPT
        );
        assert!(directory
            .join("fish/fish/vendor_conf.d/veshell.fish")
            .exists());
        fs::remove_dir_all(directory).unwrap();
    }
}
