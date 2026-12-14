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
    /// Opens the vault: with the master password when
    /// [`Capabilities::unlock`] says so, else the manager asks by itself.
    /// Answers the status at once; a later one comes as [`Message::Status`].
    Unlock {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        password: Option<Secret>,
    },
    Lock,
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
    Accounts(Vec<Account>),
    Secret(Secret),
}

/// What a provider can do beyond the required operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Capabilities {
    pub unlock: UnlockWith,
    #[serde(default)]
    pub lock: bool,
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
