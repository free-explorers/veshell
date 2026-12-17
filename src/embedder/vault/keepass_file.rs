//! The provider of a KeePass database file (`.kdbx`, and the older `.kdb`),
//! read by Veshell itself with the `keepass` crate: no KeePass application
//! needs to run (see `docs/specifications/password_managers.md`).
//!
//! The database and its key file are the shell's settings, given as the
//! provider starts ([`DATABASE_ENV`], [`KEY_FILE_ENV`]). It is opened with its
//! master password, and read again when the file changes. A new database is
//! written once, empty, where the settings name one. A KDBX 4 database's
//! entries are written too, from the Helm's card: read again first if the file
//! changed, then saved whole beside it and moved over it. An older format is
//! read only here.

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use ::keepass::config::KdfConfig;
use ::keepass::db::{CustomDataItem, CustomDataValue, EntryId, EntryRef, GroupRef, Times};
use ::keepass::error::DatabaseOpenError;
use ::keepass::{Database, DatabaseKey, DatabaseVersion};
use base64::prelude::{Engine, BASE64_STANDARD};
use zeroize::Zeroizing;

use super::contract::{
    Account, Capabilities, EntryChange, EntryDetails, Error, Field, Listing, Secret, Status,
    UnlockWith,
};
use super::matching::{self, keepass as rules, Target};
use super::provider::Provider;
use super::totp::Totp;

/// The environment variable naming the database file.
pub const DATABASE_ENV: &str = "VESHELL_KEEPASS_DATABASE";

/// The environment variable naming the database's key file, if it has one.
pub const KEY_FILE_ENV: &str = "VESHELL_KEEPASS_KEY_FILE";

/// How often an open database's file is looked at for a change.
const WATCH_EVERY: Duration = Duration::from_secs(2);

/// The key derivation of a new database: Argon2id on 64 MiB, as KeePassXC's
/// own new databases, a derivation taking about half a second.
const NEW_KDF_ITERATIONS: u64 = 25;
const NEW_KDF_MEMORY: u64 = 64 * 1024 * 1024;
const NEW_KDF_PARALLELISM: u32 = 2;

/// KeePassXC's group options for its browser integration, inherited from the
/// parent group unless set: `true` or `false`.
const HIDE_ENTRIES: &str = "BrowserHideEntries";
const OMIT_WWW: &str = "BrowserOmitWww";

/// KeePassXC's entry option hiding it from its browser integration.
const HIDE_ENTRY: &str = "BrowserHideEntry";

/// The recycle bin KeePass makes, and its icon (a bin).
const RECYCLE_BIN: &str = "Recycle Bin";
const RECYCLE_BIN_ICON: usize = 43;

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
    /// Its `otp` attribute is a one-time code's.
    has_totp: bool,
}

impl Login {
    /// Its addresses: its URL, then its additional ones.
    fn urls(&self) -> impl Iterator<Item = &str> {
        std::iter::once(self.url.as_str())
            .chain(self.additional.iter().map(String::as_str))
            .filter(|url| !url.is_empty())
    }

