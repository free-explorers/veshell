//! Minimal PAM client used by the lock screen.
//!
//! Each authentication attempt runs one PAM transaction (`pam_start` ->
//! `pam_authenticate` -> `pam_end`) in a process of its own, [`run_helper`].
//! Modules start programs and wait for them (`pam_unix` has `unix_chkpwd`
//! check the password), which cannot work in the compositor: while a process
//! started by the shell runs, the Dart VM has a thread in `wait()` that takes
//! the exit status of any child. `pam_unix` then finds no child to wait for,
//! and rejects a correct password.
//!
//! A worker thread of the compositor relays between the helper and the loop:
//! the helper writes an [`AuthEvent`] per line on its output, and reads the
//! answer to a prompt as a JSON string on a line of its input. A prompt blocks
//! both until the shell answers it, or until the answer channel is dropped,
//! which ends the helper. The result is an event too, never the helper's exit
//! status, which the Dart VM may take as well.

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;

use serde::{Deserialize, Serialize};
use smithay::reexports::calloop::channel;
use tracing::{debug, warn};
use zeroize::Zeroizing;

use crate::cli::{own_executable, Cli};

/// PAM service of the password stack (`/etc/pam.d/veshell`).
pub const PASSWORD_SERVICE: &str = "veshell";
/// PAM service of the fingerprint stack (`/etc/pam.d/veshell-fingerprint`).
pub const FINGERPRINT_SERVICE: &str = "veshell-fingerprint";

const PAM_SUCCESS: c_int = 0;
const PAM_BUF_ERR: c_int = 5;
const PAM_AUTH_ERR: c_int = 7;
const PAM_CONV_ERR: c_int = 19;

const PAM_PROMPT_ECHO_OFF: c_int = 1;
const PAM_PROMPT_ECHO_ON: c_int = 2;
const PAM_ERROR_MSG: c_int = 3;
const PAM_TEXT_INFO: c_int = 4;

#[repr(C)]
struct PamMessage {
    msg_style: c_int,
    msg: *const c_char,
}

#[repr(C)]
struct PamResponse {
    resp: *mut c_char,
    resp_retcode: c_int,
}

type ConvFn = unsafe extern "C" fn(
    num_msg: c_int,
    msg: *mut *const PamMessage,
    resp: *mut *mut PamResponse,
    appdata_ptr: *mut c_void,
) -> c_int;

#[repr(C)]
struct PamConv {
    conv: Option<ConvFn>,
    appdata_ptr: *mut c_void,
}

#[link(name = "pam")]
extern "C" {
    /// `pam_start`, reading the services of `confdir` unless it is null.
    fn pam_start_confdir(
        service_name: *const c_char,
        user: *const c_char,
        pam_conversation: *const PamConv,
        confdir: *const c_char,
        pamh: *mut *mut c_void,
    ) -> c_int;
    fn pam_authenticate(pamh: *mut c_void, flags: c_int) -> c_int;
    fn pam_end(pamh: *mut c_void, pam_status: c_int) -> c_int;
    fn pam_strerror(pamh: *mut c_void, errnum: c_int) -> *const c_char;
}

/// Which PAM stack a message comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuthSource {
    Password,
    Fingerprint,
}

impl AuthSource {
    pub fn as_str(self) -> &'static str {
        match self {
            AuthSource::Password => "password",
            AuthSource::Fingerprint => "fingerprint",
        }
    }
}

/// Final result of one PAM transaction.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum AuthOutcome {
    Success,
    /// The credentials were rejected (`PAM_AUTH_ERR`).
    Rejected,
    /// Any other PAM failure, with PAM's own description.
    Failed(String),
    /// The stack cannot run for this user (no fingerprint enrolled, no reader).
    Unavailable,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum AuthEvent {
    /// PAM asks for input. `echo` is false for secrets.
    Prompt {
        message: String,
        echo: bool,
    },
    Info(String),
    Error(String),
    Finished(AuthOutcome),
}

/// A message from a worker, tagged so the loop can drop stale ones.
#[derive(Debug, Clone)]
pub struct AuthMessage {
    pub generation: u64,
    pub source: AuthSource,
    pub event: AuthEvent,
}

/// Answers the pending prompt of a worker. Dropping it cancels the transaction
/// at its next prompt.
pub struct Responder(mpsc::Sender<String>);

