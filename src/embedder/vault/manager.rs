//! The providers the user turned on, as the compositor runs them (see
//! `docs/specifications/password_managers.md`): each a child process, started
//! at its first use, that requests go to by name.
//!
//! The shell asks (`vault_*` on the platform channel) and is answered without
//! any secret. Those go from the provider to Web's helper, through here alone.

use std::collections::{BTreeSet, HashMap};
use std::io::{ErrorKind, Read, Write};
use std::os::fd::AsRawFd;
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::rc::Rc;

use serde::Deserialize;
use serde_json::{json, Value};
use smithay::reexports::calloop::generic::Generic;
use smithay::reexports::calloop::{Interest, Mode, PostAction};
use tracing::{info, warn};
use zeroize::Zeroizing;

use super::contract::{
    is_target, Answer, Capabilities, Error, Field, Message, Operation, Outcome, Request, Secret,
    SignIn, Status, VERSION,
};
use super::keepass_file;
use crate::backend::Backend;
use crate::browser;
use crate::flutter_engine::platform_channels::json_method_codec::JsonMethodCodec;
use crate::flutter_engine::platform_channels::method_channel::MethodChannel;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

/// The channel the shell is told of the vaults on.
const CHANNEL: &str = "veshell/vault";

/// Veshell's own providers.
const PROVIDERS: [&str; 4] = ["keepassxc", "keepass", "bitwarden", "fake"];

/// The requests a provider may have waiting: one blocked on its user answers
/// none, and its input must not fill up.
const MAX_WAITING: usize = 32;

/// What answers the shell.
pub type Reply = Box<dyn MethodResult<Value>>;

/// The shell's settings about the vaults.
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// The providers turned on.
    pub providers: BTreeSet<String>,
    /// Locks the vaults with the session.
    pub lock_with_session: bool,
    /// The KeePass file the keepass provider reads.
    pub keepass: KeePassSettings,
}

/// The KeePass database and its key file, as the user chose them.
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct KeePassSettings {
    pub database: Option<PathBuf>,
    pub key_file: Option<PathBuf>,
}

#[derive(Default)]
pub struct Vaults {
    settings: Settings,
    running: HashMap<String, Running>,
    /// The requests sent so far, to name the next one, and the processes
    /// started, to tell one from the next of the same name.
    last_id: u64,
    /// The logins Web's helper is filling.
    fills: HashMap<u64, Fill>,
}

struct Running {
    /// Which start of it this is.
    instance: u64,
    child: Child,
    input: ChildStdin,
    capabilities: Option<Capabilities>,
    status: Option<Status>,
    waiting: HashMap<u64, Then>,
}

/// What an answer is for.
enum Then {
    /// Nobody: its status is what matters.
    Nothing,
    Shell(Reply),
    /// The user name of a login to fill, then its password.
    FillUserName(Fill),
    FillPassword(Fill, Secret),
}

/// A login on its way to a page.
pub struct Fill {
    provider: String,
    account: String,
    tile: String,
    /// The site the user chose the account for.
    origin: String,
    /// The vault gives its user name only.
    is_protected: bool,
    reply: Reply,
}

/// Why a request is refused before any provider sees it, if it is: while the
/// session is locked, a vault only tells its status and locks.
fn refusal(is_locked: bool, operation: &Operation) -> Option<&'static str> {
    (is_locked && !matches!(operation, Operation::Status | Operation::Lock))
        .then_some("session_locked")
}

/// The name of [value] in the contract, for the shell.
fn name(value: impl serde::Serialize) -> String {
    serde_json::to_value(value)
        .ok()
        .and_then(|value| value.as_str().map(str::to_owned))
        .unwrap_or_default()
}

fn refuse(reply: &mut Reply, code: &str) {
    reply.error(code.to_owned(), String::new(), None);
}

/// What the shell knows of a vault.
fn description(status: Option<Status>, capabilities: Option<Capabilities>) -> Value {
    json!({
        "status": status.map(name).unwrap_or_else(|| "unavailable".to_owned()),
        "capabilities": capabilities,
    })
}

/// Follows the shell's [settings]: a provider turned off ends.
pub fn configure<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    settings: Settings,
) {
    // Another file: the provider reading the first one stops, its next
    // request starting one with the new file.
    let keepass_changed = state.vaults.settings.keepass != settings.keepass;
    state.vaults.settings = settings;
    let removed: Vec<String> = state
        .vaults
        .running
        .keys()
        .filter(|provider| {
            !state.vaults.settings.providers.contains(*provider)
                || (keepass_changed && *provider == "keepass")
        })
        .cloned()
        .collect();
    for provider in removed {
        stop(state, &provider);
    }
}