    /// Whether [text] (in lower case) is in its title, user name or an
    /// address.
    fn contains(&self, text: &str) -> bool {
        text.is_empty()
            || self.title.to_lowercase().contains(text)
            || self.user_name.to_lowercase().contains(text)
            || self.urls().any(|url| url.to_lowercase().contains(text))
    }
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
        let key = self.key(password)?;
        let mut file = File::open(path).map_err(|_| Error::Unavailable)?;
        let database = Database::open(&mut file, key).map_err(|error| match error {
            DatabaseOpenError::Key(_) => Error::WrongPassword,
            DatabaseOpenError::Io(_) => Error::Unavailable,
            _ => Error::Failed,
        })?;
        Ok((database, modified))
    }

    /// The key of the database: [password], and its key file if it has one.
    fn key(&self, password: &Secret) -> Result<DatabaseKey, Error> {
        let mut key = DatabaseKey::new().with_password(password.expose());
        if let Some(key_file) = &self.key_file {
            let mut file = File::open(key_file).map_err(|_| Error::Unavailable)?;
            key = key.with_keyfile(&mut file).map_err(|_| Error::Failed)?;
        }
        Ok(key)
    }

    fn accounts<'a>(logins: impl Iterator<Item = &'a Login>) -> Vec<Account> {
        logins
            .map(|login| Account {
                id: login.id.clone(),
                title: login.title.clone(),
                user_name: login.user_name.clone(),
                url: login.urls().next().unwrap_or_default().to_owned(),
                has_totp: login.has_totp,
            })
            .collect()
    }

    /// The open database, if it can be written here: KDBX 4 only.
    fn writable(&self) -> Result<(), Error> {
        let open = self.opened()?;
        match open.database.config.version {
            DatabaseVersion::KDB4(_) => Ok(()),
            _ => Err(Error::ReadOnly),
        }
    }

    /// Reads the database again if its file changed since: a change is made
    /// to what is on disk, never over it.
    fn read_again(&mut self) -> Result<(), Error> {
        let open = self.opened()?;
        let path = self.database().ok_or(Error::Unavailable)?;
        if modified(path) == open.modified {
            return Ok(());
        }
        let password = open.password.clone();
        match self.read(&password) {
            Ok((database, modified)) => {
                if let Some(open) = &mut self.open {
                    open.logins = logins(&database, true);
                    open.database = database;
                    open.modified = modified;
                }
                self.writable()
            }
            Err(Error::WrongPassword) => {
                let _ = self.lock();
                Err(Error::Locked)
            }
            Err(error) => Err(error),
        }
    }

    /// Saves the open database: written whole beside its file, with its
    /// permissions, then moved over it, so that the file is never half
    /// written.
    fn write(&mut self) -> Result<(), Error> {
        let open = self.opened()?;
        let key = self.key(&open.password)?;
        let path = self.database().ok_or(Error::Unavailable)?;
        // A link's target is what changes.
        let path = fs::canonicalize(path).map_err(|_| Error::Unavailable)?;
        let permissions = fs::metadata(&path)
            .map_err(|_| Error::Unavailable)?
            .permissions();
        let name = path
            .file_name()
            .ok_or(Error::Unavailable)?
            .to_string_lossy();
        let temporary = path.with_file_name(format!(".{name}.veshell-{}", std::process::id()));
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporary)
            .map_err(|_| Error::Unavailable)?;
        let written = open
            .database
            .save(&mut file, key)
            .map_err(|_| Error::Failed)
            .and_then(|()| {
                file.flush()
                    .and_then(|()| fs::set_permissions(&temporary, permissions))
                    .and_then(|()| file.sync_all())
                    .and_then(|()| fs::rename(&temporary, &path))
                    .map_err(|_| Error::Unavailable)
            });
        if let Err(error) = written {
            let _ = fs::remove_file(&temporary);
            return Err(error);
        }
        let modified = modified(&path);
        if let Some(open) = &mut self.open {
            open.modified = modified;
            open.logins = logins(&open.database, true);
        }
        Ok(())
    }
}

