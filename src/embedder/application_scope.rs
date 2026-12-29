//! The systemd scopes of the applications the compositor starts itself (a
//! terminal's shell, Web's helper, what opens a file), out of its own unit: what the kernel or
//! `systemd-oomd` ends there for lack of memory leaves the session.

//!
//! The process moves itself: it starts as `veshell application` ([`run`]),
//! which asks the user manager for the scope, then becomes the application. An
//! application whose scope cannot be made starts all the same.

use std::error::Error;
use std::fs;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::Command;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use zbus::zvariant::{OwnedObjectPath, Value};

use crate::cli::Cli;

/// How long an application waits for its scope before it starts without it.
const SCOPE_TIMEOUT: Duration = Duration::from_secs(5);

/// A scope in `app.slice`, made as its command starts.
pub struct ApplicationScope {
    unit: String,
}

/// A new scope for [application].
pub fn new(application: &str) -> ApplicationScope {
    let id = uuid::Uuid::new_v4().simple().to_string();
    ApplicationScope {
        unit: format!("app-veshell-{application}-{}.scope", &id[..12]),
    }
}

impl ApplicationScope {
    pub fn unit(&self) -> &str {
        &self.unit
    }

    /// The arguments to give Veshell's own executable
    /// ([`crate::cli::own_executable`]), before the application's command. It
    /// execs it: the application keeps the process and its open descriptors.
    pub fn arguments(&self) -> [String; 2] {
        [Cli::APPLICATION.to_owned(), self.unit.clone()]
    }
}

/// `veshell application`: moves this process to the scope [unit], gives it an
/// application's OOM score, then becomes [command]. Returns only when
/// [command] cannot be run, with the exit code of a shell.
pub fn run(unit: &str, command: &[String]) -> i32 {
    score_as_application();
    if let Err(error) = enter(unit) {
        eprintln!("veshell: {unit} not started, going on without it: {error}");
    }
    let error = Command::new(&command[0]).args(&command[1..]).exec();
    eprintln!("veshell: {}: {error}", command[0]);
    127
}

