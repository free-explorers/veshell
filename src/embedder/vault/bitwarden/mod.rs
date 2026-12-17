//! Bitwarden, spoken to natively (see "Bitwarden" in
//! `docs/specifications/password_managers.md`): Veshell signs in to the
//! account, keeps the vault on disk as the server gives it (encrypted), and
//! opens it with the master password, offline too.
//!
//! - The account's file (`veshell/vaults/<profile>/bitwarden.json`, this
//!   user's alone, one directory per profile)
//!   holds the server, the e-mail, the key derivation, the user key wrapped
//!   by the master key, the session's refresh token encrypted by the user
//!   key, and the last synchronization: nothing readable without the master
//!   password.
//! - The device's identifier (`bitwarden-device`) stays from one sign in to
//!   the next: the server knows the device again.
//! - While open, the vault is synchronized aside every few minutes; a
//!   session ended on the server signs out here too.

pub mod api;
pub mod vault;

use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bitwarden_crypto::Kdf;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use zeroize::Zeroizing;

use self::api::{lower_keys, Api, ApiError, Grant, Second, Server, Tokens};
use self::vault::{field, master_key, server_hash, Entry, Keys, VaultError, Written};
use super::contract::{
    Account, Capabilities, EntryChange, EntryDetails, Error, Field, Listing, Method, Secret,
    SignIn, SignInStep, Status, UnlockWith,
};
use super::matching::{self, bitwarden::UriMatch, Target};
use super::provider::{Provider, Wake};
use super::totp::Totp;

/// How often an open vault is synchronized.
const SYNC_EVERY: Duration = Duration::from_secs(5 * 60);

/// After a synchronization failed (the network, the server), the next try.
const SYNC_RETRY: Duration = Duration::from_secs(60);

/// The account's file.
#[derive(Serialize, Deserialize)]
struct AccountFile {
    server: String,
    email: String,
    kdf: Value,
    salt: String,
    /// The user key, wrapped by the master key.
    user_key: String,
    /// The session's refresh token, encrypted by the user key.
    refresh: String,
    /// The last synchronization, as the server answered it.
    vault: Value,
}

/// What the server is reached through: its API, or the tests' stand-in.
pub trait Remote: Send + Sync {
    fn prelogin(&self, email: &str) -> Result<(Kdf, String), ApiError>;
    fn password_grant(
        &self,
        email: &str,
        hash: &Secret,
        second: Option<Second>,
    ) -> Result<Grant, ApiError>;
    fn refresh(&self, refresh: &Secret) -> Result<Tokens, ApiError>;
    fn sync(&self, access: &Secret) -> Result<Zeroizing<Vec<u8>>, ApiError>;
    fn send_email_code(&self, email: &str, hash: &Secret) -> Result<(), ApiError>;
    fn save_cipher(
        &self,
        access: &Secret,
        id: Option<&str>,
        body: &Value,
    ) -> Result<String, ApiError>;
    fn delete_cipher(&self, access: &Secret, id: &str) -> Result<(), ApiError>;
}

impl Remote for Api {
    fn prelogin(&self, email: &str) -> Result<(Kdf, String), ApiError> {
        Api::prelogin(self, email)
    }
    fn password_grant(
        &self,
        email: &str,
        hash: &Secret,
        second: Option<Second>,
    ) -> Result<Grant, ApiError> {
        Api::password_grant(self, email, hash, second)
    }
    fn refresh(&self, refresh: &Secret) -> Result<Tokens, ApiError> {
        Api::refresh(self, refresh)
    }
    fn sync(&self, access: &Secret) -> Result<Zeroizing<Vec<u8>>, ApiError> {
        Api::sync(self, access)
    }
    fn send_email_code(&self, email: &str, hash: &Secret) -> Result<(), ApiError> {
        Api::send_email_code(self, email, hash)
    }
    fn save_cipher(
        &self,
        access: &Secret,
        id: Option<&str>,
        body: &Value,
    ) -> Result<String, ApiError> {
        Api::save_cipher(self, access, id, body)
    }
    fn delete_cipher(&self, access: &Secret, id: &str) -> Result<(), ApiError> {
        Api::delete_cipher(self, access, id)
    }
}

