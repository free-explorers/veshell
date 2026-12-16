//! The provider of a KeePass database file (`.kdbx`, and the older `.kdb`),
//! read by Veshell itself with the `keepass` crate: no KeePass application
//! needs to run (see `docs/specifications/password_managers.md`).
//!
//! The database and its key file are the shell's settings, given as the
//! provider starts ([`DATABASE_ENV`], [`KEY_FILE_ENV`]). It is opened with its
//! master password, read only, and read again when the file changes.

use std::collections::HashMap;
use std::fs::File;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use ::keepass::db::{CustomDataItem, CustomDataValue, EntryRef, GroupRef};
use ::keepass::error::DatabaseOpenError;
use ::keepass::{Database, DatabaseKey};
use base64::prelude::{Engine, BASE64_STANDARD};

use super::contract::{Account, Capabilities, Error, Field, Secret, Status, UnlockWith};
use super::matching::{self, keepass as rules, Target};
use super::provider::Provider;

/// The environment variable naming the database file.
pub const DATABASE_ENV: &str = "VESHELL_KEEPASS_DATABASE";

/// The environment variable naming the database's key file, if it has one.
pub const KEY_FILE_ENV: &str = "VESHELL_KEEPASS_KEY_FILE";

/// How often an open database's file is looked at for a change.
const WATCH_EVERY: Duration = Duration::from_secs(2);

/// KeePassXC's group options for its browser integration, inherited from the
/// parent group unless set: `true` or `false`.
const HIDE_ENTRIES: &str = "BrowserHideEntries";
const OMIT_WWW: &str = "BrowserOmitWww";

/// KeePassXC's entry option hiding it from its browser integration.
const HIDE_ENTRY: &str = "BrowserHideEntry";

pub struct KeePassFile {
    database: Option<PathBuf>,
    key_file: Option<PathBuf>,
    open: Option<Open>,
    next_watch: Option<Instant>,
}

/// An open database: its logins, and what opens it again once it changed.
/// The passwords stay in the database, which keeps them protected until one
/// is asked for.
struct Open {
    database: Database,
    logins: Vec<Login>,
    password: Secret,
    modified: Option<SystemTime>,
}

/// A login of the database, without its password.
struct Login {
    id: String,
    title: String,
    user_name: String,
    /// Its URL field, then its additional URLs (`KP2A_URL…`).
    url: String,
    additional: Vec<String>,
    omit_www: bool,
}

impl KeePassFile {
    /// The provider of the database [database] names, opened with [key_file]
    /// too if it has one.
    pub fn new(database: Option<PathBuf>, key_file: Option<PathBuf>) -> Self {
        Self {
            database,
            key_file,
            open: None,
            next_watch: None,
        }
    }

    /// The provider of the database the environment names.
    pub fn from_env() -> Self {
        let path = |name| {
            std::env::var_os(name)
                .filter(|value| !value.is_empty())
                .map(PathBuf::from)
        };
        Self::new(path(DATABASE_ENV), path(KEY_FILE_ENV))
    }

    fn database(&self) -> Option<&Path> {
        self.database.as_deref().filter(|path| path.is_file())
    }

    fn opened(&self) -> Result<&Open, Error> {
        self.open.as_ref().ok_or(Error::Locked)
    }

    /// Reads the database with [password].
    fn read(&self, password: &Secret) -> Result<(Database, Option<SystemTime>), Error> {
        let path = self.database().ok_or(Error::Unavailable)?;
        let modified = modified(path);
        let mut key = DatabaseKey::new().with_password(password.expose());
        if let Some(key_file) = &self.key_file {
            let mut file = File::open(key_file).map_err(|_| Error::Unavailable)?;
            key = key.with_keyfile(&mut file).map_err(|_| Error::Failed)?;
        }
        let mut file = File::open(path).map_err(|_| Error::Unavailable)?;
        let database = Database::open(&mut file, key).map_err(|error| match error {
            DatabaseOpenError::Key(_) => Error::WrongPassword,
            DatabaseOpenError::Io(_) => Error::Unavailable,
            _ => Error::Failed,
        })?;
        Ok((database, modified))
    }

    fn accounts<'a>(logins: impl Iterator<Item = &'a Login>) -> Vec<Account> {
        logins
            .map(|login| Account {
                id: login.id.clone(),
                title: login.title.clone(),
                user_name: login.user_name.clone(),
            })
            .collect()
    }
}

