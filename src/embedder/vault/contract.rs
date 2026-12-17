//! The contract between the compositor and a password manager's provider (see
//! `docs/specifications/password_managers.md`): one JSON object per line,
//! requests on the provider's standard input, messages on its standard output.

use std::fmt;

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

/// The version of the contract, told in [`Message::Hello`].
pub const VERSION: u32 = 1;

/// A password, a one-time code or a key: cleared when dropped, and never shown
/// by `Debug`, so that no log can hold one.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Secret(Zeroizing<String>);

impl Secret {
    pub fn new(value: impl Into<String>) -> Self {
        Self(Zeroizing::new(value.into()))
    }

    /// The secret itself, where it is used.
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for Secret {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("Secret(…)")
    }
}

/// A request, answered by the [`Message::Answer`] of the same [id](Self::id).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Request {
    pub id: u64,
    #[serde(flatten)]
    pub operation: Operation,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Operation {
    Status,
    /// Signs in to an account, when [`Capabilities::sign_in`] says so: each
    /// call starts again from the [password], with the [step] the previous
    /// answer asked for, if any.
    SignIn {
        /// The account's server: `https://vault.bitwarden.com`,
        /// `https://vault.bitwarden.eu` or a self-hosted one's address.
        server: String,
        email: String,
        password: Secret,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step: Option<SignInStep>,
    },
    /// Forgets the account signed in to, and the vault kept of it.
    SignOut,
    /// Opens the vault: with the master password when
    /// [`Capabilities::unlock`] says so, else the manager asks by itself.
    /// Answers the status at once; a later one comes as [`Message::Status`].
    Unlock {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        password: Option<Secret>,
    },
    /// Makes the vault, empty, opened with the master [password], when
    /// [`Capabilities::create`] says so: the KeePass file the settings name,
    /// which must not be there yet. Answers the status.
    Create {
        password: Secret,
    },
    Lock,
    /// Synchronizes the open vault with its manager now, when
    /// [`Capabilities::sync`] says so. Answers the status once done.
    Sync,
    /// The accounts of [target](is_target): an origin
    /// (`https://example.org`) or an application (`app://<application id>`).
    Find {
        target: String,
    },
    /// The accounts matching a free text.
    Search {
        text: String,
    },
    /// One field of an account `find` or `search` answered.
    Get {
        account: String,
        field: Field,
    },
    /// All the entries matching a free text, as the manager's own application
    /// lists them (those `find` leaves out included), when
    /// [`Capabilities::edit`] says so.
    Entries {
        text: String,
    },
    /// An entry, without its password.
    Entry {
        account: String,
    },
    /// Writes an entry: a new one, or one `entries` answered. Answers it.
    Save {
        entry: EntryChange,
    },
    /// Deletes an entry: to the manager's recycle bin or trash.
    Delete {
        account: String,
    },
}

/// What signing in needs next, as [`SignIn`] asked.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SignInStep {
    /// Asks for the second step's code to be sent by e-mail.
    SendEmail,
    /// The second step's code.
    Code { method: Method, code: Secret },
    /// The code the server sent by e-mail to verify a new device.
    NewDeviceCode { code: Secret },
}

/// A way to give the second step's code.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Method {
    /// An authenticator application's code.
    Authenticator,
    /// A code sent by e-mail.
    Email,
    /// The code a YubiKey types.
    #[serde(rename = "yubikey")]
    YubiKey,
}

