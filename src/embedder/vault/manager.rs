//! The providers the user turned on, as the compositor runs them (see
//! `docs/specifications/password_managers.md`): each a child process, started
//! at its first use, that requests go to by name.
//!
//! The shell asks (`vault_*` on the platform channel) and is answered without
//! any secret. Those go from the provider to Web's helper, through here alone.

use std::collections::HashMap;
use std::io::{ErrorKind, Read, Write};
use std::os::fd::AsRawFd;
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::rc::Rc;
use std::sync::Arc;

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
use super::typing::{self, Typing};
use super::{bitwarden, keepass_file};
use crate::backend::Backend;
use crate::browser;
use crate::clipboard;
use crate::flutter_engine::platform_channels::json_method_codec::JsonMethodCodec;
use crate::flutter_engine::platform_channels::method_channel::MethodChannel;
use crate::flutter_engine::platform_channels::method_result::MethodResult;
use crate::state::State;

/// The channel the shell is told of the vaults on.
const CHANNEL: &str = "veshell/vault";

/// Veshell's own providers, the kinds of the profiles.
const KINDS: [&str; 3] = ["bitwarden", "keepass", "fake"];

/// The requests a provider may have waiting: one blocked on its user answers
/// none, and its input must not fill up.
const MAX_WAITING: usize = 32;

/// What answers the shell.
pub type Reply = Box<dyn MethodResult<Value>>;

/// The shell's settings about the vaults.
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// The vaults the user added, each read by a provider of its own.
    pub profiles: Vec<Profile>,
    /// Locks the vaults with the session.
    pub lock_with_session: bool,
}

/// A vault the user added: a Bitwarden account, a KeePass file.
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Profile {
    /// Its name in the requests, made by the shell.
    pub id: String,
    /// Its provider: one of [KINDS].
    pub kind: String,
    /// The KeePass database, and its key file if it has one.
    pub database: Option<PathBuf>,
    pub key_file: Option<PathBuf>,
}

impl Settings {
    fn profile(&self, id: &str) -> Option<&Profile> {
        self.profiles.iter().find(|profile| profile.id == id)
    }
}

/// A profile's id, safe in a path: what the shell makes (a UUID).
fn is_profile_id(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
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
    /// A login is being typed into a window.
    typing: bool,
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
    /// The one-time code a page asks.
    FillCode(Fill),
    /// A field to put on the clipboard: the shell never sees it.
    Copy(Reply),
    /// A field the user asked to see, given to the shell.
    Reveal(Reply),
}

/// How long a field copied from a vault stays on the clipboard.
const COPIED_FOR: std::time::Duration = std::time::Duration::from_secs(30);

/// A login on its way to a page or a window.
pub struct Fill {
    provider: String,
    account: String,
    into: Into,
    /// The vault gives its user name only.
    is_protected: bool,
    reply: Reply,
}

/// Where a login goes.
enum Into {
    /// [tile]'s page, filled by Web's helper, if it still shows [origin]: the
    /// site the user chose the account for.
    Page { tile: String, origin: String },
    /// Another application's window, as key presses; or a Web page's that
    /// shows no login the page's script found, while it is still on [page],
    /// the site the user chose the account for.
    Window {
        window: String,
        page: Option<String>,
    },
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

/// Follows the shell's [settings]: the provider of a profile removed ends, so
/// does one of a profile changed (another file), its next request starting
/// one with the new settings.
pub fn configure<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    settings: Settings,
) {
    let before = std::mem::replace(&mut state.vaults.settings, settings);
    let settings = &state.vaults.settings;
    let removed: Vec<String> = state
        .vaults
        .running
        .keys()
        .filter(|id| settings.profile(id).is_none() || settings.profile(id) != before.profile(id))
        .cloned()
        .collect();
    for provider in removed {
        stop(state, &provider);
    }
}

/// Forgets the profile [provider], which the user removes: its provider
/// stopped, then what it kept here (a Bitwarden account, its vault and its
/// session) deleted, whether it could sign out or not.
pub fn forget<BackendData: Backend + 'static>(state: &mut State<BackendData>, provider: &str) {
    if !is_profile_id(provider) {
        return;
    }
    let directory = bitwarden::vaults_directory().join(provider);
    stop_then(state, provider, move || {
        match std::fs::remove_dir_all(&directory) {
            Err(error) if error.kind() != ErrorKind::NotFound => {
                warn!("Password manager {directory:?} not forgotten: {error}")
            }
            _ => {}
        }
    });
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
    if may_ask(state, provider) && !asked {
        return refuse(&mut reply, "may_ask");
    }
    request(state, provider, Operation::Find { target }, reply);
}

