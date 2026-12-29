//! The systemd scopes of the applications the compositor starts itself (a
//! terminal's shell, Web's helper), out of its own unit: what the kernel or
//! `systemd-oomd` ends there for lack of memory leaves the session.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::OnceLock;

/// A scope in `app.slice`, made as its command starts.
pub struct ApplicationScope {
    unit: String,
}

/// A new scope for [application], or none without a systemd user manager: the
/// application then stays with the compositor.
pub fn new(application: &str) -> Option<ApplicationScope> {
    has_systemd_user_manager().then(|| {
        let id = uuid::Uuid::new_v4().simple().to_string();
        ApplicationScope {
            unit: format!("app-veshell-{application}-{}.scope", &id[..12]),
        }
    })
}

impl ApplicationScope {
    pub fn unit(&self) -> &str {
        &self.unit
    }

    /// The command to put before the application's own. `systemd-run --scope`
    /// execs it: it keeps the process and its open descriptors.
    pub fn command(&self) -> Vec<String> {
        let mut command: Vec<String> = [
            "systemd-run",
            "--user",
            "--scope",
            "--quiet",
            "--collect",
            "--slice=app.slice",
        ]
        .map(str::to_owned)
        .to_vec();
        command.push(format!("--unit={}", self.unit));
        if scopes_outlive_kills() {
            // A process ended for lack of memory leaves the others.
            command.push("--property=OOMPolicy=continue".to_owned());
        }
        command.push("--".to_owned());
        command
    }
}

fn has_systemd_user_manager() -> bool {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .is_some_and(|runtime| has_user_manager_in(&runtime))
        && find_in_path("systemd-run").is_some()
}

/// Whether a user manager listens in [runtime]: a session bus alone may have
/// none (`dbus-run-session`), and `systemd-run` would then run nothing.
fn has_user_manager_in(runtime: &Path) -> bool {
    runtime.join("systemd").join("private").exists()
}

fn find_in_path(program: &str) -> Option<PathBuf> {
    std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths)
            .map(|path| path.join(program))
            .find(|path| path.is_file())
    })
}

/// The score adjustment systemd gives the applications of a user.
const APPLICATION_SCORE: i32 = 200;

/// The compositor has a lower OOM score than the applications
/// (`extra/assets/veshell.service.in`), which what it starts inherits.
/// Process [pid], and those it starts from now on, may be ended before the
/// compositor, as any application: it keeps its score if it is higher.
pub fn score_as_application(pid: u32) {
    let path = format!("/proc/{pid}/oom_score_adj");
    let current = fs::read_to_string(&path)
        .ok()
        .and_then(|score| score.trim().parse::<i32>().ok());
    if current.is_some_and(|current| current < APPLICATION_SCORE) {
        // Raising a score needs no privilege.
        let _ = fs::write(&path, APPLICATION_SCORE.to_string());
    }
}

/// Whether a systemd scope can go on when the kernel ends one of its
/// processes for lack of memory (`OOMPolicy=continue`): from systemd 253 on.
/// An older `systemd-run` refuses the property, and runs nothing.
fn scopes_outlive_kills() -> bool {
    static ANSWER: OnceLock<bool> = OnceLock::new();
    *ANSWER.get_or_init(|| {
        Command::new("systemd-run")
            .arg("--version")
            .output()
            .ok()
            .and_then(|output| systemd_version(&String::from_utf8_lossy(&output.stdout)))
            .is_some_and(|version| version >= 253)
    })
}

/// The major version in what `systemd-run --version` prints
/// (`systemd 252 (252.39-1~deb12u1)`).
fn systemd_version(output: &str) -> Option<u32> {
    let version = output.strip_prefix("systemd ")?;
    let end = version
        .find(|character: char| !character.is_ascii_digit())
        .unwrap_or(version.len());
    version[..end].parse().ok()
}

#[cfg(test)]
mod tests {
    use std::process::Stdio;

    use super::*;

    fn score(pid: u32) -> i32 {
        fs::read_to_string(format!("/proc/{pid}/oom_score_adj"))
            .unwrap()
            .trim()
            .parse()
            .unwrap()
    }

    #[test]
    fn a_session_bus_alone_is_not_a_user_manager() {
        let runtime =
            std::env::temp_dir().join(format!("veshell-scope-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(runtime.join("systemd")).unwrap();
        fs::write(runtime.join("bus"), "").unwrap();
        let with_bus = has_user_manager_in(&runtime);
        fs::write(runtime.join("systemd").join("private"), "").unwrap();
        let with_manager = has_user_manager_in(&runtime);
        fs::remove_dir_all(&runtime).unwrap();
        assert!(!with_bus);
        assert!(with_manager);
    }

    #[test]
    fn reads_the_version_of_systemd() {
        assert_eq!(
            systemd_version("systemd 252 (252.39-1~deb12u1)\n+PAM"),
            Some(252)
        );
        assert_eq!(systemd_version("systemd 262~rc1 (262)"), Some(262));
        assert_eq!(systemd_version(""), None);
    }

    #[test]
    fn raises_a_score_and_never_lowers_one() {
        let mut child = Command::new("sleep")
            .arg("30")
            .stdout(Stdio::null())
            .spawn()
            .unwrap();
        let inherited = score(child.id());
        score_as_application(child.id());
        let raised = score(child.id());
        fs::write(format!("/proc/{}/oom_score_adj", child.id()), "900").unwrap();
        score_as_application(child.id());
        let kept = score(child.id());
        let _ = child.kill();
        let _ = child.wait();
        assert_eq!(raised, inherited.max(APPLICATION_SCORE));
        assert_eq!(kept, 900);
    }
}