impl Provider for KeePassFile {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            sign_in: false,
            lock: true,
            search: true,
            totp: false,
            find_may_ask: false,
        }
    }

    fn status(&mut self) -> Status {
        match (&self.open, self.database()) {
            (Some(_), _) => Status::Ready,
            (None, Some(_)) => Status::Locked,
            // No database chosen, or it is gone.
            (None, None) => Status::NotSignedIn,
        }
    }

    fn unlock(&mut self, password: Option<Secret>) -> Result<Status, Error> {
        if self.open.is_some() {
            return Ok(Status::Ready);
        }
        if self.database().is_none() {
            return Ok(Status::NotSignedIn);
        }
        let password = password.ok_or(Error::BadRequest)?;
        let (database, modified) = self.read(&password)?;
        self.open = Some(Open {
            logins: logins(&database),
            database,
            password,
            modified,
        });
        self.next_watch = Some(Instant::now() + WATCH_EVERY);
        Ok(Status::Ready)
    }

    fn lock(&mut self) -> Result<(), Error> {
        self.open = None;
        self.next_watch = None;
        Ok(())
    }

    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        let open = self.opened()?;
        let target = matching::target(target).ok_or(Error::BadRequest)?;
        let mut found: Vec<(u8, &Login)> = open
            .logins
            .iter()
            .filter(|login| {
                let additional: Vec<&str> = login.additional.iter().map(String::as_str).collect();
                let options = rules::Options {
                    omit_www: login.omit_www,
                    ..Default::default()
                };
                rules::matches(&login.url, &additional, &target, options)
            })
            .map(|login| (priority(login, &target), login))
            .collect();
        // The best first, as KeePassXC lists them; then by title.
        found.sort_by(|(a, first), (b, second)| {
            b.cmp(a)
                .then_with(|| first.title.to_lowercase().cmp(&second.title.to_lowercase()))
        });
        Ok(Self::accounts(found.into_iter().map(|(_, login)| login)))
    }

    fn search(&mut self, text: &str) -> Result<Vec<Account>, Error> {
        let open = self.opened()?;
        let text = text.trim().to_lowercase();
        let found = open.logins.iter().filter(|login| {
            text.is_empty()
                || login.title.to_lowercase().contains(&text)
                || login.user_name.to_lowercase().contains(&text)
                || login.url.to_lowercase().contains(&text)
                || login
                    .additional
                    .iter()
                    .any(|url| url.to_lowercase().contains(&text))
        });
        Ok(Self::accounts(found))
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        let open = self.opened()?;
        let login = open
            .logins
            .iter()
            .find(|login| login.id == account)
            .ok_or(Error::NotFound)?;
        match field {
            Field::UserName => Ok(Secret::new(login.user_name.clone())),
            Field::Password => {
                let entries = entries_by_id(&open.database);
                let entry = entries.get(account).ok_or(Error::NotFound)?;
                Ok(Secret::new(resolve(
                    entry.get("Password").unwrap_or_default(),
                    &entries,
                )))
            }
            Field::Totp => Err(Error::Unsupported),
        }
    }

    fn next_tick(&self) -> Option<Instant> {
        self.next_watch
    }

    /// Reads the database again once its file changed (saved by the user's
    /// KeePass application, or synchronized); locks if it no longer opens
    /// with the same key, or is gone.
    fn tick(&mut self) {
        let Some(open) = &self.open else {
            self.next_watch = None;
            return;
        };
        self.next_watch = Some(Instant::now() + WATCH_EVERY);
        let Some(path) = self.database() else {
            let _ = self.lock();
            return;
        };
        let now = modified(path);
        if now == open.modified {
            return;
        }
        let password = open.password.clone();
        match self.read(&password) {
            Ok((database, modified)) => {
                if let Some(open) = &mut self.open {
                    open.logins = logins(&database);
                    open.database = database;
                    open.modified = modified;
                }
            }
            // Being written: read again at the next look.
            Err(Error::Failed | Error::Unavailable) => {}
            Err(_) => {
                eprintln!("veshell vault-provider keepass: the database no longer opens, locked");
                let _ = self.lock();
            }
        }
    }
}

fn modified(path: &Path) -> Option<SystemTime> {
    std::fs::metadata(path)
        .and_then(|meta| meta.modified())
        .ok()
}