impl Responder {
    pub fn respond(&self, response: String) -> bool {
        self.0.send(response).is_ok()
    }
}

struct Conversation {
    generation: u64,
    source: AuthSource,
    events: channel::Sender<AuthMessage>,
    responses: mpsc::Receiver<String>,
}

impl Conversation {
    fn send(&self, event: AuthEvent) -> bool {
        self.events
            .send(AuthMessage {
                generation: self.generation,
                source: self.source,
                event,
            })
            .is_ok()
    }
}

/// Starts one PAM transaction of `service` for `user` on a worker thread.
pub fn spawn(
    source: AuthSource,
    service: &'static str,
    user: String,
    generation: u64,
    events: channel::Sender<AuthMessage>,
) -> Responder {
    let (sender, responses) = mpsc::channel();
    let conversation = Conversation {
        generation,
        source,
        events,
        responses,
    };
    let spawned = std::thread::Builder::new()
        .name(format!("pam-{}", source.as_str()))
        .spawn(move || {
            let outcome = if source == AuthSource::Fingerprint && !fingerprint_enrolled(&user) {
                AuthOutcome::Unavailable
            } else {
                let mut helper = Command::new(own_executable());
                helper.args([Cli::LOCK_AUTH, service, &user]);
                authenticate(helper, &conversation)
            };
            debug!(source = source.as_str(), ?outcome, "PAM transaction ended");
            conversation.send(AuthEvent::Finished(outcome));
        });
    if let Err(error) = spawned {
        warn!(?error, "Failed to spawn the PAM worker");
    }
    Responder(sender)
}

/// Runs one transaction in `helper`, relaying its messages and the answers.
fn authenticate(mut helper: Command, conversation: &Conversation) -> AuthOutcome {
    let mut child = match helper.stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
        Ok(child) => child,
        Err(error) => {
            warn!(?error, "Failed to start the PAM helper");
            return AuthOutcome::Failed(error.to_string());
        }
    };
    let outcome = match (child.stdin.take(), child.stdout.take()) {
        (Some(input), Some(output)) => relay(BufReader::new(output), input, conversation),
        _ => None,
    };
    // Its pipes are closed: it ends. Only to leave no zombie; the Dart VM may
    // have taken its status already.
    let _ = child.wait();
    outcome.unwrap_or_else(|| {
        // Cancelled, or the helper died.
        AuthOutcome::Failed("Authentication was interrupted".into())
    })
}

/// The helper's result; `None` if it ended without one, or if the prompt it
/// waits on was cancelled.
fn relay(
    mut output: impl BufRead,
    mut input: impl Write,
    conversation: &Conversation,
) -> Option<AuthOutcome> {
    let mut line = Vec::new();
    loop {
        line.clear();
        if output.read_until(b'\n', &mut line).ok()? == 0 {
            return None;
        }
        // A PAM module may write to the output too.
        let Ok(event) = serde_json::from_slice::<AuthEvent>(&line) else {
            continue;
        };
        if let AuthEvent::Finished(outcome) = event {
            return Some(outcome);
        }
        let prompt = matches!(event, AuthEvent::Prompt { .. });
        if !conversation.send(event) {
            return None;
        }
        if prompt {
            let answer = Zeroizing::new(conversation.responses.recv().ok()?);
            // Room for every byte escaped: growing would leave copies behind.
            let mut line = Zeroizing::new(Vec::with_capacity(answer.len() * 6 + 3));
            serde_json::to_writer(&mut *line, &*answer).ok()?;
            line.push(b'\n');
            input.write_all(&line).ok()?;
        }
    }
}

/// The helper process: one transaction of `service` for `user`, its messages
/// on the standard output and the answers on the standard input.
pub fn run_helper(service: &str, user: &str) -> i32 {
    run_transaction(service, user, None)
}

/// `directory` holds the services instead of the system's, for the tests.
fn run_transaction(service: &str, user: &str, directory: Option<&CStr>) -> i32 {
    // The reader must not stay open after a compositor that died.
    // SAFETY: a plain system call.
    unsafe { libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM) };
    let outcome = transaction(service, user, directory);
    i32::from(!write_event(&AuthEvent::Finished(outcome)))
}