/// The session locks: so do the vaults when the user wants it.
pub fn session_locked<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if !state.vaults.settings.lock_with_session {
        return;
    }
    let providers: Vec<String> = state.vaults.running.keys().cloned().collect();
    for provider in providers {
        send(state, &provider, Operation::Lock, Then::Nothing);
    }
}

/// Asks [provider] for [operation], for the shell.
pub fn request<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    operation: Operation,
    reply: Reply,
) {
    send(state, provider, operation, Then::Shell(reply));
}

/// The accounts of the site [tile]'s page shows a login of. Without an action
/// of the user's ([asked]), only a provider that asks them nothing is.
pub fn accounts_of_page<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    tile: &str,
    asked: bool,
    mut reply: Reply,
) {
    let Some(target) = page_target(state, tile) else {
        return refuse(&mut reply, "no_login");
    };
    let may_ask = state
        .vaults
        .running
        .get(provider)
        .and_then(|running| running.capabilities)
        .is_none_or(|capabilities| capabilities.find_may_ask);
    if may_ask && !asked {
        return refuse(&mut reply, "may_ask");
    }
    request(state, provider, Operation::Find { target }, reply);
}

/// Fills the login of [tile]'s page with [account].
pub fn fill<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    account: &str,
    tile: &str,
    origin: &str,
    mut reply: Reply,
) {
    // The shell says which site it listed the accounts for: another page may
    // have come since.
    if page_target(state, tile).as_deref() != Some(origin) {
        return refuse(&mut reply, "page_changed");
    }
    let operation = Operation::Get {
        account: account.to_owned(),
        field: Field::UserName,
    };
    let fill = Fill {
        provider: provider.to_owned(),
        account: account.to_owned(),
        tile: tile.to_owned(),
        origin: origin.to_owned(),
        is_protected: false,
        reply,
    };
    send(state, provider, operation, Then::FillUserName(fill));
}

/// Web's helper [filled] the login it was given under [id], or could not.
pub fn filled<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: u64,
    filled: bool,
) {
    let Some(mut fill) = state.vaults.fills.remove(&id) else {
        return;
    };
    match (filled, fill.is_protected) {
        (true, false) => fill.reply.success(None),
        (_, true) => refuse(&mut fill.reply, &name(Error::Protected)),
        (false, false) => refuse(&mut fill.reply, "page_changed"),
    }
}

/// Web's helper ended with what it was filling.
pub fn helper_stopped<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let ids: Vec<u64> = state.vaults.fills.keys().copied().collect();
    for id in ids {
        filled(state, id, false);
    }
}

fn page_target<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    tile: &str,
) -> Option<String> {
    state
        .browser
        .login_origin(tile)
        .filter(|origin| is_target(origin))
        .map(str::to_owned)
}

fn send<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    operation: Operation,
    then: Then,
) {
    if let Some(code) = refusal(state.is_locked(), &operation) {
        return fail(then, code);
    }
    if !state.vaults.running.contains_key(provider) {
        if let Err(error) = start(state, provider) {
            warn!("Password manager {provider}: {error}");
            return fail(then, &name(Error::Unavailable));
        }
    }
    state.vaults.last_id += 1;
    let id = state.vaults.last_id;
    let Some(running) = state.vaults.running.get_mut(provider) else {
        return fail(then, &name(Error::Unavailable));
    };
    if running.waiting.len() >= MAX_WAITING {
        return fail(then, "busy");
    }
    let Ok(line) = serde_json::to_vec(&Request { id, operation }) else {
        return fail(then, &name(Error::Failed));
    };
    let mut line = Zeroizing::new(line);
    line.push(b'\n');
    running.waiting.insert(id, then);
    if running.input.write_all(&line).is_err() {
        stop(state, provider);
    }
}

/// Starts [provider], which the user turned on.
fn start<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
) -> Result<(), String> {
    if !PROVIDERS.contains(&provider) || !state.vaults.settings.providers.contains(provider) {
        return Err("it is not turned on".into());
    }
    let executable = std::env::current_exe().map_err(|error| error.to_string())?;
    let mut command = Command::new(executable);
    if provider == "keepass" {
        let keepass = &state.vaults.settings.keepass;
        for (name, path) in [
            (keepass_file::DATABASE_ENV, &keepass.database),
            (keepass_file::KEY_FILE_ENV, &keepass.key_file),
        ] {
            match path {
                Some(path) => command.env(name, path),
                None => command.env_remove(name),
            };
        }
    }
    let mut child = command
        .args([crate::cli::Cli::VAULT_PROVIDER, provider])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|error| error.to_string())?;
    let (Some(input), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
        return Err("no pipe to it".into());
    };
    info!(
        "Password manager {provider} started, pid {pid}",
        pid = child.id()
    );
    state.vaults.last_id += 1;
    let instance = state.vaults.last_id;
    state.vaults.running.insert(
        provider.to_owned(),
        Running {
            instance,
            child,
            input,
            capabilities: None,
            status: None,
            waiting: HashMap::new(),
        },
    );
    listen(state, provider, instance, output).inspect_err(|_| stop(state, provider))
}