type Connect = Box<dyn Fn(Server, String) -> Result<Arc<dyn Remote>, ApiError>>;

/// An open vault.
struct Open {
    keys: Keys,
    remote: Arc<dyn Remote>,
    file: AccountFile,
    /// The ciphers of the last synchronization, their keys in lower case.
    ciphers: Vec<Value>,
    entries: Vec<Entry>,
    /// The account's equivalent domains, its own and Bitwarden's.
    domains: Vec<Vec<String>>,
    /// The session's access token, kept in memory alone.
    access: Option<Secret>,
}

impl Open {
    /// The login [id], its keys in lower case.
    fn login(&self, id: &str) -> Option<&Value> {
        if !self.entries.iter().any(|entry| entry.id == id) {
            return None;
        }
        self.ciphers
            .iter()
            .find(|cipher| cipher.get("id").and_then(Value::as_str) == Some(id))
    }

    /// The login [id] as the server spelled it, if the account may change
    /// it: not a sealed one, nor one of a collection it only reads.
    fn writable(&self, id: &str) -> Result<Value, Error> {
        let login = self.login(id).ok_or(Error::NotFound)?;
        if login.get("edit").and_then(Value::as_bool) == Some(false) {
            return Err(Error::ReadOnly);
        }
        let ciphers = field(&self.file.vault, "ciphers").and_then(Value::as_array);
        ciphers
            .into_iter()
            .flatten()
            .find(|cipher| field(cipher, "id").and_then(Value::as_str) == Some(id))
            .cloned()
            .ok_or(Error::NotFound)
    }
}

/// A synchronization done aside.
/// A call to the server that failed, and the refresh token the server gave
/// before it did: kept, as the one it replaces may no longer be valid.
struct SessionError {
    error: ApiError,
    refresh: Option<Secret>,
}

impl From<ApiError> for SessionError {
    fn from(error: ApiError) -> Self {
        Self {
            error,
            refresh: None,
        }
    }
}

struct Synced {
    access: Secret,
    /// A refresh token the server gave instead of the last one.
    refresh: Option<Secret>,
    vault: Zeroizing<Vec<u8>>,
}

pub struct Bitwarden {
    wake: Sender<Wake>,
    directory: PathBuf,
    connect: Connect,
    open: Option<Open>,
    syncing: Option<Receiver<Result<Synced, SessionError>>>,
    next_sync: Option<Instant>,
}

/// The directory of the profile's account, which the compositor gives.
pub const DIRECTORY_ENV: &str = "VESHELL_BITWARDEN_DIRECTORY";

/// Where the profiles' directories are.
pub fn vaults_directory() -> PathBuf {
    gtk4::glib::user_data_dir().join("veshell").join("vaults")
}

impl Bitwarden {
    pub fn new(wake: Sender<Wake>) -> Self {
        let directory = std::env::var_os(DIRECTORY_ENV)
            .map(PathBuf::from)
            .unwrap_or_else(vaults_directory);
        Self::at(
            directory,
            Box::new(|server, device| Ok(Arc::new(Api::new(server, device)?))),
            wake,
        )
    }

    fn at(directory: PathBuf, connect: Connect, wake: Sender<Wake>) -> Self {
        Self {
            wake,
            directory,
            connect,
            open: None,
            syncing: None,
            next_sync: None,
        }
    }

    fn account_file(&self) -> PathBuf {
        self.directory.join("bitwarden.json")
    }

    fn read_account(&self) -> Option<AccountFile> {
        let content = Zeroizing::new(fs::read(self.account_file()).ok()?);
        serde_json::from_slice(&content).ok()
    }