fn write_event(event: &AuthEvent) -> bool {
    let Ok(event) = serde_json::to_string(event) else {
        return false;
    };
    // On a line of its own even after a module's text that did not end one:
    // the compositor would not see the prompt, and both would wait.
    let line = format!("\n{event}\n");
    let mut output = std::io::stdout().lock();
    output
        .write_all(line.as_bytes())
        .and_then(|()| output.flush())
        .is_ok()
}

/// The compositor's answer to a prompt; `None` once it cancelled.
fn read_answer() -> Option<String> {
    let mut line = Zeroizing::new(Vec::new());
    std::io::stdin().lock().read_until(b'\n', &mut line).ok()?;
    serde_json::from_slice(&line).ok()
}

fn transaction(service: &str, user: &str, directory: Option<&CStr>) -> AuthOutcome {
    let (Ok(service), Ok(user)) = (CString::new(service), CString::new(user)) else {
        return AuthOutcome::Failed("invalid service or user name".into());
    };
    let conv = PamConv {
        conv: Some(converse),
        appdata_ptr: std::ptr::null_mut(),
    };
    let mut handle: *mut c_void = std::ptr::null_mut();
    // SAFETY: every pointer outlives the transaction: they live on this stack
    // frame, or the caller's, until `pam_end` returns.
    unsafe {
        let status = pam_start_confdir(
            service.as_ptr(),
            user.as_ptr(),
            &conv,
            directory.map_or(std::ptr::null(), CStr::as_ptr),
            &mut handle,
        );
        if status != PAM_SUCCESS {
            return AuthOutcome::Failed(error_string(handle, status));
        }
        let status = pam_authenticate(handle, 0);
        let outcome = match status {
            PAM_SUCCESS => AuthOutcome::Success,
            PAM_AUTH_ERR => AuthOutcome::Rejected,
            _ => AuthOutcome::Failed(error_string(handle, status)),
        };
        pam_end(handle, status);
        outcome
    }
}

unsafe fn error_string(handle: *mut c_void, status: c_int) -> String {
    let text = pam_strerror(handle, status);
    if text.is_null() {
        return format!("PAM error {status}");
    }
    CStr::from_ptr(text).to_string_lossy().into_owned()
}

/// The PAM conversation callback.
///
/// Linux-PAM passes `msg` as an array of `num_msg` pointers. The response
/// array and its strings are allocated with `malloc`: PAM frees them.
unsafe extern "C" fn converse(
    num_msg: c_int,
    msg: *mut *const PamMessage,
    resp: *mut *mut PamResponse,
    _appdata_ptr: *mut c_void,
) -> c_int {
    if num_msg <= 0 || msg.is_null() || resp.is_null() {
        return PAM_CONV_ERR;
    }
    let count = num_msg as usize;
    let responses = libc::calloc(count, std::mem::size_of::<PamResponse>()) as *mut PamResponse;
    if responses.is_null() {
        return PAM_BUF_ERR;
    }

    for index in 0..count {
        let message = &**msg.add(index);
        let text = if message.msg.is_null() {
            String::new()
        } else {
            CStr::from_ptr(message.msg).to_string_lossy().into_owned()
        };
        let reply = match message.msg_style {
            PAM_PROMPT_ECHO_OFF | PAM_PROMPT_ECHO_ON => {
                let echo = message.msg_style == PAM_PROMPT_ECHO_ON;
                if !write_event(&AuthEvent::Prompt {
                    message: text,
                    echo,
                }) {
                    free_responses(responses, count);
                    return PAM_CONV_ERR;
                }
                // Cancelled: end here, and not with an error, which the stack
                // would count as a failed attempt (`pam_faillock`).
                let Some(answer) = read_answer() else {
                    std::process::exit(1);
                };
                let copy = secret_to_c(answer);
                if copy.is_null() {
                    free_responses(responses, count);
                    return PAM_BUF_ERR;
                }
                copy
            }
            PAM_ERROR_MSG => {
                write_event(&AuthEvent::Error(text));
                std::ptr::null_mut()
            }
            PAM_TEXT_INFO => {
                write_event(&AuthEvent::Info(text));
                std::ptr::null_mut()
            }
            _ => {
                free_responses(responses, count);
                return PAM_CONV_ERR;
            }
        };
        (*responses.add(index)).resp = reply;
    }

    *resp = responses;
    PAM_SUCCESS
}