/// Where signing in stands.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "next", rename_all = "snake_case")]
pub enum SignIn {
    /// Signed in: the vault is in [status].
    Done { status: Status },
    /// The account asks for a second step, in one of [methods].
    SecondStep { methods: Vec<Method> },
    /// The code was sent by e-mail.
    EmailSent,
    /// The server verifies this new device: it sent a code by e-mail.
    NewDeviceCode,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Field {
    UserName,
    Password,
    /// The one-time code of the moment.
    Totp,
}

/// What a provider says.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Message {
    /// The first message.
    Hello {
        version: u32,
        capabilities: Capabilities,
    },
    Answer {
        id: u64,
        #[serde(flatten)]
        outcome: Outcome,
    },
    /// The vault's status changed by itself.
    Status { status: Status },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    Ok(Answer),
    Error(Error),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Answer {
    Status(Status),
    SignIn(SignIn),
    Accounts(Vec<Account>),
    Secret(Secret),
    Listing(Listing),
    Entry(EntryDetails),
}

/// What a provider can do beyond the required operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Capabilities {
    pub unlock: UnlockWith,
    /// Veshell signs in to the account ([`Operation::SignIn`]).
    #[serde(default)]
    pub sign_in: bool,
    /// Its entries are listed, read and written ([`Operation::Entries`],
    /// [`Operation::Save`], [`Operation::Delete`]).
    #[serde(default)]
    pub edit: bool,
    /// The vault can be made from nothing ([`Operation::Create`]).
    #[serde(default)]
    pub create: bool,
    #[serde(default)]
    pub lock: bool,
    /// The vault is synchronized with its manager on demand
    /// ([`Operation::Sync`]).
    #[serde(default)]
    pub sync: bool,
    #[serde(default)]
    pub search: bool,
    #[serde(default)]
    pub totp: bool,
    /// A `find` may make the manager ask the user something: it must follow
    /// an action of theirs.
    #[serde(default)]
    pub find_may_ask: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UnlockWith {
    /// The manager asks by itself.
    Manager,
    /// Veshell asks for the master password and gives it.
    Password,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    NotInstalled,
    NotRunning,
    NotSignedIn,
    Locked,
    Ready,
}

/// An account, without any secret.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Account {
    pub id: String,
    pub title: String,
    pub user_name: String,
    /// Its first address, if it has one.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub url: String,
    /// It has a one-time code, which `get` gives.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub has_totp: bool,
}

/// The entries `entries` found, and whether the vault can be changed here.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Listing {
    pub accounts: Vec<Account>,
    /// Written by its own application only (a KeePass file of an older
    /// format): `save` and `delete` are refused.
    #[serde(default)]
    pub read_only: bool,
}

/// An entry, as the manager's application shows it, without its password.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EntryDetails {
    pub id: String,
    pub title: String,
    pub user_name: String,
    /// Its addresses, the main one first.
    #[serde(default)]
    pub urls: Vec<String>,
    #[serde(default)]
    pub notes: String,
    /// It has a password, which `get` gives.
    #[serde(default)]
    pub has_password: bool,
    /// It has a one-time code, which `get` gives.
    #[serde(default)]
    pub has_totp: bool,
}

/// An entry as the user wrote it: a new one without [id](Self::id), its
/// password unchanged without [password](Self::password).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EntryChange {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub title: String,
    /// `userName` as the shell writes it.
    #[serde(default, alias = "userName")]
    pub user_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub password: Option<Secret>,
    #[serde(default)]
    pub urls: Vec<String>,
    #[serde(default)]
    pub notes: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, thiserror::Error)]
#[serde(rename_all = "snake_case")]
pub enum Error {
    #[error("the password manager is unavailable")]
    Unavailable,
    #[error("the vault is locked")]
    Locked,
    #[error("the master password is wrong")]
    WrongPassword,
    /// The second step's code, or a new device's, is wrong or too old.
    #[error("the code is wrong")]
    WrongCode,
    /// The user refused in the password manager.
    #[error("refused in the password manager")]
    Denied,
    #[error("no such account or field")]
    NotFound,
    /// The vault asks for the master password again before giving this entry.
    #[error("this entry asks for the master password again")]
    Protected,
    #[error("the provider cannot do this")]
    Unsupported,
    #[error("bad request")]
    BadRequest,
    /// The vault is written by its own application only.
    #[error("the vault is read only here")]
    ReadOnly,
    #[error("the password manager failed")]
    Failed,
}