    /// This device's identifier, made at the first sign in.
    fn device(&self) -> io::Result<String> {
        let file = self.directory.join("bitwarden-device");
        if let Ok(device) = fs::read_to_string(&file) {
            if uuid::Uuid::parse_str(device.trim()).is_ok() {
                return Ok(device.trim().to_owned());
            }
        }
        let device = uuid::Uuid::new_v4().to_string();
        save(&file, device.as_bytes())?;
        Ok(device)
    }

    fn connect(&self, server: &str) -> Result<Arc<dyn Remote>, Error> {
        let server = Server::of(server).ok_or(Error::BadRequest)?;
        let device = self.device().map_err(|error| {
            eprintln!("veshell vault-provider bitwarden: unable to keep the device: {error}");
            Error::Failed
        })?;
        (self.connect)(server, device).map_err(api_error)
    }

    /// Opens the vault of [file] with [keys], and synchronizes it aside.
    fn open(&mut self, keys: Keys, file: AccountFile, remote: Arc<dyn Remote>) {
        let mut open = Open {
            keys,
            remote,
            file,
            ciphers: Vec::new(),
            entries: Vec::new(),
            domains: Vec::new(),
            access: None,
        };
        let vault = lower_keys(open.file.vault.clone());
        read_vault(&mut open, vault);
        self.open = Some(open);
        self.next_sync = Some(Instant::now());
    }

    fn opened(&self) -> Result<&Open, Error> {
        self.open.as_ref().ok_or(Error::Locked)
    }