/// Copies `secret` into a `malloc`ed C string for PAM and wipes the Rust copy.
fn secret_to_c(secret: String) -> *mut c_char {
    let mut bytes = secret.into_bytes();
    // An interior NUL cannot be represented: PAM would see a truncated secret.
    let copy = if bytes.contains(&0) {
        std::ptr::null_mut()
    } else {
        // SAFETY: the buffer has room for the bytes and the terminating NUL.
        unsafe {
            let copy = libc::malloc(bytes.len() + 1) as *mut u8;
            if !copy.is_null() {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), copy, bytes.len());
                *copy.add(bytes.len()) = 0;
            }
            copy as *mut c_char
        }
    };
    wipe(&mut bytes);
    copy
}

fn wipe(bytes: &mut [u8]) {
    for byte in bytes.iter_mut() {
        // Volatile so the compiler cannot drop the wipe of a dying buffer.
        unsafe { std::ptr::write_volatile(byte, 0) };
    }
}

unsafe fn free_responses(responses: *mut PamResponse, count: usize) {
    for index in 0..count {
        let reply = (*responses.add(index)).resp;
        if !reply.is_null() {
            let length = libc::strlen(reply);
            for offset in 0..length {
                std::ptr::write_volatile(reply.add(offset), 0);
            }
            libc::free(reply as *mut c_void);
        }
    }
    libc::free(responses as *mut c_void);
}

/// Whether fprintd has at least one enrolled finger for `user`.
///
/// The fingerprint stack only runs when this is true: without an enrolled
/// finger `pam_fprintd` fails at once, and without fprintd the service is
/// pointless.
fn fingerprint_enrolled(user: &str) -> bool {
    let result: zbus::Result<bool> = zbus::block_on(async {
        let connection = zbus::Connection::system().await?;
        let manager = zbus::Proxy::new(
            &connection,
            "net.reactivated.Fprint",
            "/net/reactivated/Fprint/Manager",
            "net.reactivated.Fprint.Manager",
        )
        .await?;
        let device: zbus::zvariant::OwnedObjectPath = manager.call("GetDefaultDevice", &()).await?;
        let device = zbus::Proxy::new(
            &connection,
            "net.reactivated.Fprint",
            device,
            "net.reactivated.Fprint.Device",
        )
        .await?;
        let fingers: Vec<String> = device.call("ListEnrolledFingers", &(user,)).await?;
        Ok(!fingers.is_empty())
    });
    match result {
        Ok(enrolled) => enrolled,
        Err(error) => {
            debug!(?error, "No fingerprint available for the lock screen");
            false
        }
    }
}

/// Login name and display name of the user running the compositor.
pub fn current_user() -> (String, String) {
    // SAFETY: `getpwuid_r` writes into the buffers we own.
    unsafe {
        let mut passwd: libc::passwd = std::mem::zeroed();
        let mut buffer = vec![0 as c_char; 16 * 1024];
        let mut result: *mut libc::passwd = std::ptr::null_mut();
        let status = libc::getpwuid_r(
            libc::getuid(),
            &mut passwd,
            buffer.as_mut_ptr(),
            buffer.len(),
            &mut result,
        );
        if status != 0 || result.is_null() || passwd.pw_name.is_null() {
            let name = std::env::var("USER").unwrap_or_default();
            return (name.clone(), name);
        }
        let name = CStr::from_ptr(passwd.pw_name)
            .to_string_lossy()
            .into_owned();
        let gecos = if passwd.pw_gecos.is_null() {
            String::new()
        } else {
            CStr::from_ptr(passwd.pw_gecos)
                .to_string_lossy()
                .into_owned()
        };
        (name.clone(), display_name_from_gecos(&gecos, &name))
    }
}