fn listen<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    instance: u64,
    output: ChildStdout,
) -> Result<(), String> {
    let fd = output.as_raw_fd();
    unsafe {
        let flags = libc::fcntl(fd, libc::F_GETFL);
        if flags < 0 || libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) < 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
    }
    let provider = provider.to_owned();
    let mut pending = Zeroizing::new(Vec::new());
    state
        .loop_handle
        .insert_source(
            Generic::new(output, Interest::READ, Mode::Level),
            move |_, output, state: &mut State<BackendData>| {
                let mut buffer = Zeroizing::new([0u8; 8192]);
                // Only read here.
                let output = unsafe { output.get_mut() };
                let mut ended = false;
                loop {
                    match output.read(&mut buffer[..]) {
                        Ok(0) => {
                            ended = true;
                            break;
                        }
                        Ok(read) => pending.extend_from_slice(&buffer[..read]),
                        Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                        Err(error) if error.kind() == ErrorKind::Interrupted => {}
                        Err(_) => {
                            ended = true;
                            break;
                        }
                    }
                }
                while let Some(end) = pending.iter().position(|byte| *byte == b'\n') {
                    let line: Zeroizing<Vec<u8>> = Zeroizing::new(pending.drain(..=end).collect());
                    if !is_running(state, &provider, instance) {
                        return Ok(PostAction::Remove);
                    }
                    match serde_json::from_slice::<Message>(&line) {
                        Ok(message) => handle(state, &provider, message),
                        // Without the error's text: it may quote the line.
                        Err(_) => warn!("Password manager {provider}: unreadable message"),
                    }
                }
                if !is_running(state, &provider, instance) {
                    return Ok(PostAction::Remove);
                }
                if ended {
                    warn!("Password manager {provider} ended");
                    stop(state, &provider);
                    return Ok(PostAction::Remove);
                }
                Ok(PostAction::Continue)
            },
        )
        .map(|_| ())
        .map_err(|error| error.to_string())
}

fn is_running<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    provider: &str,
    instance: u64,
) -> bool {
    state
        .vaults
        .running
        .get(provider)
        .is_some_and(|running| running.instance == instance)
}

/// [provider] ends with its input, and what it had to answer fails. The next
/// request starts it again if it is still turned on.
fn stop<BackendData: Backend + 'static>(state: &mut State<BackendData>, provider: &str) {
    let Some(running) = state.vaults.running.remove(provider) else {
        return;
    };
    let Running {
        mut child,
        input,
        waiting,
        ..
    } = running;
    drop(input);
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    for then in waiting.into_values() {
        fail(then, &name(Error::Unavailable));
    }
    notify(state, provider);
}

fn fail(then: Then, code: &str) {
    match then {
        Then::Nothing => {}
        Then::Shell(mut reply) => refuse(&mut reply, code),
        Then::FillUserName(mut fill) | Then::FillPassword(mut fill, _) => {
            refuse(&mut fill.reply, code)
        }
    }
}

fn handle<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    message: Message,
) {
    match message {
        Message::Hello {
            version,
            capabilities,
        } => {
            if version != VERSION {
                warn!("Password manager {provider}: unknown version {version}");
                return stop(state, provider);
            }
            if let Some(running) = state.vaults.running.get_mut(provider) {
                running.capabilities = Some(capabilities);
            }
        }
        Message::Status { status } => set_status(state, provider, status),
        Message::Answer { id, outcome } => {
            let Some(then) = state
                .vaults
                .running
                .get_mut(provider)
                .and_then(|running| running.waiting.remove(&id))
            else {
                return;
            };
            match &outcome {
                Outcome::Ok(Answer::Status(status))
                | Outcome::Ok(Answer::SignIn(SignIn::Done { status })) => {
                    set_status(state, provider, *status)
                }
                // Halfway through signing in, nothing changed yet.
                Outcome::Ok(Answer::SignIn(_)) => {}
                // Accounts are only answered by an open vault.
                Outcome::Ok(_) => set_status(state, provider, Status::Ready),
                Outcome::Error(Error::Locked) => set_status(state, provider, Status::Locked),
                Outcome::Error(_) => {}
            }
            answered(state, provider, then, outcome);
        }
    }
}