    /// Forgets the account, here only: its session stays valid on the server
    /// until it ends there.
    fn forget(&mut self) -> io::Result<()> {
        self.open = None;
        self.syncing = None;
        self.next_sync = None;
        match fs::remove_file(self.account_file()) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
            _ => Ok(()),
        }
    }

    /// Starts a synchronization aside.
    fn start_sync(&mut self) {
        let Some(open) = &self.open else {
            return;
        };
        let refresh = match open.keys.unseal(&open.file.refresh) {
            Ok(refresh) => refresh,
            Err(_) => {
                eprintln!("veshell vault-provider bitwarden: the session is unreadable");
                self.next_sync = Some(Instant::now() + SYNC_RETRY);
                return;
            }
        };
        let remote = open.remote.clone();
        let access = open.access.clone();
        let wake = self.wake.clone();
        let (done, result) = mpsc::channel();
        self.syncing = Some(result);
        self.next_sync = None;
        let spawned = std::thread::Builder::new()
            .name("bitwarden-sync".into())
            .spawn(move || {
                let _ = done.send(synchronize(&*remote, access, &refresh));
                let _ = wake.send(Wake::Tick);
            });
        if spawned.is_err() {
            self.syncing = None;
            self.next_sync = Some(Instant::now() + SYNC_RETRY);
        }
    }

    /// Takes a synchronization done aside.
    fn synced(&mut self, result: Result<Synced, SessionError>) {
        let result = result.map_err(|failed| {
            if !matches!(failed.error, ApiError::Unauthorized) {
                self.keep_refresh(failed.refresh);
            }
            failed.error
        });
        let Some(open) = &mut self.open else {
            return;
        };
        match result {
            Ok(synced) => {
                open.access = Some(synced.access);
                let applied = apply_sync(open, synced.refresh.as_ref(), &synced.vault);
                if let Err(error) = applied.and_then(|()| {
                    write_account(&self.directory, &open.file).map_err(|_| Error::Failed)
                }) {
                    eprintln!(
                        "veshell vault-provider bitwarden: synchronization not kept: {error}"
                    );
                }
                self.next_sync = Some(Instant::now() + SYNC_EVERY);
            }
            Err(ApiError::Unauthorized) => {
                eprintln!("veshell vault-provider bitwarden: the session ended, signed out");
                let _ = self.forget();
                let _ = self.wake.send(Wake::Status(Status::NotSignedIn));
            }
            Err(error) => {
                eprintln!("veshell vault-provider bitwarden: synchronization failed: {error}");
                open.access = None;
                self.next_sync = Some(Instant::now() + SYNC_RETRY);
            }
        }
    }

    /// Keeps [refresh], a refresh token the server gave, in the account's
    /// file.
    fn keep_refresh(&mut self, refresh: Option<Secret>) {
        let (Some(refresh), Some(open)) = (refresh, &mut self.open) else {
            return;
        };
        let kept = open
            .keys
            .seal(refresh.expose())
            .map_err(|_| io::Error::other("unsealable"))
            .and_then(|sealed| {
                open.file.refresh = sealed;
                write_account(&self.directory, &open.file)
            });
        if let Err(error) = kept {
            eprintln!("veshell vault-provider bitwarden: the session is not kept: {error}");
        }
    }

    fn accounts(&self, entries: impl Iterator<Item = Entry>) -> Vec<Account> {
        entries
            .map(|entry| Account {
                id: entry.id,
                title: entry.name,
                user_name: entry.user_name,
                url: entry
                    .uris
                    .into_iter()
                    .next()
                    .map(|(uri, _)| uri)
                    .unwrap_or_default(),
                has_totp: entry.has_totp,
            })
            .collect()
    }

    /// Makes [call] on the server with the session (refreshed if need be),
    /// then synchronizes the vault at once: what changed is read as the
    /// server keeps it.
    fn change<T>(
        &mut self,
        call: impl Fn(&dyn Remote, &Secret) -> Result<T, ApiError>,
    ) -> Result<T, Error> {
        // A synchronization aside, older than the change, comes first.
        if let Some(syncing) = self.syncing.take() {
            if let Ok(result) = syncing.recv() {
                self.synced(result);
            }
        }
        let open = self.open.as_mut().ok_or(Error::Locked)?;
        let refresh = open.keys.unseal(&open.file.refresh).map_err(vault_error)?;
        let remote = open.remote.clone();
        let changed = with_session(&*remote, open.access.clone(), &refresh, |access| {
            call(&*remote, access)
        });
        let (access, fresh, value) = match changed {
            Ok(changed) => changed,
            Err(SessionError {
                error: ApiError::Unauthorized,
                ..
            }) => {
                self.synced(Err(ApiError::Unauthorized.into()));
                return Err(Error::Locked);
            }
            Err(SessionError { error, refresh }) => {
                self.keep_refresh(refresh);
                // Changed elsewhere in the meantime, maybe: read it again.
                self.next_sync = Some(Instant::now());
                return Err(api_error(error));
            }
        };
        open.access = Some(access.clone());
        let refresh = match fresh {
            Some(fresh) => {
                open.file.refresh = open.keys.seal(fresh.expose()).map_err(vault_error)?;
                if let Err(error) = write_account(&self.directory, &open.file) {
                    eprintln!("veshell vault-provider bitwarden: the session is not kept: {error}");
                }
                fresh
            }
            None => refresh,
        };
        let synced = synchronize(&*remote, Some(access), &refresh);
        self.synced(synced);
        Ok(value)
    }
}

/// Synchronizes the vault: with a fresh access token if need be.
fn synchronize(
    remote: &dyn Remote,
    access: Option<Secret>,
    refresh: &Secret,
) -> Result<Synced, SessionError> {
    let (access, refresh, vault) =
        with_session(remote, access, refresh, |access| remote.sync(access))?;
    Ok(Synced {
        access,
        refresh,
        vault,
    })
}