/// Moves this process to the new scope [unit], waiting for the user manager
/// no longer than [`SCOPE_TIMEOUT`].
fn enter(unit: &str) -> Result<(), Box<dyn Error>> {
    let address = user_bus(
        std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from),
        std::env::var("DBUS_SESSION_BUS_ADDRESS").ok(),
    )
    .ok_or("no user bus")?;
    let deadline = Instant::now() + SCOPE_TIMEOUT;
    let (sender, receiver) = mpsc::channel();
    let name = unit.to_owned();
    // A manager that hangs may never answer: the thread ends with the exec.
    std::thread::spawn(move || {
        let _ = sender.send(start_scope(&address, &name).map_err(|error| error.to_string()));
    });
    receiver.recv_timeout(SCOPE_TIMEOUT)??;
    // The scope is only queued by then: the application must not start a
    // process before it has moved.
    while !is_in(unit, &fs::read_to_string("/proc/self/cgroup")?) {
        if Instant::now() >= deadline {
            return Err("it takes too long".into());
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    Ok(())
}

/// Whether [cgroups], a `/proc/<pid>/cgroup`, is of a process of [unit].
fn is_in(unit: &str, cgroups: &str) -> bool {
    cgroups
        .lines()
        .any(|line| line.rsplit('/').next() == Some(unit))
}

/// Asks the user manager, on the bus at [address], for the scope [unit] with
/// this process in it.
fn start_scope(address: &str, unit: &str) -> zbus::Result<()> {
    let connection = zbus::blocking::connection::Builder::address(address)?.build()?;
    let start = |outlives_kills: bool| {
        let mut properties = vec![
            ("PIDs", Value::from(vec![std::process::id()])),
            ("Slice", Value::from("app.slice")),
            ("CollectMode", Value::from("inactive-or-failed")),
        ];
        if outlives_kills {
            // A process ended for lack of memory leaves the others.
            properties.push(("OOMPolicy", Value::from("continue")));
        }
        let others: Vec<(&str, Vec<(&str, Value)>)> = Vec::new();
        connection
            .call_method(
                Some("org.freedesktop.systemd1"),
                "/org/freedesktop/systemd1",
                Some("org.freedesktop.systemd1.Manager"),
                "StartTransientUnit",
                &(unit, "fail", properties, others),
            )?
            .body()
            .deserialize::<OwnedObjectPath>()
            .map(|_| ())
    };
    // Before systemd 253 a scope has no such policy, and is refused with it.
    start(true).or_else(|_| start(false))
}

/// The address of the user manager's bus: the one of [runtime], the user's
/// runtime directory, rather than [session], which may be a bus of its own
/// without a manager (`dbus-run-session`).
///
/// Not the manager's private socket, which `systemd-run` uses: zbus panics on
/// the messages it sends, whose sender is no name of a bus.
fn user_bus(runtime: Option<PathBuf>, session: Option<String>) -> Option<String> {
    runtime
        .map(|runtime| runtime.join("bus"))
        .filter(|socket| socket.exists())
        .map(|socket| format!("unix:path={}", socket.display()))
        .or(session)
}

/// The score adjustment systemd gives the applications of a user.
const APPLICATION_SCORE: i32 = 200;

/// The compositor has a lower OOM score than the applications
/// (`extra/assets/veshell.service.in`), which what it starts inherits. This
/// process, and those it starts from now on, may be ended before the
/// compositor, as any application: it keeps its score if it is higher.
pub fn score_as_application() {
    raise_score(std::process::id());
}

fn raise_score(pid: u32) {
    let path = format!("/proc/{pid}/oom_score_adj");
    let current = fs::read_to_string(&path)
        .ok()
        .and_then(|score| score.trim().parse::<i32>().ok());
    if current.is_some_and(|current| current < APPLICATION_SCORE) {
        // Raising a score needs no privilege.
        let _ = fs::write(&path, APPLICATION_SCORE.to_string());
    }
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
    fn finds_the_bus_of_the_user_manager() {
        let runtime =
            std::env::temp_dir().join(format!("veshell-scope-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(&runtime).unwrap();
        let session = Some("unix:path=/tmp/nested".to_owned());
        let without_bus = user_bus(Some(runtime.clone()), session.clone());
        fs::write(runtime.join("bus"), "").unwrap();
        let with_bus = user_bus(Some(runtime.clone()), session.clone());
        fs::remove_dir_all(&runtime).unwrap();
        assert_eq!(without_bus, session);
        assert_eq!(
            with_bus,
            Some(format!("unix:path={}", runtime.join("bus").display()))
        );
        assert_eq!(user_bus(None, None), None);
    }

    #[test]
    fn a_bus_that_does_not_answer_gives_no_scope() {
        let socket =
            std::env::temp_dir().join(format!("veshell-scope-{}", uuid::Uuid::new_v4().simple()));
        // Left by one that died: nothing listens on it.
        drop(std::os::unix::net::UnixListener::bind(&socket).unwrap());
        let started = start_scope(
            &format!("unix:path={}", socket.display()),
            "app-veshell-test-0.scope",
        );
        fs::remove_file(&socket).unwrap();
        assert!(started.is_err());
    }

    #[test]
    fn tells_the_unit_of_a_process() {
        let cgroups = "0::/user.slice/user@1000.service/app.slice/app-veshell-terminal-1.scope\n";
        assert!(is_in("app-veshell-terminal-1.scope", cgroups));
        assert!(!is_in("app-veshell-terminal-2.scope", cgroups));
        assert!(!is_in("app.slice", cgroups));
    }

    #[test]
    fn raises_a_score_and_never_lowers_one() {
        let mut child = Command::new("sleep")
            .arg("30")
            .stdout(Stdio::null())
            .spawn()
            .unwrap();
        let inherited = score(child.id());
        raise_score(child.id());
        let raised = score(child.id());
        fs::write(format!("/proc/{}/oom_score_adj", child.id()), "900").unwrap();
        raise_score(child.id());
        let kept = score(child.id());
        let _ = child.kill();
        let _ = child.wait();
        assert_eq!(raised, inherited.max(APPLICATION_SCORE));
        assert_eq!(kept, 900);
    }
}