fn answered<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    then: Then,
    outcome: Outcome,
) {
    match (then, outcome) {
        (Then::Nothing, _) => {}
        (Then::Shell(mut reply), Outcome::Ok(Answer::Status(status))) => {
            let capabilities = state
                .vaults
                .running
                .get(provider)
                .and_then(|running| running.capabilities);
            reply.success(Some(description(Some(status), capabilities)));
        }
        (Then::Shell(mut reply), Outcome::Ok(Answer::SignIn(sign_in))) => {
            reply.success(serde_json::to_value(sign_in).ok());
        }
        (Then::Shell(mut reply), Outcome::Ok(Answer::Accounts(accounts))) => {
            reply.success(Some(Value::Array(
                accounts
                    .into_iter()
                    .map(|account| {
                        json!({
                            "id": account.id,
                            "title": account.title,
                            "userName": account.user_name,
                        })
                    })
                    .collect(),
            )));
        }
        (Then::FillUserName(fill), Outcome::Ok(Answer::Secret(user_name))) => {
            let operation = Operation::Get {
                account: fill.account.clone(),
                field: Field::Password,
            };
            let provider = fill.provider.clone();
            send(
                state,
                &provider,
                operation,
                Then::FillPassword(fill, user_name),
            );
        }
        (Then::FillPassword(fill, user_name), Outcome::Ok(Answer::Secret(password))) => {
            give_page(state, fill, user_name, Some(password));
        }
        (Then::FillPassword(fill, user_name), Outcome::Error(Error::Protected)) => {
            let fill = Fill {
                is_protected: true,
                ..fill
            };
            give_page(state, fill, user_name, None);
        }
        (then, Outcome::Error(error)) => fail(then, &name(error)),
        // An answer of another kind, a secret the shell would get included.
        (then, _) => fail(then, &name(Error::Failed)),
    }
}

/// Gives a login to the page it was chosen for, unless the session locked
/// meanwhile.
fn give_page<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    mut fill: Fill,
    user_name: Secret,
    password: Option<Secret>,
) {
    if state.is_locked() {
        return refuse(&mut fill.reply, "session_locked");
    }
    state.vaults.last_id += 1;
    let id = state.vaults.last_id;
    let (tile, origin) = (fill.tile.clone(), fill.origin.clone());
    state.vaults.fills.insert(id, fill);
    if browser::fill_login(state, id, &tile, &origin, user_name, password).is_err() {
        filled(state, id, false);
    }
}

fn set_status<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    status: Status,
) {
    let Some(running) = state.vaults.running.get_mut(provider) else {
        return;
    };
    if running.status.replace(status) != Some(status) {
        notify(state, provider);
    }
}

/// Tells the shell what [provider]'s vault became.
fn notify<BackendData: Backend + 'static>(state: &mut State<BackendData>, provider: &str) {
    let running = state.vaults.running.get(provider);
    let mut vault = description(
        running.and_then(|running| running.status),
        running.and_then(|running| running.capabilities),
    );
    vault["provider"] = json!(provider);
    let Some(engine) = state.flutter_engine.as_mut() else {
        return;
    };
    MethodChannel::new(
        engine.binary_messenger.clone(),
        CHANNEL.to_owned(),
        Rc::new(JsonMethodCodec::new()),
    )
    .invoke_method("vault_changed", Some(Box::new(vault)), None);
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::*;

    #[test]
    fn a_locked_session_only_hears_of_status_and_lock() {
        for operation in [Operation::Status, Operation::Lock] {
            assert_eq!(refusal(true, &operation), None);
        }
        for operation in [
            Operation::Unlock { password: None },
            Operation::Find {
                target: "https://example.org".into(),
            },
            Operation::Search { text: "a".into() },
            Operation::Get {
                account: "1".into(),
                field: Field::Password,
            },
        ] {
            assert_eq!(refusal(true, &operation), Some("session_locked"));
            assert_eq!(refusal(false, &operation), None);
        }
    }

    #[test]
    fn the_shell_reads_the_contract_s_names() {
        assert_eq!(name(Error::WrongPassword), "wrong_password");
        assert_eq!(name(Status::NotSignedIn), "not_signed_in");
        assert_eq!(description(None, None)["status"], "unavailable");
    }

    #[test]
    fn no_provider_is_on_unless_said_so() {
        let settings: Settings = serde_json::from_str("{}").unwrap();
        assert!(settings.providers.is_empty() && !settings.lock_with_session);
        let settings: Settings =
            serde_json::from_str(r#"{"providers":["fake"],"lockWithSession":true}"#).unwrap();
        assert!(settings.providers.contains("fake") && settings.lock_with_session);
    }

    #[test]
    fn the_keepass_file_is_the_users_choice() {
        let settings: Settings = serde_json::from_str("{}").unwrap();
        assert_eq!(settings.keepass, KeePassSettings::default());
        let settings: Settings = serde_json::from_str(
            r#"{"keepass":{"database":"/vaults/a.kdbx","keyFile":"/keys/a.keyx"}}"#,
        )
        .unwrap();
        assert_eq!(
            settings.keepass.database.as_deref(),
            Some(Path::new("/vaults/a.kdbx"))
        );
        assert_eq!(
            settings.keepass.key_file.as_deref(),
            Some(Path::new("/keys/a.keyx"))
        );
    }
}