/// [call] made with the session's access token [access], or a fresh one if
/// there is none or it expired; the access token it was made with, and a
/// refresh token the server gave instead of [refresh].
fn with_session<T>(
    remote: &dyn Remote,
    access: Option<Secret>,
    refresh: &Secret,
    call: impl Fn(&Secret) -> Result<T, ApiError>,
) -> Result<(Secret, Option<Secret>, T), SessionError> {
    let (access, refreshed) = match access {
        Some(access) => (access, None),
        None => {
            let tokens = remote.refresh(refresh)?;
            (tokens.access, Some(tokens.refresh))
        }
    };
    match call(&access) {
        Ok(value) => Ok((access, refreshed.flatten(), value)),
        // The access token expired: once again with a fresh one.
        Err(ApiError::Unauthorized) if refreshed.is_none() => {
            let tokens = remote.refresh(refresh)?;
            match call(&tokens.access) {
                Ok(value) => Ok((tokens.access, tokens.refresh, value)),
                Err(error) => Err(SessionError {
                    error,
                    refresh: tokens.refresh,
                }),
            }
        }
        Err(error) => Err(SessionError {
            error,
            refresh: refreshed.flatten(),
        }),
    }
}

/// Keeps a synchronization in [open], and in its file.
fn apply_sync(open: &mut Open, refresh: Option<&Secret>, vault: &[u8]) -> Result<(), Error> {
    let raw: Value = serde_json::from_slice(vault).map_err(|_| Error::Failed)?;
    let lowered = lower_keys(raw.clone());
    if let Some(profile) = lowered.get("profile") {
        open.keys.add_account(profile).map_err(vault_error)?;
        // The master password changed elsewhere: its new wrapping.
        if let Some(key) = profile.get("key").and_then(Value::as_str) {
            open.file.user_key = key.to_owned();
        }
    }
    if let Some(refresh) = refresh {
        open.file.refresh = open.keys.seal(refresh.expose()).map_err(vault_error)?;
    }
    open.file.vault = raw;
    read_vault(open, lowered);
    Ok(())
}

/// The entries and domains of a synchronization (its keys in lower case).
fn read_vault(open: &mut Open, vault: Value) {
    if let Some(profile) = vault.get("profile") {
        if open.keys.add_account(profile).is_err() {
            eprintln!("veshell vault-provider bitwarden: the account's keys are unreadable");
        }
    }
    open.ciphers = match vault.get("ciphers") {
        Some(Value::Array(ciphers)) => ciphers.clone(),
        _ => Vec::new(),
    };
    let mut unreadable = 0;
    open.entries = open
        .ciphers
        .iter()
        .filter_map(|cipher| match open.keys.entry(cipher) {
            Ok(entry) => entry,
            Err(_) => {
                unreadable += 1;
                None
            }
        })
        .collect();
    if unreadable > 0 {
        eprintln!("veshell vault-provider bitwarden: {unreadable} entries are unreadable");
    }
    open.domains = equivalent_domains(vault.get("domains"));
}

/// The account's equivalent domains, and Bitwarden's that it did not
/// exclude.
fn equivalent_domains(domains: Option<&Value>) -> Vec<Vec<String>> {
    let Some(domains) = domains else {
        return Vec::new();
    };
    let list = |value: &Value| -> Vec<String> {
        value
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|domain| domain.as_str().map(str::to_owned))
            .collect()
    };
    let own = domains
        .get("equivalentdomains")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .map(list);
    let global = domains
        .get("globalequivalentdomains")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|global| global.get("excluded").and_then(Value::as_bool) != Some(true))
        .filter_map(|global| global.get("domains").map(list));
    own.chain(global).filter(|list| !list.is_empty()).collect()
}

fn kdf_value(kdf: &Kdf) -> Value {
    match kdf {
        Kdf::PBKDF2 { iterations } => json!({"kdftype": 0, "iterations": iterations.get()}),
        Kdf::Argon2id {
            iterations,
            memory,
            parallelism,
        } => json!({
            "kdftype": 1,
            "iterations": iterations.get(),
            "memory": memory.get(),
            "parallelism": parallelism.get(),
        }),
    }
}

fn kdf_of(value: &Value) -> Option<Kdf> {
    api::kdf(
        value.get("kdftype"),
        value.get("iterations"),
        value.get("memory"),
        value.get("parallelism"),
    )
    .ok()
}

fn method_provider(method: Method) -> u8 {
    match method {
        Method::Authenticator => 0,
        Method::Email => 1,
        Method::YubiKey => 3,
    }
}