impl Provider for KeePassFile {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            sign_in: false,
            edit: true,
            create: true,
            lock: true,
            sync: false,
            search: true,
            totp: true,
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
            logins: logins(&database, true),
            database,
            password,
            modified,
        });
        self.next_watch = Some(Instant::now() + WATCH_EVERY);
        Ok(Status::Ready)
    }

    /// Writes an empty database where the settings name one, never over a
    /// file, then opens it.
    fn create(&mut self, password: Secret) -> Result<Status, Error> {
        let path = self.database.clone().ok_or(Error::BadRequest)?;
        if password.expose().is_empty() || self.open.is_some() {
            return Err(Error::BadRequest);
        }
        let mut database = Database::new();
        database.config.kdf_config = new_kdf(database.config.kdf_config);
        let name = path
            .file_stem()
            .map(|stem| stem.to_string_lossy().into_owned());
        database.meta.database_name = name.clone();
        if let Some(name) = name {
            database.root_mut().name = name;
        }
        let key = self.key(&password)?;
        // The user's alone, as KeePassXC writes them.
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .map_err(|error| match error.kind() {
                ErrorKind::AlreadyExists => Error::BadRequest,
                _ => Error::Unavailable,
            })?;
        let written = database
            .save(&mut file, key)
            .map_err(|_| Error::Failed)
            .and_then(|()| {
                file.flush()
                    .and_then(|()| file.sync_all())
                    .map_err(|_| Error::Unavailable)
            });
        if let Err(error) = written {
            drop(file);
            let _ = fs::remove_file(&path);
            return Err(error);
        }
        self.unlock(Some(password))
    }

    fn entries(&mut self, text: &str) -> Result<Listing, Error> {
        let open = self.opened()?;
        let read_only = self.writable() == Err(Error::ReadOnly);
        let text = text.trim().to_lowercase();
        let mut entries: Vec<Login> = logins(&open.database, false)
            .into_iter()
            .filter(|login| login.contains(&text))
            .collect();
        entries.sort_by_cached_key(|login| login.title.to_lowercase());
        Ok(Listing {
            accounts: Self::accounts(entries.iter()),
            read_only,
        })
    }

    fn entry(&mut self, account: &str) -> Result<EntryDetails, Error> {
        let open = self.opened()?;
        let entries = entries_by_id(&open.database);
        let entry = entries.get(account).ok_or(Error::NotFound)?;
        let field = |name: &str| resolve(entry.get(name).unwrap_or_default(), &entries);
        let login = logins(&open.database, false)
            .into_iter()
            .find(|login| login.id == account)
            .ok_or(Error::NotFound)?;
        Ok(EntryDetails {
            id: account.to_owned(),
            title: field("Title"),
            user_name: field("UserName"),
            urls: login.urls().map(str::to_owned).collect(),
            notes: field("Notes"),
            has_password: !field("Password").is_empty(),
            has_totp: login.has_totp,
        })
    }

    /// Writes [change]: a new entry in the root group, or a change kept in the
    /// entry's history, as KeePassXC keeps it.
    fn save(&mut self, change: EntryChange) -> Result<EntryDetails, Error> {
        self.writable()?;
        self.read_again()?;
        if change.title.trim().is_empty() {
            return Err(Error::BadRequest);
        }
        let open = self.open.as_mut().ok_or(Error::Locked)?;
        let id = match &change.id {
            Some(id) => {
                let entry_id = entry_id(id).ok_or(Error::NotFound)?;
                let current = {
                    let entries = entries_by_id(&open.database);
                    let entry = entries.get(id.as_str()).ok_or(Error::NotFound)?;
                    let field = |name: &str| resolve(entry.get(name).unwrap_or_default(), &entries);
                    Written {
                        title: field("Title"),
                        user_name: field("UserName"),
                        notes: field("Notes"),
                        urls: logins(&open.database, false)
                            .into_iter()
                            .find(|login| &login.id == id)
                            .map(|login| login.urls().map(str::to_owned).collect())
                            .unwrap_or_default(),
                    }
                };
                if !current.differs(&change) {
                    return self.entry(id);
                }
                let mut entry = open.database.entry_mut(entry_id).ok_or(Error::NotFound)?;
                let mut tracked = entry.track_changes();
                write_fields(&mut tracked, &change, Some(&current));
                tracked.times.last_modification = Some(Times::now());
                id.clone()
            }
            None => {
                let mut root = open.database.root_mut();
                let mut entry = root.add_entry();
                write_fields(&mut entry, &change, None);
                entry.times.last_modification = Some(Times::now());
                entry.id().uuid().simple().to_string()
            }
        };
        self.write()?;
        self.entry(&id)
    }

    /// Moves [account] to the recycle bin (made if need be), or deletes it
    /// from there, or at once without a recycle bin.
    fn delete(&mut self, account: &str) -> Result<(), Error> {
        self.writable()?;
        self.read_again()?;
        let open = self.open.as_mut().ok_or(Error::Locked)?;
        let database = &mut open.database;
        let entry_id = entry_id(account).ok_or(Error::NotFound)?;
        let entry = database.entry(entry_id).ok_or(Error::NotFound)?;
        let mut groups = Vec::new();
        ancestors(&entry.parent(), &mut groups);
        let recycling = database.meta.recyclebin_enabled != Some(false);
        let bin = database.meta.recyclebin_uuid;
        let in_bin = groups.iter().any(|group| Some(group.id) == bin);
        if !recycling || in_bin {
            let mut entry = database.entry_mut(entry_id).ok_or(Error::NotFound)?;
            entry.track_changes().remove();
        } else {
            let bin = match database.recycle_bin() {
                Some(bin) => bin.id(),
                None => {
                    let mut root = database.root_mut();
                    let mut bin = root.add_group();
                    bin.name = RECYCLE_BIN.to_owned();
                    bin.set_icon_builtin(RECYCLE_BIN_ICON);
                    bin.enable_autotype = Some(false);
                    bin.enable_searching = Some(false);
                    let id = bin.id();
                    database.meta.recyclebin_uuid = Some(id.uuid());
                    database.meta.recyclebin_enabled = Some(true);
                    database.meta.recyclebin_changed = Some(Times::now());
                    id
                }
            };
            let mut entry = database.entry_mut(entry_id).ok_or(Error::NotFound)?;
            entry.move_to(bin).map_err(|_| Error::Failed)?;
            entry.times.location_changed = Some(Times::now());
        }
        self.write()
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
        let found = open.logins.iter().filter(|login| login.contains(&text));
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
            Field::Totp => {
                let entries = entries_by_id(&open.database);
                let entry = entries.get(account).ok_or(Error::NotFound)?;
                let kept = Zeroizing::new(resolve(entry.get("otp").unwrap_or_default(), &entries));
                let totp = Totp::parse(&kept).ok_or(Error::NotFound)?;
                Ok(Secret::new(totp.now()))
            }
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
                    open.logins = logins(&database, true);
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

/// Argon2id with the costs of a new database, of the Argon2 version the
/// crate writes by default ([default]'s).
fn new_kdf(default: KdfConfig) -> KdfConfig {
    match default {
        KdfConfig::Argon2 { version, .. } | KdfConfig::Argon2id { version, .. } => {
            KdfConfig::Argon2id {
                iterations: NEW_KDF_ITERATIONS,
                memory: NEW_KDF_MEMORY,
                parallelism: NEW_KDF_PARALLELISM,
                version,
            }
        }
        other => other,
    }
}

/// An entry's fields as they were before a change.
struct Written {
    title: String,
    user_name: String,
    notes: String,
    urls: Vec<String>,
}

impl Written {
    fn differs(&self, change: &EntryChange) -> bool {
        change.password.is_some()
            || self.title != change.title
            || self.user_name != change.user_name
            || self.notes != change.notes
            || self.urls != urls_of(change)
    }
}

/// [change]'s addresses, the empty ones left out.
fn urls_of(change: &EntryChange) -> Vec<String> {
    change
        .urls
        .iter()
        .map(|url| url.trim().to_owned())
        .filter(|url| !url.is_empty())
        .collect()
}

/// Writes [change] into [entry]: only what changed from [current], so that a
/// reference to another entry's field stays unless it was changed. The
/// addresses after the first are KeePassXC's additional ones (`KP2A_URL`,
/// `KP2A_URL_1`…).
fn write_fields(entry: &mut ::keepass::db::Entry, change: &EntryChange, current: Option<&Written>) {
    let changed = |now: &str, before: Option<&str>| before != Some(now);
    if changed(&change.title, current.map(|current| current.title.as_str())) {
        entry.set_unprotected("Title", change.title.trim());
    }
    if changed(
        &change.user_name,
        current.map(|current| current.user_name.as_str()),
    ) {
        entry.set_unprotected("UserName", change.user_name.as_str());
    }
    if changed(&change.notes, current.map(|current| current.notes.as_str())) {
        entry.set_unprotected("Notes", change.notes.as_str());
    }
    if let Some(password) = &change.password {
        entry.set_protected("Password", password.expose());
    }
    let urls = urls_of(change);
    if current.is_none_or(|current| current.urls != urls) {
        entry
            .fields
            .retain(|name, _| !rules::is_additional_url(name));
        let mut urls = urls.into_iter();
        entry.set_unprotected("URL", urls.next().unwrap_or_default());
        for (index, url) in urls.enumerate() {
            let name = match index {
                0 => "KP2A_URL".to_owned(),
                index => format!("KP2A_URL_{index}"),
            };
            entry.set_unprotected(name, url);
        }
    }
}

/// The entry of [id] (its uuid in hex).
fn entry_id(id: &str) -> Option<EntryId> {
    uuid::Uuid::parse_str(id).ok().map(EntryId::from)
}

fn modified(path: &Path) -> Option<SystemTime> {
    std::fs::metadata(path)
        .and_then(|meta| meta.modified())
        .ok()
}

/// The logins KeePassXC's browser integration would offer ([for_browser]):
/// neither in the recycle bin, nor hidden from it; one without a URL is only
/// searched. Else every entry out of the recycle bin, as KeePassXC lists
/// them.
fn logins(database: &Database, for_browser: bool) -> Vec<Login> {
    let recycle_bin = database
        .meta
        .recyclebin_uuid
        .filter(|_| database.meta.recyclebin_enabled != Some(false));
    let by_id = entries_by_id(database);
    let mut logins = Vec::new();
    for (id, entry) in &by_id {
        let mut groups = Vec::new();
        ancestors(&entry.parent(), &mut groups);
        let hidden = inherited(&groups, |group| group.hide_entries)
            || custom_flag(&entry.custom_data, HIDE_ENTRY) == Some(true);
        if groups.iter().any(|group| Some(group.id) == recycle_bin) || (for_browser && hidden) {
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
            has_totp: Totp::parse(&Zeroizing::new(field("otp"))).is_some(),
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