/// Puts [account]'s [field] on the clipboard, for [`COPIED_FOR`].
pub fn copy<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    account: &str,
    field: Field,
    reply: Reply,
) {
    let operation = Operation::Get {
        account: account.to_owned(),
        field,
    };
    send(state, provider, operation, Then::Copy(reply));
}

/// Gives the shell [account]'s [field], which the user asked to see.
pub fn reveal<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    account: &str,
    field: Field,
    reply: Reply,
) {
    let operation = Operation::Get {
        account: account.to_owned(),
        field,
    };
    send(state, provider, operation, Then::Reveal(reply));
}

/// Fills the login of [tile]'s page with [account], or the one-time code it
/// asks ([is_code]).
pub fn fill<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    account: &str,
    tile: &str,
    origin: &str,
    is_code: bool,
    mut reply: Reply,
) {
    // The shell says which site, and which login, it listed the accounts for:
    // another page may have come since.
    if page_target(state, tile).as_deref() != Some(origin)
        || state.browser.login_is_code(tile) != is_code
    {
        return refuse(&mut reply, "page_changed");
    }
    let operation = Operation::Get {
        account: account.to_owned(),
        field: if is_code {
            Field::Totp
        } else {
            Field::UserName
        },
    };
    let fill = Fill {
        provider: provider.to_owned(),
        account: account.to_owned(),
        into: Into::Page {
            tile: tile.to_owned(),
            origin: origin.to_owned(),
        },
        is_protected: false,
        reply,
    };
    let then = if is_code {
        Then::FillCode(fill)
    } else {
        Then::FillUserName(fill)
    };
    send(state, provider, operation, then);
}

/// The accounts of [app] (`app://` and its desktop entry's id), the
/// application of [window], as [`accounts_of_page`]; or, for a Web page's
/// window, of its site, which [app] is then.
pub fn accounts_of_window<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    window: &str,
    app: &str,
    asked: bool,
    mut reply: Reply,
) {
    let page = window_page_origin(state, window);
    let is_page_site = page.as_deref() == Some(app);
    if !(app.starts_with("app://") && page.is_none() || is_page_site) || !is_target(app) {
        return refuse(&mut reply, "no_login");
    }
    if window_surface(state, window).is_none() {
        return refuse(&mut reply, "window_closed");
    }
    if may_ask(state, provider) && !asked {
        return refuse(&mut reply, "may_ask");
    }
    let target = app.to_owned();
    request(state, provider, Operation::Find { target }, reply);
}

/// Types [account]'s login into [window], once it has the keyboard back. A
/// Web page's window must still be on [app], the site the accounts were
/// listed for.
pub fn fill_window<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    account: &str,
    window: &str,
    app: &str,
    mut reply: Reply,
) {
    if window_surface(state, window).is_none() {
        return refuse(&mut reply, "window_closed");
    }
    let page = window_page_origin(state, window);
    if page.as_ref().is_some_and(|origin| origin != app) {
        return refuse(&mut reply, "page_changed");
    }
    if state.vaults.typing {
        return refuse(&mut reply, "busy");
    }
    let operation = Operation::Get {
        account: account.to_owned(),
        field: Field::UserName,
    };
    let fill = Fill {
        provider: provider.to_owned(),
        account: account.to_owned(),
        into: Into::Window {
            window: window.to_owned(),
            page,
        },
        is_protected: false,
        reply,
    };
    send(state, provider, operation, Then::FillUserName(fill));
}

/// The site of the Web page [window] shows, when it is a page's window.
fn window_page_origin<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    window: &str,
) -> Option<String> {
    let meta_window = state.meta_window_state.meta_windows.get(window)?;
    state.browser.page_origin(meta_window.native_tile.as_ref()?)
}

/// The surface of the meta window [window].
fn window_surface<BackendData: Backend + 'static>(
    state: &State<BackendData>,
    window: &str,
) -> Option<smithay::reexports::wayland_server::protocol::wl_surface::WlSurface> {
    let surface_id = state.meta_window_state.meta_windows.get(window)?.surface_id;
    state.surfaces.get(&surface_id).cloned()
}