fn provider_method(provider: u8) -> Option<Method> {
    match provider {
        0 => Some(Method::Authenticator),
        1 => Some(Method::Email),
        3 => Some(Method::YubiKey),
        _ => None,
    }
}

fn api_error(error: ApiError) -> Error {
    match error {
        ApiError::Network => Error::Unavailable,
        ApiError::WrongCredentials => Error::WrongPassword,
        ApiError::Refused(reason) => {
            eprintln!("veshell vault-provider bitwarden: the server refused: {reason}");
            Error::Failed
        }
        ApiError::Unauthorized => Error::Failed,
        ApiError::Server(_) | ApiError::Unreadable => {
            eprintln!("veshell vault-provider bitwarden: {error}");
            Error::Failed
        }
    }
}

fn vault_error(error: VaultError) -> Error {
    match error {
        VaultError::WrongPassword => Error::WrongPassword,
        VaultError::Unreadable => Error::Failed,
        VaultError::Sealed => Error::ReadOnly,
    }
}

/// An entry's identifier, checked before it goes in an address.
fn cipher_id(id: &str) -> Result<&str, Error> {
    uuid::Uuid::parse_str(id).map_err(|_| Error::NotFound)?;
    Ok(id)
}

fn write_account(directory: &Path, file: &AccountFile) -> io::Result<()> {
    let content = Zeroizing::new(serde_json::to_vec(file)?);
    save(&directory.join("bitwarden.json"), &content)
}

/// Saved for this user alone.
fn save(file: &Path, content: &[u8]) -> io::Result<()> {
    if let Some(directory) = file.parent() {
        fs::create_dir_all(directory)?;
    }
    let written = file.with_extension("new");
    let _ = fs::remove_file(&written);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&written)?
        .write_all(content)?;
    fs::rename(written, file)
}