/// Whether [target] is one `find` takes: an HTTPS origin (or `http` on
/// `localhost`), or an application.
pub fn is_target(target: &str) -> bool {
    let (scheme, rest) = match target.split_once("://") {
        Some(parts) => parts,
        None => return false,
    };
    // An origin or an id, nothing after: no path, query, user or space.
    let plain = !rest.is_empty()
        && !rest
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || "/?#@\\".contains(c));
    let host = rest.split(':').next().unwrap_or_default();
    plain
        && match scheme {
            "https" | "app" => true,
            "http" => host == "localhost",
            _ => false,
        }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_are_tagged_lines() {
        let line = r#"{"id":3,"op":"get","account":"a","field":"password"}"#;
        let request: Request = serde_json::from_str(line).unwrap();
        assert_eq!(
            request,
            Request {
                id: 3,
                operation: Operation::Get {
                    account: "a".into(),
                    field: Field::Password
                }
            }
        );
        assert_eq!(serde_json::to_string(&request).unwrap(), line);
        assert_eq!(
            serde_json::from_str::<Request>(r#"{"id":1,"op":"unlock"}"#)
                .unwrap()
                .operation,
            Operation::Unlock { password: None }
        );
    }

    #[test]
    fn answers_are_tagged_lines() {
        for (outcome, line) in [
            (
                Outcome::Ok(Answer::Status(Status::NotSignedIn)),
                r#"{"type":"answer","id":1,"ok":{"status":"not_signed_in"}}"#,
            ),
            (
                Outcome::Ok(Answer::Secret(Secret::new("s"))),
                r#"{"type":"answer","id":1,"ok":{"secret":"s"}}"#,
            ),
            (
                Outcome::Error(Error::WrongPassword),
                r#"{"type":"answer","id":1,"error":"wrong_password"}"#,
            ),
        ] {
            let message = Message::Answer { id: 1, outcome };
            assert_eq!(serde_json::to_string(&message).unwrap(), line);
            assert_eq!(serde_json::from_str::<Message>(line).unwrap(), message);
        }
    }

    #[test]
    fn debug_never_shows_a_secret() {
        let request = Operation::Unlock {
            password: Some(Secret::new("hunter2")),
        };
        assert!(!format!("{request:?}").contains("hunter2"));
        let request = Operation::SignIn {
            server: "https://vault.bitwarden.com".into(),
            email: "alice@example.org".into(),
            password: Secret::new("hunter2"),
            step: Some(SignInStep::Code {
                method: Method::Authenticator,
                code: Secret::new("424242"),
            }),
        };
        let shown = format!("{request:?}");
        assert!(!shown.contains("hunter2") && !shown.contains("424242"));
    }

    #[test]
    fn signing_in_is_tagged_lines() {
        let line = r#"{"id":2,"op":"sign_in","server":"https://vault.bitwarden.eu","email":"a@b.c","password":"p","step":{"kind":"code","method":"email","code":"123456"}}"#;
        let request: Request = serde_json::from_str(line).unwrap();
        assert_eq!(serde_json::to_string(&request).unwrap(), line);
        for (outcome, line) in [
            (
                Outcome::Ok(Answer::SignIn(SignIn::SecondStep {
                    methods: vec![Method::Authenticator, Method::YubiKey],
                })),
                r#"{"type":"answer","id":1,"ok":{"sign_in":{"next":"second_step","methods":["authenticator","yubikey"]}}}"#,
            ),
            (
                Outcome::Ok(Answer::SignIn(SignIn::Done {
                    status: Status::Ready,
                })),
                r#"{"type":"answer","id":1,"ok":{"sign_in":{"next":"done","status":"ready"}}}"#,
            ),
        ] {
            let message = Message::Answer { id: 1, outcome };
            assert_eq!(serde_json::to_string(&message).unwrap(), line);
        }
    }

    #[test]
    fn targets_are_secure_origins_and_applications() {
        for target in [
            "https://example.org",
            "https://example.org:8443",
            "http://localhost:3000",
            "app://com.valvesoftware.Steam",
        ] {
            assert!(is_target(target), "{target}");
        }
        for target in [
            "http://example.org",
            "http://localhost.example.org",
            "https://",
            "https://example.org/login",
            "https://example.org@evil.org",
            "file://host",
            "example.org",
        ] {
            assert!(!is_target(target), "{target}");
        }
    }
}