/// Whether [provider] may ask its user something to find accounts.
fn may_ask<BackendData: Backend + 'static>(state: &State<BackendData>, provider: &str) -> bool {
    state
        .vaults
        .running
        .get(provider)
        .and_then(|running| running.capabilities)
        .is_none_or(|capabilities| capabilities.find_may_ask)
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

/// [tile]'s page closed with what it was filling: its script may never
/// answer.
pub fn page_closed<BackendData: Backend + 'static>(state: &mut State<BackendData>, tile: &str) {
    let ids: Vec<u64> = state
        .vaults
        .fills
        .iter()
        .filter(|(_, fill)| matches!(&fill.into, Into::Page { tile: of, .. } if of == tile))
        .map(|(id, _)| *id)
        .collect();
    for id in ids {
        filled(state, id, false);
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

/// Starts the provider of the profile [provider], which the user added.
fn start<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
) -> Result<(), String> {
    let profile = state
        .vaults
        .settings
        .profile(provider)
        .filter(|profile| is_profile_id(&profile.id) && KINDS.contains(&profile.kind.as_str()))
        .ok_or("no such profile")?;
    let executable = std::env::current_exe().map_err(|error| error.to_string())?;
    let mut command = Command::new(executable);
    for (name, path) in [
        (keepass_file::DATABASE_ENV, &profile.database),
        (keepass_file::KEY_FILE_ENV, &profile.key_file),
    ] {
        match path {
            Some(path) if profile.kind == "keepass" => command.env(name, path),
            _ => command.env_remove(name),
        };
    }
    // Each account its own directory.
    command.env(
        bitwarden::DIRECTORY_ENV,
        bitwarden::vaults_directory().join(&profile.id),
    );
    let mut child = command
        .args([crate::cli::Cli::VAULT_PROVIDER, &profile.kind])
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
    stop_then(state, provider, || {});
}

/// Stops [provider], then calls [then] once its process ended, or at once
/// if it is not running.
fn stop_then<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    provider: &str,
    then: impl FnOnce() + Send + 'static,
) {
    let Some(running) = state.vaults.running.remove(provider) else {
        then();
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
        then();
    });
    for then in waiting.into_values() {
        fail(then, &name(Error::Unavailable));
    }
    notify(state, provider);
}

fn fail(then: Then, code: &str) {
    match then {
        Then::Nothing => {}
        Then::Shell(mut reply) | Then::Copy(mut reply) | Then::Reveal(mut reply) => {
            refuse(&mut reply, code)
        }
        Then::FillUserName(mut fill)
        | Then::FillPassword(mut fill, _)
        | Then::FillCode(mut fill) => refuse(&mut fill.reply, code),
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
                            "url": account.url,
                            "hasTotp": account.has_totp,
                        })
                    })
                    .collect(),
            )));
        }
        (Then::Shell(mut reply), Outcome::Ok(Answer::Listing(listing))) => {
            let accounts: Vec<Value> = listing
                .accounts
                .into_iter()
                .map(|account| {
                    json!({
                        "id": account.id,
                        "title": account.title,
                        "userName": account.user_name,
                        "url": account.url,
                        "hasTotp": account.has_totp,
                    })
                })
                .collect();
            reply.success(Some(json!({
                "accounts": accounts,
                "readOnly": listing.read_only,
            })));
        }
        (Then::Shell(mut reply), Outcome::Ok(Answer::Entry(entry))) => {
            reply.success(Some(json!({
                "id": entry.id,
                "title": entry.title,
                "userName": entry.user_name,
                "urls": entry.urls,
                "notes": entry.notes,
                "hasPassword": entry.has_password,
                "hasTotp": entry.has_totp,
            })));
        }
        (Then::Copy(mut reply), Outcome::Ok(Answer::Secret(secret))) => {
            // The session locked meanwhile: nothing leaves the vault.
            if state.is_locked() {
                return refuse(&mut reply, "session_locked");
            }
            let text = Arc::new(Zeroizing::new(secret.expose().to_owned()));
            drop(secret);
            clipboard::set_native_clipboard_for(state, text, COPIED_FOR);
            reply.success(None);
        }
        (Then::Reveal(mut reply), Outcome::Ok(Answer::Secret(secret))) => {
            if state.is_locked() {
                return refuse(&mut reply, "session_locked");
            }
            reply.success(Some(json!(secret.expose())));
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
            give(state, fill, user_name, Some(password));
        }
        (Then::FillPassword(fill, user_name), Outcome::Error(Error::Protected)) => {
            let fill = Fill {
                is_protected: true,
                ..fill
            };
            give(state, fill, user_name, None);
        }
        (Then::FillCode(fill), Outcome::Ok(Answer::Secret(code))) => {
            give_code(state, fill, code);
        }
        (then, Outcome::Error(error)) => fail(then, &name(error)),
        // An answer of another kind, a secret the shell would get included.
        (then, _) => fail(then, &name(Error::Failed)),
    }
}