/// The logins KeePassXC's browser integration would offer: neither in the
/// recycle bin, nor hidden from it. One without a URL is only searched.
fn logins(database: &Database) -> Vec<Login> {
    let recycle_bin = database
        .meta
        .recyclebin_uuid
        .filter(|_| database.meta.recyclebin_enabled != Some(false));
    let by_id = entries_by_id(database);
    let mut logins = Vec::new();
    for (id, entry) in &by_id {
        let mut groups = Vec::new();
        ancestors(&entry.parent(), &mut groups);
        if groups.iter().any(|group| Some(group.id) == recycle_bin)
            || inherited(&groups, |group| group.hide_entries)
            || custom_flag(&entry.custom_data, HIDE_ENTRY) == Some(true)
        {
            continue;
        }
        let field = |name: &str| resolve(entry.get(name).unwrap_or_default(), &by_id);
        let url = field("URL");
        let additional: Vec<String> = entry
            .fields
            .keys()
            .filter(|name| rules::is_additional_url(name))
            .map(|name| field(name))
            .filter(|url| !url.is_empty())
            .collect();
        logins.push(Login {
            id: id.clone(),
            title: field("Title"),
            user_name: field("UserName"),
            url,
            additional,
            omit_www: inherited(&groups, |group| group.omit_www),
        });
    }
    logins
}

/// The entries of [database] by their id: their uuid in lower-case hex, as
/// references name them.
fn entries_by_id(database: &Database) -> HashMap<String, EntryRef<'_>> {
    database
        .iter_all_entries()
        .map(|entry| (entry.id().uuid().simple().to_string(), entry))
        .collect()
}

/// What matters of a group of an entry's: its id, and KeePassXC's options.
struct Ancestor {
    id: uuid::Uuid,
    hide_entries: Option<bool>,
    omit_www: Option<bool>,
}

/// [group] and its parents, the closest first.
fn ancestors(group: &GroupRef<'_>, into: &mut Vec<Ancestor>) {
    into.push(Ancestor {
        id: group.id().uuid(),
        hide_entries: custom_flag(&group.custom_data, HIDE_ENTRIES),
        omit_www: custom_flag(&group.custom_data, OMIT_WWW),
    });
    if let Some(parent) = group.parent() {
        ancestors(&parent, into);
    }
}

/// A KeePassXC group option: the closest group setting it decides.
fn inherited(groups: &[Ancestor], option: impl Fn(&Ancestor) -> Option<bool>) -> bool {
    groups.iter().find_map(option).unwrap_or(false)
}

/// A KeePassXC option's value. The `keepass` crate reads any value that
/// is valid base64 as binary, `true` included: it is encoded back.
fn custom_flag(data: &HashMap<String, CustomDataItem>, name: &str) -> Option<bool> {
    let value = match data.get(name)?.value.as_ref()? {
        CustomDataValue::String(value) => value.clone(),
        CustomDataValue::Binary(bytes) => BASE64_STANDARD.encode(bytes),
    };
    match value.as_str() {
        "true" => Some(true),
        "false" => Some(false),
        _ => None,
    }
}

/// A field's value, with a reference to another entry's field
/// (`{REF:P@I:<uuid>}`, as KeePass writes it for shared credentials)
/// replaced by that field, once: references are not followed further.
fn resolve(value: &str, entries: &HashMap<String, EntryRef<'_>>) -> String {
    let referenced = value
        .strip_prefix("{REF:")
        .and_then(|rest| rest.strip_suffix('}'))
        .and_then(|rest| rest.split_once("@I:"))
        .and_then(|(field, id)| {
            let name = match field.to_ascii_uppercase().as_str() {
                "T" => "Title",
                "U" => "UserName",
                "P" => "Password",
                "A" => "URL",
                "N" => "Notes",
                _ => return None,
            };
            entries.get(&id.to_ascii_lowercase())?.get(name)
        });
    referenced.unwrap_or(value).to_owned()
}

fn priority(login: &Login, target: &Target) -> u8 {
    let urls: Vec<&str> = std::iter::once(login.url.as_str())
        .chain(login.additional.iter().map(String::as_str))
        .filter(|url| !url.is_empty())
        .collect();
    rules::priority(&urls, target)
}

#[cfg(test)]
mod tests;
