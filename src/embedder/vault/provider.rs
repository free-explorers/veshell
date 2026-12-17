//! What every provider of Veshell's shares: reading the requests, answering
//! them one at a time, and protecting the process that holds the secrets.

use std::io::{self, BufRead, Write};
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::time::Instant;

use zeroize::Zeroizing;

use super::contract::{
    is_target, Account, Answer, Capabilities, EntryChange, EntryDetails, Error, Field, Listing,
    Message, Operation, Outcome, Request, Secret, SignIn, SignInStep, Status, VERSION,
};

/// One password manager. Calls may block (on the manager, or on the user
/// answering it): requests are answered in order.
pub trait Provider {
    fn capabilities(&self) -> Capabilities;
    fn status(&mut self) -> Status;
    fn unlock(&mut self, password: Option<Secret>) -> Result<Status, Error>;
    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error>;
    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error>;

    fn lock(&mut self) -> Result<(), Error> {
        Err(Error::Unsupported)
    }

    fn sync(&mut self) -> Result<(), Error> {
        Err(Error::Unsupported)
    }

    fn search(&mut self, _text: &str) -> Result<Vec<Account>, Error> {
        Err(Error::Unsupported)
    }

    fn sign_in(
        &mut self,
        _server: &str,
        _email: &str,
        _password: Secret,
        _step: Option<SignInStep>,
    ) -> Result<SignIn, Error> {
        Err(Error::Unsupported)
    }

    fn sign_out(&mut self) -> Result<(), Error> {
        Err(Error::Unsupported)
    }

    fn create(&mut self, _password: Secret) -> Result<Status, Error> {
        Err(Error::Unsupported)
    }

    fn entries(&mut self, _text: &str) -> Result<Listing, Error> {
        Err(Error::Unsupported)
    }

    fn entry(&mut self, _account: &str) -> Result<EntryDetails, Error> {
        Err(Error::Unsupported)
    }

    fn save(&mut self, _entry: EntryChange) -> Result<EntryDetails, Error> {
        Err(Error::Unsupported)
    }

    fn delete(&mut self, _account: &str) -> Result<(), Error> {
        Err(Error::Unsupported)
    }

    /// The vault's status changed by itself, as the [`Wake::Status`] says.
    fn status_changed(&mut self, _status: Status) {}

    /// When [`Self::tick`] is due, if it is.
    fn next_tick(&self) -> Option<Instant> {
        None
    }

    /// Frees what is not worth keeping while idle.
    fn tick(&mut self) {}
}

/// What wakes a provider up.
pub enum Wake {
    Line(Zeroizing<Vec<u8>>),
    /// The manager said its vault's status changed.
    Status(Status),
    /// Work done aside (a synchronization) waits for [`Provider::tick`].
    Tick,
    Closed,
}

/// Serves the provider [make] builds on the standard input and output, until
/// the input closes. [make] is given what tells of the vault's changes.
pub fn run<P: Provider>(make: impl FnOnce(Sender<Wake>) -> P) -> io::Result<()> {
    protect_process();
    let (wake, wakes) = mpsc::channel();
    let provider = make(wake.clone());
    std::thread::Builder::new()
        .name("vault-requests".into())
        .spawn(move || read_lines(io::stdin().lock(), &wake))?;
    serve(provider, &wakes, io::stdout().lock())
}

/// Neither a core dump nor a debugger of the same user reads the secrets.
fn protect_process() {
    let none = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    unsafe {
        libc::prctl(libc::PR_SET_DUMPABLE, 0);
        libc::setrlimit(libc::RLIMIT_CORE, &none);
    }
}

fn read_lines(mut input: impl BufRead, wake: &Sender<Wake>) {
    loop {
        let mut line = Zeroizing::new(Vec::new());
        match input.read_until(b'\n', &mut line) {
            Ok(read) if read > 0 => {
                if wake.send(Wake::Line(line)).is_err() {
                    return;
                }
            }
            _ => {
                let _ = wake.send(Wake::Closed);
                return;
            }
        }
    }
}

pub fn serve<P: Provider>(
    mut provider: P,
    wakes: &mpsc::Receiver<Wake>,
    mut output: impl Write,
) -> io::Result<()> {
    send(
        &mut output,
        &Message::Hello {
            version: VERSION,
            capabilities: provider.capabilities(),
        },
    )?;
    loop {
        let wake = match provider.next_tick() {
            None => wakes.recv().map_err(|_| RecvTimeoutError::Disconnected),
            Some(due) => wakes.recv_timeout(due.saturating_duration_since(Instant::now())),
        };
        match wake {
            Ok(Wake::Line(line)) => {
                if line.iter().all(u8::is_ascii_whitespace) {
                    continue;
                }
                let message = match serde_json::from_slice::<Request>(&line) {
                    Ok(Request { id, operation }) => Message::Answer {
                        id,
                        outcome: match answer(&mut provider, operation) {
                            Ok(answer) => Outcome::Ok(answer),
                            Err(error) => Outcome::Error(error),
                        },
                    },
                    // Without the error's text: it may quote the line.
                    Err(_) => match request_id(&line) {
                        Some(id) => Message::Answer {
                            id,
                            outcome: Outcome::Error(Error::BadRequest),
                        },
                        None => {
                            eprintln!("veshell vault-provider: unreadable request");
                            continue;
                        }
                    },
                };
                send(&mut output, &message)?;
            }
            Ok(Wake::Status(status)) => {
                provider.status_changed(status);
                send(&mut output, &Message::Status { status })?;
            }
            Ok(Wake::Tick) | Err(RecvTimeoutError::Timeout) => provider.tick(),
            Ok(Wake::Closed) | Err(RecvTimeoutError::Disconnected) => return Ok(()),
        }
    }
}