/// The full name is the first comma-separated GECOS field; fall back to the
/// login name when it is empty.
fn display_name_from_gecos(gecos: &str, login: &str) -> String {
    let full_name = gecos.split(',').next().unwrap_or("").trim();
    if full_name.is_empty() {
        login.to_string()
    } else {
        full_name.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn display_name_uses_the_first_gecos_field() {
        assert_eq!(
            display_name_from_gecos("Ada Lovelace,,,", "ada"),
            "Ada Lovelace"
        );
    }

    #[test]
    fn display_name_falls_back_to_the_login() {
        assert_eq!(display_name_from_gecos("", "ada"), "ada");
        assert_eq!(display_name_from_gecos(" ,room", "ada"), "ada");
    }

    #[test]
    fn secrets_with_an_interior_nul_are_refused() {
        assert!(secret_to_c("a\0b".to_string()).is_null());
    }

    #[test]
    fn secrets_are_copied_with_a_terminator() {
        let copy = secret_to_c("hunter2".to_string());
        assert!(!copy.is_null());
        unsafe {
            assert_eq!(CStr::from_ptr(copy).to_str().unwrap(), "hunter2");
            libc::free(copy as *mut c_void);
        }
    }

    const DIRECTORY_ENV: &str = "VESHELL_TEST_PAM_DIRECTORY";
    const SERVICE: &str = "test";

    /// Runs the test `name` of this binary in a process of its own, with the
    /// PAM services of `directory`.
    fn rerun(name: &str, directory: &std::ffi::OsStr) -> Command {
        let mut command = Command::new(std::env::current_exe().unwrap());
        command
            .args(["--exact", &format!("lock::pam::tests::{name}")])
            .args(["--nocapture", "--test-threads=1"])
            .env(DIRECTORY_ENV, directory);
        command
    }

    /// Not a test by itself: the helper of the tests below.
    #[test]
    fn helper_process() {
        let Some(directory) = std::env::var_os(DIRECTORY_ENV) else {
            return;
        };
        let directory = CString::new(directory.into_encoded_bytes()).unwrap();
        std::process::exit(run_transaction(SERVICE, "nobody", Some(&directory)));
    }

    /// One attempt in a helper, answering `password`.
    fn attempt(directory: &std::ffi::OsStr, password: &str) -> AuthOutcome {
        let (events, _receiver) = channel::channel();
        let (answers, responses) = mpsc::channel();
        answers.send(password.to_string()).unwrap();
        let conversation = Conversation {
            generation: 0,
            source: AuthSource::Password,
            events,
            responses,
        };
        authenticate(rerun("helper_process", directory), &conversation)
    }

    /// A service which, like `pam_unix`, has a program check the password.
    fn service() -> tempfile::TempDir {
        let directory = tempfile::tempdir().unwrap();
        let check = directory.path().join("check");
        std::fs::write(&check, "test \"$(tr -d '\\0')\" = 'pass \"é\\word'\n").unwrap();
        std::fs::write(
            directory.path().join(SERVICE),
            format!(
                "auth required pam_exec.so quiet expose_authtok /bin/sh {}\n",
                check.display()
            ),
        )
        .unwrap();
        directory
    }

    #[test]
    fn a_password_is_checked_while_another_thread_reaps_every_child() {
        if let Some(directory) = std::env::var_os(DIRECTORY_ENV) {
            return check_while_reaping(&directory);
        }
        // Alone in a process: it takes the children of the other tests.
        let directory = service();
        let output = rerun(
            "a_password_is_checked_while_another_thread_reaps_every_child",
            directory.path().as_os_str(),
        )
        .output()
        .unwrap();
        assert!(
            output.status.success(),
            "{}{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    fn check_while_reaping(directory: &std::ffi::OsStr) {
        // As the Dart VM does while a process the shell started runs.
        std::thread::spawn(|| loop {
            // SAFETY: a plain system call.
            if unsafe { libc::wait(std::ptr::null_mut()) } < 0 {
                std::thread::yield_now();
            }
        });
        for _ in 0..20 {
            assert_eq!(attempt(directory, "pass \"é\\word"), AuthOutcome::Success);
        }
        assert_ne!(attempt(directory, "wrong"), AuthOutcome::Success);
    }

    #[test]
    fn a_cancelled_prompt_ends_the_helper() {
        let directory = service();
        let (events, _receiver) = channel::channel();
        let (answers, responses) = mpsc::channel();
        drop(answers);
        let conversation = Conversation {
            generation: 0,
            source: AuthSource::Password,
            events,
            responses,
        };
        let outcome = authenticate(
            rerun("helper_process", directory.path().as_os_str()),
            &conversation,
        );
        assert!(matches!(outcome, AuthOutcome::Failed(_)));
    }
}