/// Gives a login to the page or the window it was chosen for, unless the
/// session locked meanwhile.
fn give<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    mut fill: Fill,
    user_name: Secret,
    password: Option<Secret>,
) {
    if state.is_locked() {
        return refuse(&mut fill.reply, "session_locked");
    }
    let (tile, origin) = match &fill.into {
        Into::Page { tile, origin } => (tile.clone(), origin.clone()),
        Into::Window { window, page } => {
            // The page may have gone to another site since.
            if page.is_some() && window_page_origin(state, window) != *page {
                return refuse(&mut fill.reply, "page_changed");
            }
            let window = window.clone();
            return type_into(state, fill, &window, user_name, password);
        }
    };
    state.vaults.last_id += 1;
    let id = state.vaults.last_id;
    state.vaults.fills.insert(id, fill);
    if browser::fill_login(state, id, &tile, &origin, user_name, password).is_err() {
        filled(state, id, false);
    }
}

/// Gives a one-time code to the page it was chosen for, unless the session
/// locked meanwhile.
fn give_code<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    mut fill: Fill,
    code: Secret,
) {
    if state.is_locked() {
        return refuse(&mut fill.reply, "session_locked");
    }
    let Into::Page { tile, origin } = &fill.into else {
        return refuse(&mut fill.reply, &name(Error::Failed));
    };
    let (tile, origin) = (tile.clone(), origin.clone());
    state.vaults.last_id += 1;
    let id = state.vaults.last_id;
    state.vaults.fills.insert(id, fill);
    if browser::fill_code(state, id, &tile, &origin, code).is_err() {
        filled(state, id, false);
    }
}

/// Types a login into [window]: the user name alone when the vault gave no
/// password.
fn type_into<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    fill: Fill,
    window: &str,
    user_name: Secret,
    password: Option<Secret>,
) {
    let Fill {
        mut reply,
        is_protected,
        ..
    } = fill;
    let Some(surface) = window_surface(state, window) else {
        return refuse(&mut reply, "window_closed");
    };
    if std::mem::replace(&mut state.vaults.typing, true) {
        return refuse(&mut reply, "busy");
    }
    let typing = Typing::new(surface, user_name, password);
    typing::start(state, typing, move |state, result| {
        state.vaults.typing = false;
        match result {
            Ok(()) if is_protected => refuse(&mut reply, &name(Error::Protected)),
            Ok(()) => reply.success(None),
            Err(stopped) => refuse(&mut reply, stopped.code()),
        }
    });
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
    fn no_vault_is_there_unless_added() {
        let settings: Settings = serde_json::from_str("{}").unwrap();
        assert!(settings.profiles.is_empty() && !settings.lock_with_session);
        let settings: Settings = serde_json::from_str(
            r#"{"profiles":[
                {"id":"1f2e","kind":"bitwarden","email":"bob@example.org"},
                {"id":"3c4d","kind":"keepass","database":"/vaults/a.kdbx",
                 "keyFile":"/keys/a.keyx"}
            ],"lockWithSession":true}"#,
        )
        .unwrap();
        assert!(settings.lock_with_session);
        assert_eq!(settings.profile("1f2e").unwrap().kind, "bitwarden");
        let keepass = settings.profile("3c4d").unwrap();
        assert_eq!(
            keepass.database.as_deref(),
            Some(Path::new("/vaults/a.kdbx"))
        );
        assert_eq!(keepass.key_file.as_deref(), Some(Path::new("/keys/a.keyx")));
        assert!(settings.profile("5e6f").is_none());
    }

    #[test]
    fn a_profile_id_is_safe_in_a_path() {
        assert!(is_profile_id("0b6c7f04-8f0c-4d32-9a51-6f0f3c2e1a77"));
        for id in ["", "..", "a/b", "a b", &"a".repeat(65)] {
            assert!(!is_profile_id(id), "{id}");
        }
    }
}