/// The id of a request that is not understood, to answer it all the same.
fn request_id(line: &[u8]) -> Option<u64> {
    #[derive(serde::Deserialize)]
    struct Id {
        id: u64,
    }
    serde_json::from_slice::<Id>(line).ok().map(|id| id.id)
}

fn answer(provider: &mut impl Provider, operation: Operation) -> Result<Answer, Error> {
    match operation {
        Operation::Status => Ok(Answer::Status(provider.status())),
        Operation::SignIn {
            server,
            email,
            password,
            step,
        } => provider
            .sign_in(&server, &email, password, step)
            .map(Answer::SignIn),
        Operation::SignOut => {
            provider.sign_out()?;
            Ok(Answer::Status(provider.status()))
        }
        Operation::Unlock { password } => provider.unlock(password).map(Answer::Status),
        Operation::Create { password } => provider.create(password).map(Answer::Status),
        Operation::Lock => {
            provider.lock()?;
            Ok(Answer::Status(provider.status()))
        }
        Operation::Sync => {
            provider.sync()?;
            Ok(Answer::Status(provider.status()))
        }
        Operation::Find { target } if !is_target(&target) => Err(Error::BadRequest),
        Operation::Find { target } => provider.find(&target).map(Answer::Accounts),
        Operation::Search { text } => provider.search(&text).map(Answer::Accounts),
        Operation::Get { account, field } => provider.get(&account, field).map(Answer::Secret),
        Operation::Entries { text } => provider.entries(&text).map(Answer::Listing),
        Operation::Entry { account } => provider.entry(&account).map(Answer::Entry),
        Operation::Save { entry } => provider.save(entry).map(Answer::Entry),
        Operation::Delete { account } => provider
            .delete(&account)
            .map(|()| Answer::Status(provider.status())),
    }
}

fn send(output: &mut impl Write, message: &Message) -> io::Result<()> {
    let mut line = Zeroizing::new(serde_json::to_vec(message)?);
    line.push(b'\n');
    output.write_all(&line)?;
    output.flush()
}

#[cfg(test)]
pub mod tests {
    use super::super::fake::Fake;
    use super::*;

    /// What [provider] says to [lines].
    pub fn talk(provider: impl Provider, lines: &[&str]) -> Vec<Message> {
        let (wake, wakes) = mpsc::channel();
        read_lines(lines.join("\n").as_bytes(), &wake);
        let mut output = Vec::new();
        serve(provider, &wakes, &mut output).unwrap();
        output
            .split(|byte| *byte == b'\n')
            .filter(|line| !line.is_empty())
            .map(|line| serde_json::from_slice(line).unwrap())
            .collect()
    }

    fn outcomes(messages: &[Message]) -> Vec<(u64, Outcome)> {
        messages
            .iter()
            .filter_map(|message| match message {
                Message::Answer { id, outcome } => Some((*id, outcome.clone())),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn a_session_from_locked_to_a_password() {
        let messages = talk(
            Fake::default(),
            &[
                r#"{"id":1,"op":"find","target":"https://example.org"}"#,
                r#"{"id":2,"op":"unlock","password":"wrong"}"#,
                r#"{"id":3,"op":"unlock","password":"master"}"#,
                r#"{"id":4,"op":"find","target":"https://example.org"}"#,
                r#"{"id":5,"op":"get","account":"1","field":"password"}"#,
                r#"{"id":6,"op":"lock"}"#,
                r#"{"id":7,"op":"get","account":"1","field":"password"}"#,
            ],
        );
        assert!(matches!(
            messages[0],
            Message::Hello {
                version: VERSION,
                ..
            }
        ));
        let alice = Account {
            id: "1".into(),
            title: "Example".into(),
            user_name: "alice".into(),
            url: "https://example.org".into(),
            has_totp: true,
        };
        assert_eq!(
            outcomes(&messages),
            [
                (1, Outcome::Error(Error::Locked)),
                (2, Outcome::Error(Error::WrongPassword)),
                (3, Outcome::Ok(Answer::Status(Status::Ready))),
                (4, Outcome::Ok(Answer::Accounts(vec![alice]))),
                (
                    5,
                    Outcome::Ok(Answer::Secret(Secret::new("alice-password")))
                ),
                (6, Outcome::Ok(Answer::Status(Status::Locked))),
                (7, Outcome::Error(Error::Locked)),
            ]
        );
    }

    #[test]
    fn a_bad_request_is_answered_and_the_next_one_too() {
        let messages = talk(
            Fake::default(),
            &[
                "not json",
                "",
                r#"{"id":1,"op":"fly"}"#,
                r#"{"id":2,"op":"find","target":"http://example.org"}"#,
                r#"{"id":3,"op":"status"}"#,
            ],
        );
        assert_eq!(
            outcomes(&messages),
            [
                (1, Outcome::Error(Error::BadRequest)),
                (2, Outcome::Error(Error::BadRequest)),
                (3, Outcome::Ok(Answer::Status(Status::Locked))),
            ]
        );
    }
}