impl Provider for Bitwarden {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            sign_in: true,
            edit: true,
            create: false,
            lock: true,
            search: true,
            totp: true,
            find_may_ask: false,
        }
    }

    fn status(&mut self) -> Status {
        if self.open.is_some() {
            Status::Ready
        } else if self.account_file().exists() {
            Status::Locked
        } else {
            Status::NotSignedIn
        }
    }

    fn sign_in(
        &mut self,
        server: &str,
        email: &str,
        password: Secret,
        step: Option<SignInStep>,
    ) -> Result<SignIn, Error> {
        let email = email.trim();
        if email.is_empty() || password.expose().is_empty() {
            return Err(Error::BadRequest);
        }
        let remote = self.connect(server)?;
        let (kdf, salt) = remote.prelogin(email).map_err(api_error)?;
        let master = master_key(password.expose(), &salt, &kdf).map_err(vault_error)?;
        let hash = server_hash(&master, password.expose());
        let second = match &step {
            None => None,
            Some(SignInStep::SendEmail) => {
                remote.send_email_code(email, &hash).map_err(api_error)?;
                return Ok(SignIn::EmailSent);
            }
            Some(SignInStep::Code { method, code }) => Some(Second::Code {
                provider: method_provider(*method),
                code: code.expose().trim(),
            }),
            Some(SignInStep::NewDeviceCode { code }) => {
                Some(Second::NewDevice(code.expose().trim()))
            }
        };
        let tokens = match remote.password_grant(email, &hash, second) {
            Ok(Grant::Tokens(tokens)) => tokens,
            Ok(Grant::SecondStep(providers)) => {
                let methods: Vec<Method> =
                    providers.into_iter().filter_map(provider_method).collect();
                if methods.is_empty() {
                    return Err(Error::Unsupported);
                }
                return Ok(SignIn::SecondStep { methods });
            }
            Ok(Grant::NewDevice) => return Ok(SignIn::NewDeviceCode),
            Err(ApiError::Refused(reason)) if second.is_some() => {
                eprintln!("veshell vault-provider bitwarden: the code was refused: {reason}");
                return Err(Error::WrongCode);
            }
            Err(error) => return Err(api_error(error)),
        };
        let user_key = tokens.key.ok_or(Error::Failed)?;
        let refresh = tokens.refresh.ok_or(Error::Failed)?;
        let keys = Keys::open(&master, &user_key).map_err(vault_error)?;
        let vault = remote.sync(&tokens.access).map_err(api_error)?;
        let file = AccountFile {
            server: server.trim().to_owned(),
            email: email.to_owned(),
            kdf: kdf_value(&kdf),
            salt,
            user_key,
            refresh: keys.seal(refresh.expose()).map_err(vault_error)?,
            vault: Value::Null,
        };
        // Another account's vault is forgotten.
        let _ = self.forget();
        self.open(keys, file, remote);
        let open = self.open.as_mut().ok_or(Error::Failed)?;
        open.access = Some(tokens.access);
        apply_sync(open, None, &vault)?;
        write_account(&self.directory, &open.file).map_err(|error| {
            eprintln!("veshell vault-provider bitwarden: unable to keep the account: {error}");
            Error::Failed
        })?;
        self.next_sync = Some(Instant::now() + SYNC_EVERY);
        Ok(SignIn::Done {
            status: Status::Ready,
        })
    }

    fn sign_out(&mut self) -> Result<(), Error> {
        self.forget().map_err(|_| Error::Failed)
    }

    fn unlock(&mut self, password: Option<Secret>) -> Result<Status, Error> {
        if self.open.is_some() {
            return Ok(Status::Ready);
        }
        let password = password.ok_or(Error::BadRequest)?;
        let Some(file) = self.read_account() else {
            return Ok(Status::NotSignedIn);
        };
        let kdf = kdf_of(&file.kdf).ok_or(Error::Failed)?;
        let master = master_key(password.expose(), &file.salt, &kdf).map_err(vault_error)?;
        let keys = Keys::open(&master, &file.user_key).map_err(vault_error)?;
        let remote = self.connect(&file.server)?;
        self.open(keys, file, remote);
        Ok(Status::Ready)
    }

    fn lock(&mut self) -> Result<(), Error> {
        self.open = None;
        self.syncing = None;
        self.next_sync = None;
        Ok(())
    }

    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        let open = self.opened()?;
        let target = matching::target(target).ok_or(Error::BadRequest)?;
        let domains = match &target {
            Target::Site(site) => matching::bitwarden::equivalent_domains(site, &open.domains),
            Target::App(_) => Default::default(),
        };
        let found = open.entries.iter().filter(|entry| {
            entry.uris.iter().any(|(uri, how)| {
                matching::bitwarden::matches(uri, *how, UriMatch::Domain, &target, &domains)
            })
        });
        Ok(self.accounts(found.cloned()))
    }

    fn search(&mut self, text: &str) -> Result<Vec<Account>, Error> {
        let open = self.opened()?;
        let text = text.trim().to_lowercase();
        let found = open.entries.iter().filter(|entry| {
            text.is_empty()
                || entry.name.to_lowercase().contains(&text)
                || entry.user_name.to_lowercase().contains(&text)
                || entry
                    .uris
                    .iter()
                    .any(|(uri, _)| uri.to_lowercase().contains(&text))
        });
        Ok(self.accounts(found.cloned()))
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        let open = self.opened()?;
        let entry = open
            .entries
            .iter()
            .find(|entry| entry.id == account)
            .ok_or(Error::NotFound)?;
        let cipher = open
            .ciphers
            .iter()
            .find(|cipher| cipher.get("id").and_then(Value::as_str) == Some(account))
            .ok_or(Error::NotFound)?;
        match field {
            Field::UserName => Ok(Secret::new(entry.user_name.clone())),
            Field::Password if entry.reprompt => Err(Error::Protected),
            Field::Password => open
                .keys
                .secrets(cipher)
                .map_err(vault_error)?
                .password
                .ok_or(Error::NotFound),
            Field::Totp if entry.reprompt => Err(Error::Protected),
            Field::Totp => {
                let kept = open
                    .keys
                    .secrets(cipher)
                    .map_err(vault_error)?
                    .totp
                    .ok_or(Error::NotFound)?;
                let totp = Totp::parse(kept.expose()).ok_or(Error::NotFound)?;
                Ok(Secret::new(totp.now()))
            }
        }
    }

    fn entries(&mut self, text: &str) -> Result<Listing, Error> {
        let mut accounts = self.search(text)?;
        accounts.sort_by_cached_key(|account| account.title.to_lowercase());
        Ok(Listing {
            accounts,
            read_only: false,
        })
    }

    fn entry(&mut self, account: &str) -> Result<EntryDetails, Error> {
        let open = self.opened()?;
        let login = open.login(account).ok_or(Error::NotFound)?;
        let details = open.keys.details(login).map_err(vault_error)?;
        Ok(EntryDetails {
            id: account.to_owned(),
            title: details.name,
            user_name: details.user_name,
            urls: details.uris,
            notes: details.notes,
            has_password: details.has_password,
            has_totp: details.has_totp,
        })
    }

    /// Saves [change] on the server, then reads it back from a
    /// synchronization.
    fn save(&mut self, change: EntryChange) -> Result<EntryDetails, Error> {
        if change.title.trim().is_empty() {
            return Err(Error::BadRequest);
        }
        let urls: Vec<String> = change
            .urls
            .iter()
            .map(|url| url.trim().to_owned())
            .filter(|url| !url.is_empty())
            .collect();
        // The code is kept as it was: Veshell does not write it.
        let mut has_totp = false;
        let raw = match &change.id {
            Some(id) => {
                let id = cipher_id(id)?;
                let raw = self.opened()?.writable(id)?;
                let current = self.entry(id)?;
                let unchanged = change.password.is_none()
                    && current.title == change.title.trim()
                    && current.user_name == change.user_name
                    && current.urls == urls
                    && current.notes == change.notes;
                if unchanged {
                    return Ok(current);
                }
                has_totp = current.has_totp;
                Some(raw)
            }
            None => None,
        };
        let written = Written {
            name: &change.title,
            user_name: &change.user_name,
            password: change.password.as_ref().map(Secret::expose),
            uris: &urls,
            notes: &change.notes,
        };
        let now = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
        let body = self
            .opened()?
            .keys
            .login_request(raw.as_ref(), &written, &now)
            .map_err(vault_error)?;
        let id = change.id.clone();
        let saved =
            self.change(|remote, access| remote.save_cipher(access, id.as_deref(), &body))?;
        // Saved, but not synchronized yet: as it was written.
        self.entry(&saved).or_else(|_| {
            Ok(EntryDetails {
                id: saved,
                title: change.title.trim().to_owned(),
                user_name: change.user_name,
                urls,
                notes: change.notes,
                has_password: change
                    .password
                    .is_some_and(|password| !password.expose().is_empty()),
                has_totp,
            })
        })
    }

    /// Moves [account] to the account's trash, where Bitwarden keeps it
    /// for a while.
    fn delete(&mut self, account: &str) -> Result<(), Error> {
        let id = cipher_id(account)?.to_owned();
        self.opened()?.writable(&id)?;
        self.change(|remote, access| remote.delete_cipher(access, &id))
    }

    fn next_tick(&self) -> Option<Instant> {
        self.next_sync
    }

    fn tick(&mut self) {
        if let Some(syncing) = &self.syncing {
            match syncing.try_recv() {
                Ok(result) => {
                    self.syncing = None;
                    self.synced(result);
                }
                Err(mpsc::TryRecvError::Empty) => return,
                Err(mpsc::TryRecvError::Disconnected) => self.syncing = None,
            }
        }
        if self.open.is_some()
            && self.syncing.is_none()
            && self.next_sync.is_some_and(|due| due <= Instant::now())
        {
            self.start_sync();
        }
    }
}

#[cfg(test)]
mod tests;
