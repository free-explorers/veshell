//! The vault's keys and entries, opened with Bitwarden's own cryptography
//! (`bitwarden-crypto`): the master key, the user key it wraps, the private
//! key and the organizations' keys, each entry's own key, and the entries,
//! field by field or sealed whole (Bitwarden's "blob" entries).
//!
//! The keys live in Bitwarden's key store, cleared when it drops. An entry
//! is decrypted as it is read: names, user names and addresses to list them,
//! a password only when it is filled.

use bitwarden_crypto::safe::{
    DataEnvelope, DataEnvelopeNamespace, SealableData, SealableVersionedData,
};
use bitwarden_crypto::{
    generate_versioned_sealable, Decryptable, EncString, HashPurpose, Kdf, KeyStore,
    KeyStoreContext, MasterKey, PrimitiveEncryptable, UnsignedSharedKey,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};

use super::api::lower_keys;
use crate::vault::contract::Secret;
use crate::vault::matching::bitwarden::UriMatch;
use crate::vault::totp::Totp;

mod slots {
    use bitwarden_crypto::key_slot_ids;

    key_slot_ids! {
        #[symmetric]
        pub enum Symmetric {
            User,
            Organization(uuid::Uuid),
            #[local]
            Local(LocalId),
        }

        #[private]
        pub enum Private {
            User,
            #[local]
            Local(LocalId),
        }

        #[signing]
        pub enum Signing {
            User,
            #[local]
            Local(LocalId),
        }

        pub Slots => Symmetric, Private, Signing;
    }
}

use slots::{Private, Slots, Symmetric};

/// The type of an entry that is a login.
const LOGIN: u64 = 1;

/// The version of a sealed entry's container this reads.
const SEALED_FORMAT: u8 = 1;

/// The former passwords an entry keeps, as Bitwarden's clients.
const PASSWORD_HISTORY: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum VaultError {
    #[error("the master password is wrong")]
    WrongPassword,
    #[error("the vault is unreadable")]
    Unreadable,
    /// A sealed entry, which Veshell reads but does not write.
    #[error("the entry is sealed")]
    Sealed,
}

/// The master key of [password], for the account's [salt] and key
/// derivation.
pub fn master_key(password: &str, salt: &str, kdf: &Kdf) -> Result<MasterKey, VaultError> {
    MasterKey::derive(password, salt, kdf).map_err(|_| VaultError::Unreadable)
}

/// What proves the master password to the server.
pub fn server_hash(master: &MasterKey, password: &str) -> Secret {
    Secret::new(
        master
            .derive_master_key_hash(password.as_bytes(), HashPurpose::ServerAuthorization)
            .to_string(),
    )
}

/// A login, without its secrets.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub name: String,
    pub user_name: String,
    pub uris: Vec<(String, Option<UriMatch>)>,
    /// The vault asks for the master password again before giving it.
    pub reprompt: bool,
    /// It has a one-time code.
    pub has_totp: bool,
}

/// A login, as its application shows it, without its password.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Details {
    pub name: String,
    pub user_name: String,
    pub uris: Vec<String>,
    pub notes: String,
    pub has_password: bool,
    pub has_totp: bool,
}

/// A login as the user wrote it: its password unchanged without one.
pub struct Written<'a> {
    pub name: &'a str,
    pub user_name: &'a str,
    pub password: Option<&'a str>,
    pub uris: &'a [String],
    pub notes: &'a str,
}

/// A login's secrets.
#[derive(Debug, Default)]
pub struct Secrets {
    pub user_name: Option<Secret>,
    pub password: Option<Secret>,
    /// What computes its one-time codes, as the entry keeps it.
    pub totp: Option<Secret>,
}

impl Secrets {
    /// It has a one-time code that Veshell can compute.
    fn has_totp(&self) -> bool {
        self.totp
            .as_ref()
            .is_some_and(|totp| Totp::parse(totp.expose()).is_some())
    }
}

/// The keys of an open vault.
pub struct Keys {
    store: KeyStore<Slots>,
}

impl Keys {
    /// The user key, unwrapped by the master key: the master password is
    /// wrong if it cannot be.
    pub fn open(master: &MasterKey, user_key: &str) -> Result<Self, VaultError> {
        let wrapped: EncString = user_key.parse().map_err(|_| VaultError::Unreadable)?;
        let key = master
            .decrypt_user_key(wrapped)
            .map_err(|_| VaultError::WrongPassword)?;
        let store = KeyStore::default();
        {
            let mut context = store.context_mut();
            let local = context.add_local_symmetric_key(key);
            context
                .persist_symmetric_key(local, Symmetric::User)
                .map_err(|_| VaultError::Unreadable)?;
        }
        Ok(Self { store })
    }

    /// The account's private key and its organizations' keys, from the
    /// profile of a synchronization. An organization's key that cannot be
    /// read leaves its entries unread.
    pub fn add_account(&self, profile: &Value) -> Result<(), VaultError> {
        let mut context = self.store.context_mut();
        let private = profile
            .pointer("/accountkeys/publickeyencryptionkeypair/wrappedprivatekey")
            .and_then(Value::as_str)
            .or_else(|| profile.get("privatekey").and_then(Value::as_str));
        let Some(private) = private else {
            // No private key, no organization.
            return Ok(());
        };
        let private: EncString = private.parse().map_err(|_| VaultError::Unreadable)?;
        let local = context
            .unwrap_private_key(Symmetric::User, &private)
            .map_err(|_| VaultError::Unreadable)?;
        context
            .persist_private_key(local, Private::User)
            .map_err(|_| VaultError::Unreadable)?;
        let organizations = profile.get("organizations").and_then(Value::as_array);
        for organization in organizations.into_iter().flatten() {
            let id = organization
                .get("id")
                .and_then(Value::as_str)
                .and_then(|id| id.parse::<uuid::Uuid>().ok());
            let key = organization
                .get("key")
                .and_then(Value::as_str)
                .and_then(|key| key.parse::<UnsignedSharedKey>().ok());
            let (Some(id), Some(key)) = (id, key) else {
                continue;
            };
            let added = key
                .decapsulate(Private::User, &mut context)
                .and_then(|local| {
                    context.persist_symmetric_key(local, Symmetric::Organization(id))
                });
            if added.is_err() {
                eprintln!("veshell vault-provider bitwarden: an organization's key is unreadable");
            }
        }
        Ok(())
    }

    /// [text] encrypted with the user key, to keep it on disk.
    pub fn seal(&self, text: &str) -> Result<String, VaultError> {
        let mut context = self.store.context_mut();
        text.encrypt(&mut context, Symmetric::User)
            .map(|sealed| sealed.to_string())
            .map_err(|_| VaultError::Unreadable)
    }

    /// What [seal] encrypted.
    pub fn unseal(&self, sealed: &str) -> Result<Secret, VaultError> {
        let sealed: EncString = sealed.parse().map_err(|_| VaultError::Unreadable)?;
        let mut context = self.store.context_mut();
        let text: String = sealed
            .decrypt(&mut context, Symmetric::User)
            .map_err(|_| VaultError::Unreadable)?;
        Ok(Secret::new(text))
    }

    /// The login [cipher] is (as a synchronization gives it, its keys in
    /// lower case), or none for another kind of entry, one deleted or
    /// archived.
    pub fn entry(&self, cipher: &Value) -> Result<Option<Entry>, VaultError> {
        if !is_login(cipher) {
            return Ok(None);
        }
        let opened = self.open_cipher(cipher)?;
        Ok(Some(Entry {
            id: text(cipher, "id").ok_or(VaultError::Unreadable)?,
            has_totp: opened.secrets.has_totp(),
            name: opened.name,
            user_name: opened
                .secrets
                .user_name
                .map(|user_name| user_name.expose().to_owned())
                .unwrap_or_default(),
            uris: opened.uris,
            reprompt: cipher.get("reprompt").and_then(Value::as_u64) == Some(1),
        }))
    }

    /// [cipher]'s user name and password.
    pub fn secrets(&self, cipher: &Value) -> Result<Secrets, VaultError> {
        if !is_login(cipher) {
            return Err(VaultError::Unreadable);
        }
        Ok(self.open_cipher(cipher)?.secrets)
    }

    /// [cipher] as its application shows it, its notes included.
    pub fn details(&self, cipher: &Value) -> Result<Details, VaultError> {
        if !is_login(cipher) {
            return Err(VaultError::Unreadable);
        }
        let opened = self.open_cipher(cipher)?;
        Ok(Details {
            has_totp: opened.secrets.has_totp(),
            name: opened.name,
            user_name: opened
                .secrets
                .user_name
                .map(|user_name| user_name.expose().to_owned())
                .unwrap_or_default(),
            uris: opened.uris.into_iter().map(|(uri, _)| uri).collect(),
            notes: opened.notes.unwrap_or_default(),
            has_password: opened
                .secrets
                .password
                .is_some_and(|password| !password.expose().is_empty()),
        })
    }

    /// The body of the request that saves [written]: over [raw], the
    /// cipher as the server spelled it (what Veshell does not write, such
    /// as passkeys, custom fields and the folder, kept as it is), or a new
    /// login of the user's. A changed password goes to the entry's
    /// history, at [now].
    pub fn login_request(
        &self,
        raw: Option<&Value>,
        written: &Written,
        now: &str,
    ) -> Result<Value, VaultError> {
        let lowered = raw.map(|raw| lower_keys(raw.clone()));
        let mut context = self.store.context_mut();
        let (key, current) = match &lowered {
            Some(cipher) => {
                if !is_login(cipher) {
                    return Err(VaultError::Unreadable);
                }
                if sealed(cipher).is_some() {
                    return Err(VaultError::Sealed);
                }
                let key = cipher_key(cipher, &mut context)?;
                let current = open_fields(cipher, key, &mut context)?;
                (key, Some(current))
            }
            None => (Symmetric::User, None),
        };
        // The address and how it matches of each of the entry's addresses.
        let mut matches = Vec::new();
        let current_uris = lowered
            .as_ref()
            .and_then(|cipher| cipher.pointer("/login/uris"))
            .and_then(Value::as_array);
        for uri in current_uris.into_iter().flatten() {
            if let Some(Value::String(address)) = uri.get("uri") {
                let address: EncString = address.parse().map_err(|_| VaultError::Unreadable)?;
                let address: String = address
                    .decrypt(&mut context, key)
                    .map_err(|_| VaultError::Unreadable)?;
                matches.push((address, uri.get("match").cloned().unwrap_or(Value::Null)));
            }
        }
        let mut encrypt = |text: &str| -> Result<Value, VaultError> {
            if text.is_empty() {
                return Ok(Value::Null);
            }
            text.encrypt(&mut context, key)
                .map(|encrypted| Value::String(encrypted.to_string()))
                .map_err(|_| VaultError::Unreadable)
        };

        let mut body = match raw {
            Some(raw) => raw.as_object().cloned().ok_or(VaultError::Unreadable)?,
            None => json!({
                "type": LOGIN,
                "organizationId": null,
                "folderId": null,
                "favorite": false,
                "reprompt": 0,
            })
            .as_object()
            .cloned()
            .unwrap_or_default(),
        };
        // The data of the entry as it was, which the server could take
        // instead of its fields.
        remove(&mut body, "data");
        if let Some(raw) = raw {
            let revision = field(raw, "revisionDate").cloned().unwrap_or(Value::Null);
            set(&mut body, "lastKnownRevisionDate", revision);
        }
        set(&mut body, "name", encrypt(written.name.trim())?);
        set(&mut body, "notes", encrypt(written.notes)?);
        let mut login = match remove(&mut body, "login") {
            Some(Value::Object(login)) => login,
            _ => Map::new(),
        };
        set(&mut login, "username", encrypt(written.user_name)?);
        let former = current
            .as_ref()
            .and_then(|current| current.secrets.password.as_ref())
            .map(|password| password.expose().to_owned())
            .unwrap_or_default();
        let former = zeroize::Zeroizing::new(former);
        if let Some(password) = written.password.filter(|password| *password != *former) {
            set(&mut login, "password", encrypt(password)?);
            set(&mut login, "passwordRevisionDate", json!(now));
            if !former.is_empty() {
                let mut history = match remove(&mut body, "passwordHistory") {
                    Some(Value::Array(history)) => history,
                    _ => Vec::new(),
                };
                history.insert(
                    0,
                    json!({"password": encrypt(&former)?, "lastUsedDate": now}),
                );
                history.truncate(PASSWORD_HISTORY);
                set(&mut body, "passwordHistory", Value::Array(history));
            }
        }
        let mut uris = Vec::new();
        for uri in written.uris.iter().map(|uri| uri.trim()) {
            if uri.is_empty() {
                continue;
            }
            let how = matches
                .iter()
                .find(|(address, _)| address == uri)
                .map(|(_, how)| how.clone())
                .unwrap_or(Value::Null);
            uris.push(json!({"uri": encrypt(uri)?, "match": how}));
        }
        let uris = if uris.is_empty() {
            Value::Null
        } else {
            Value::Array(uris)
        };
        set(&mut login, "uris", uris);
        set(&mut body, "login", Value::Object(login));
        Ok(Value::Object(body))
    }

    fn open_cipher(&self, cipher: &Value) -> Result<Opened, VaultError> {
        let mut context = self.store.context_mut();
        let key = cipher_key(cipher, &mut context)?;
        match sealed(cipher) {
            Some(sealed) => open_sealed(&sealed, key, &mut context),
            None => open_fields(cipher, key, &mut context),
        }
    }
}

/// The key [cipher] (its keys in lower case) is encrypted with: its own,
/// wrapped by its organization's or the user's, or that one.
fn cipher_key(
    cipher: &Value,
    context: &mut KeyStoreContext<Slots>,
) -> Result<Symmetric, VaultError> {
    let wrapping = match text(cipher, "organizationid") {
        Some(organization) => {
            Symmetric::Organization(organization.parse().map_err(|_| VaultError::Unreadable)?)
        }
        None => Symmetric::User,
    };
    match text(cipher, "key") {
        Some(key) => {
            let key: EncString = key.parse().map_err(|_| VaultError::Unreadable)?;
            context
                .unwrap_symmetric_key(wrapping, &key)
                .map_err(|_| VaultError::Unreadable)
        }
        None => Ok(wrapping),
    }
}

/// [object]'s [key], however the server spelled it.
pub fn field<'a>(object: &'a Value, key: &str) -> Option<&'a Value> {
    object
        .as_object()?
        .iter()
        .find(|(name, _)| name.eq_ignore_ascii_case(key))
        .map(|(_, value)| value)
}

/// Takes [key] out of [object], however the server spelled it.
fn remove(object: &mut Map<String, Value>, key: &str) -> Option<Value> {
    let name = object
        .keys()
        .find(|name| name.eq_ignore_ascii_case(key))?
        .clone();
    object.remove(&name)
}

/// Sets [key], spelled as the server's requests spell it.
fn set(object: &mut Map<String, Value>, key: &str, value: Value) {
    remove(object, key);
    object.insert(key.to_owned(), value);
}

/// A login, decrypted.
struct Opened {
    name: String,
    notes: Option<String>,
    uris: Vec<(String, Option<UriMatch>)>,
    secrets: Secrets,
}

fn is_login(cipher: &Value) -> bool {
    let present = |key: &str| cipher.get(key).is_some_and(|value| !value.is_null());
    cipher.get("type").and_then(Value::as_u64) == Some(LOGIN)
        && !present("deleteddate")
        && !present("archiveddate")
}

/// An entry encrypted field by field.
fn open_fields(
    cipher: &Value,
    key: Symmetric,
    context: &mut KeyStoreContext<Slots>,
) -> Result<Opened, VaultError> {
    let mut decrypt = |value: Option<&Value>| -> Result<Option<String>, VaultError> {
        match value.and_then(Value::as_str) {
            None => Ok(None),
            Some(encrypted) => {
                let encrypted: EncString = encrypted.parse().map_err(|_| VaultError::Unreadable)?;
                encrypted
                    .decrypt(context, key)
                    .map(Some)
                    .map_err(|_| VaultError::Unreadable)
            }
        }
    };
    let name = decrypt(cipher.get("name"))?.unwrap_or_default();
    let notes = decrypt(cipher.get("notes"))?;
    let login = cipher.get("login");
    let field = |name: &str| login.and_then(|login| login.get(name));
    let user_name = decrypt(field("username"))?.map(Secret::new);
    let password = decrypt(field("password"))?.map(Secret::new);
    let totp = decrypt(field("totp"))?.map(Secret::new);
    let mut uris = Vec::new();
    for uri in field("uris")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        if let Some(address) = decrypt(uri.get("uri"))? {
            uris.push((address, uri_match(uri.get("match"))));
        }
    }
    Ok(Opened {
        name,
        notes,
        uris,
        secrets: Secrets {
            user_name,
            password,
            totp,
        },
    })
}

/// A sealed entry's container, in its `data` (Bitwarden's
/// `SealedCipherBlob`).
#[derive(Deserialize)]
struct SealedCipher {
    format_version: u8,
    wrapped_cek: EncString,
    envelope: DataEnvelope,
}

/// [cipher]'s sealed container, if it is a sealed entry: field by field
/// entries never have a `format_version` there.
fn sealed(cipher: &Value) -> Option<SealedCipher> {
    let data: Value = serde_json::from_str(cipher.get("data")?.as_str()?).ok()?;
    data.get("format_version")?;
    serde_json::from_value(data).ok()
}

fn open_sealed(
    sealed: &SealedCipher,
    key: Symmetric,
    context: &mut KeyStoreContext<Slots>,
) -> Result<Opened, VaultError> {
    if sealed.format_version != SEALED_FORMAT {
        return Err(VaultError::Unreadable);
    }
    let blob: CipherBlob = sealed
        .envelope
        .unseal_with_wrapping_key(&key, &sealed.wrapped_cek, context)
        .map_err(|_| VaultError::Unreadable)?;
    let CipherBlob::CipherBlobV1(blob) = blob;
    let login = match blob.type_data {
        TypeData::Login(login) => login,
        TypeData::Other => return Err(VaultError::Unreadable),
    };
    Ok(Opened {
        name: blob.name,
        notes: blob.notes,
        uris: login
            .uris
            .into_iter()
            .filter_map(|uri| Some((uri.uri?, uri.r#match.and_then(uri_match_of))))
            .collect(),
        secrets: Secrets {
            user_name: login.username.map(Secret::new),
            password: login.password,
            totp: login.totp,
        },
    })
}

// A sealed entry, as Bitwarden's `CipherBlobV1` names its fields; what Veshell
// does not read is left out.

#[derive(Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CipherBlobV1 {
    name: String,
    #[serde(default)]
    notes: Option<String>,
    type_data: TypeData,
}

impl SealableData for CipherBlobV1 {}

generate_versioned_sealable!(
    CipherBlob,
    DataEnvelopeNamespace::VaultItem,
    [CipherBlobV1 => "1"]
);

#[derive(Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
enum TypeData {
    Login(LoginData),
    #[serde(other)]
    Other,
}

#[derive(Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LoginData {
    username: Option<String>,
    password: Option<Secret>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    totp: Option<Secret>,
    #[serde(default)]
    uris: Vec<UriData>,
}

#[derive(Debug, PartialEq, Serialize, Deserialize)]
struct UriData {
    uri: Option<String>,
    r#match: Option<u8>,
}

fn uri_match(value: Option<&Value>) -> Option<UriMatch> {
    value
        .and_then(Value::as_u64)
        .and_then(|number| u8::try_from(number).ok())
        .and_then(uri_match_of)
}

/// Bitwarden's `UriMatchType`, numbered as it sends it.
fn uri_match_of(number: u8) -> Option<UriMatch> {
    Some(match number {
        0 => UriMatch::Domain,
        1 => UriMatch::Host,
        2 => UriMatch::StartsWith,
        3 => UriMatch::Exact,
        4 => UriMatch::RegularExpression,
        5 => UriMatch::Never,
        _ => return None,
    })
}

fn text(value: &Value, key: &str) -> Option<String> {
    value.get(key).and_then(Value::as_str).map(str::to_owned)
}

#[cfg(test)]
pub mod tests {
    use bitwarden_crypto::PublicKeyEncryptionAlgorithm;
    use serde_json::json;

    use super::*;

    /// Bitwarden's test account (`test@bitwarden.com`, in its SDK's
    /// `test_accounts.rs`): what its server gives of it.
    const EMAIL: &str = "test@bitwarden.com";
    const PASSWORD: &str = "asdfasdfasdf";
    const USER_KEY: &str = "2.Q/2PhzcC7GdeiMHhWguYAQ==|GpqzVdr0go0ug5cZh1n+uixeBC3oC90CIe0hd/HWA/pTRDZ8ane4fmsEIcuc8eMKUt55Y2q/fbNzsYu41YTZzzsJUSeqVjT8/iTQtgnNdpo=|dwI+uyvZ1h/iZ03VQ+/wrGEFYVewBUUl/syYgjsNMbE=";
    const PRIVATE_KEY: &str = "2.yN7l00BOlUE0Sb0M//Q53w==|EwKG/BduQRQ33Izqc/ogoBROIoI5dmgrxSo82sgzgAMIBt3A2FZ9vPRMY+GWT85JiqytDitGR3TqwnFUBhKUpRRAq4x7rA6A1arHrFp5Tp1p21O3SfjtvB3quiOKbqWk6ZaU1Np9HwqwAecddFcB0YyBEiRX3VwF2pgpAdiPbSMuvo2qIgyob0CUoC/h4Bz1be7Qa7B0Xw9/fMKkB1LpOm925lzqosyMQM62YpMGkjMsbZz0uPopu32fxzDWSPr+kekNNyLt9InGhTpxLmq1go/pXR2uw5dfpXc5yuta7DB0EGBwnQ8Vl5HPdDooqOTD9I1jE0mRyuBpWTTI3FRnu3JUh3rIyGBJhUmHqGZvw2CKdqHCIrQeQkkEYqOeJRJVdBjhv5KGJifqT3BFRwX/YFJIChAQpebNQKXe/0kPivWokHWwXlDB7S7mBZzhaAPidZvnuIhalE2qmTypDwHy22FyqV58T8MGGMchcASDi/QXI6kcdpJzPXSeU9o+NC68QDlOIrMVxKFeE7w7PvVmAaxEo0YwmuAzzKy9QpdlK0aab/xEi8V4iXj4hGepqAvHkXIQd+r3FNeiLfllkb61p6WTjr5urcmDQMR94/wYoilpG5OlybHdbhsYHvIzYoLrC7fzl630gcO6t4nM24vdB6Ymg9BVpEgKRAxSbE62Tqacxqnz9AcmgItb48NiR/He3n3ydGjPYuKk/ihZMgEwAEZvSlNxYONSbYrIGDtOY+8Nbt6KiH3l06wjZW8tcmFeVlWv+tWotnTY9IqlAfvNVTjtsobqtQnvsiDjdEVtNy/s2ci5TH+NdZluca2OVEr91Wayxh70kpM6ib4UGbfdmGgCo74gtKvKSJU0rTHakQ5L9JlaSDD5FamBRyI0qfL43Ad9qOUZ8DaffDCyuaVyuqk7cz9HwmEmvWU3VQ+5t06n/5kRDXttcw8w+3qClEEdGo1KeENcnXCB32dQe3tDTFpuAIMLqwXs6FhpawfZ5kPYvLPczGWaqftIs/RXJ/EltGc0ugw2dmTLpoQhCqrcKEBDoYVk0LDZKsnzitOGdi9mOWse7Se8798ib1UsHFUjGzISEt6upestxOeupSTOh0v4+AjXbDzRUyogHww3V+Bqg71bkcMxtB+WM+pn1XNbVTyl9NR040nhP7KEf6e9ruXAtmrBC2ah5cFEpLIot77VFZ9ilLuitSz+7T8n1yAh1IEG6xxXxninAZIzi2qGbH69O5RSpOJuJTv17zTLJQIIc781JwQ2TTwTGnx5wZLbffhCasowJKd2EVcyMJyhz6ru0PvXWJ4hUdkARJs3Xu8dus9a86N8Xk6aAPzBDqzYb1vyFIfBxP0oO8xFHgd30Cgmz8UrSE3qeWRrF8ftrI6xQnFjHBGWD/JWSvd6YMcQED0aVuQkuNW9ST/DzQThPzRfPUoiL10yAmV7Ytu4fR3x2sF0Yfi87YhHFuCMpV/DsqxmUizyiJuD938eRcH8hzR/VO53Qo3UIsqOLcyXtTv6THjSlTopQ+JOLOnHm1w8dzYbLN44OG44rRsbihMUQp+wUZ6bsI8rrOnm9WErzkbQFbrfAINdoCiNa6cimYIjvvnMTaFWNymqY1vZxGztQiMiHiHYwTfwHTXrb9j0uPM=|09J28iXv9oWzYtzK2LBT6Yht4IT4MijEkk0fwFdrVQ4=";
    const ORGANIZATION: &str = "1bc9ac1e-f5aa-45f2-94bf-b181009709b8";
    const ORGANIZATION_KEY: &str = "4.rY01mZFXHOsBAg5Fq4gyXuklWfm6mQASm42DJpx05a+e2mmp+P5W6r54WU2hlREX0uoTxyP91bKKwickSPdCQQ58J45LXHdr9t2uzOYyjVzpzebFcdMw1eElR9W2DW8wEk9+mvtWvKwu7yTebzND+46y1nRMoFydi5zPVLSlJEf81qZZ4Uh1UUMLwXz+NRWfixnGXgq2wRq1bH0n3mqDhayiG4LJKgGdDjWXC8W8MMXDYx24SIJrJu9KiNEMprJE+XVF9nQVNijNAjlWBqkDpsfaWTUfeVLRLctfAqW1blsmIv4RQ91PupYJZDNc8nO9ZTF3TEVM+2KHoxzDJrLs2Q==";

    fn kdf() -> Kdf {
        Kdf::PBKDF2 {
            iterations: 600_000.try_into().unwrap(),
        }
    }

    /// An account made here, with a fast key derivation: its master key,
    /// and its user key wrapped by it.
    pub fn account(password: &str) -> (MasterKey, String) {
        let kdf = Kdf::PBKDF2 {
            iterations: 5000.try_into().unwrap(),
        };
        let master = master_key(password, "alice@example.org", &kdf).unwrap();
        let (_, wrapped) = master.make_user_key().unwrap();
        (master, wrapped.to_string())
    }

    /// [fields] encrypted field by field with the user key, as a cipher of
    /// a synchronization.
    pub fn cipher(
        keys: &Keys,
        id: &str,
        name: &str,
        user_name: &str,
        password: &str,
        uri: &str,
    ) -> Value {
        let mut context = keys.store.context_mut();
        let mut encrypt = |text: &str| {
            text.encrypt(&mut context, Symmetric::User)
                .unwrap()
                .to_string()
        };
        json!({
            "id": id,
            "type": 1,
            "name": encrypt(name),
            "reprompt": 0,
            "login": {
                "username": encrypt(user_name),
                "password": encrypt(password),
                "uris": [{"uri": encrypt(uri), "match": null}],
            },
        })
    }

    #[test]
    fn bitwardens_test_account_opens() {
        let master = master_key(PASSWORD, EMAIL, &kdf()).unwrap();
        let wrong = master_key("asdfasdfasdg", EMAIL, &kdf()).unwrap();
        assert_eq!(
            Keys::open(&wrong, USER_KEY).err(),
            Some(VaultError::WrongPassword)
        );
        let keys = Keys::open(&master, USER_KEY).unwrap();
        keys.add_account(&json!({
            "privatekey": PRIVATE_KEY,
            "organizations": [{"id": ORGANIZATION, "key": ORGANIZATION_KEY}],
        }))
        .unwrap();
        let organization = Symmetric::Organization(ORGANIZATION.parse().unwrap());
        let context = keys.store.context();
        assert!(context.has_private_key(Private::User));
        assert!(context.has_symmetric_key(organization));
    }

    #[test]
    fn entries_field_by_field() {
        let (master, wrapped) = account("master");
        let keys = Keys::open(&master, &wrapped).unwrap();
        let cipher = api_cased(cipher(
            &keys,
            "1",
            "Example",
            "alice",
            "alice-password",
            "https://example.org/login",
        ));
        let entry = keys.entry(&cipher).unwrap().unwrap();
        assert_eq!(
            entry,
            Entry {
                id: "1".into(),
                name: "Example".into(),
                user_name: "alice".into(),
                uris: vec![("https://example.org/login".into(), None)],
                reprompt: false,
                has_totp: false,
            }
        );
        let secrets = keys.secrets(&cipher).unwrap();
        assert_eq!(secrets.password.unwrap().expose(), "alice-password");

        // A sealed value comes back, and not with another account's key.
        let sealed = keys.seal("refresh").unwrap();
        assert_eq!(keys.unseal(&sealed).unwrap().expose(), "refresh");
        let (other, other_wrapped) = account("other");
        let other = Keys::open(&other, &other_wrapped).unwrap();
        assert!(other.unseal(&sealed).is_err());
        assert!(other.entry(&cipher).is_err());

        // Not a login, deleted or archived: not listed.
        for (key, value) in [
            ("type", json!(2)),
            ("deleteddate", json!("2026-01-01T00:00:00Z")),
            ("archiveddate", json!("2026-01-01T00:00:00Z")),
        ] {
            let mut other = cipher.clone();
            other[key] = value;
            assert_eq!(keys.entry(&other).unwrap(), None, "{key}");
        }
    }

    /// [cipher] with its keys in lower case, as the provider reads them.
    fn api_cased(cipher: Value) -> Value {
        crate::vault::bitwarden::api::lower_keys(cipher)
    }

    #[test]
    fn entries_of_their_own_key_and_of_an_organization() {
        let (master, wrapped) = account("master");
        let keys = Keys::open(&master, &wrapped).unwrap();
        let organization = uuid::Uuid::new_v4();
        let profile = {
            let mut context = keys.store.context_mut();
            // A private key of the account's, and an organization's key
            // shared to it.
            let private = context.make_private_key(PublicKeyEncryptionAlgorithm::RsaOaepSha1);
            let public = context.get_public_key(private).unwrap();
            let wrapped_private = context.wrap_private_key(Symmetric::User, private).unwrap();
            let organization_key = context.generate_symmetric_key();
            let shared =
                UnsignedSharedKey::encapsulate(organization_key, &public, &context).unwrap();
            json!({
                "privatekey": wrapped_private.to_string(),
                "organizations": [{"id": organization.to_string(), "key": shared.to_string()}],
            })
        };
        keys.add_account(&profile).unwrap();

        // An organization's entry, with a key of its own wrapped by the
        // organization's.
        let cipher = {
            let mut context = keys.store.context_mut();
            let local = context.generate_symmetric_key();
            let wrapped = context
                .wrap_symmetric_key(Symmetric::Organization(organization), local)
                .unwrap();
            json!({
                "id": "2",
                "organizationid": organization.to_string(),
                "key": wrapped.to_string(),
                "type": 1,
                "name": "Shared".encrypt(&mut context, local).unwrap().to_string(),
                "reprompt": 1,
                "login": {
                    "username": "bob".encrypt(&mut context, local).unwrap().to_string(),
                    "password": "bob-password".encrypt(&mut context, local).unwrap().to_string(),
                    "uris": [{"uri": "example.com".encrypt(&mut context, local).unwrap().to_string(), "match": 1}],
                },
            })
        };
        let entry = keys.entry(&cipher).unwrap().unwrap();
        assert_eq!(entry.name, "Shared");
        assert_eq!(
            entry.uris,
            [("example.com".to_owned(), Some(UriMatch::Host))]
        );
        assert!(entry.reprompt);
        assert_eq!(
            keys.secrets(&cipher).unwrap().password.unwrap().expose(),
            "bob-password"
        );
    }

    #[test]
    fn sealed_entries() {
        let (master, wrapped) = account("master");
        let keys = Keys::open(&master, &wrapped).unwrap();
        let blob = CipherBlobV1 {
            name: "Sealed".into(),
            notes: Some("Carol's notes".into()),
            type_data: TypeData::Login(LoginData {
                username: Some("carol".into()),
                password: Some(Secret::new("carol-password")),
                totp: Some(Secret::new("gezd gnbv gy3t qojq gezd gnbv gy3t qojq")),
                uris: vec![UriData {
                    uri: Some("https://carol.example".into()),
                    r#match: Some(3),
                }],
            }),
        };
        let data = {
            let mut context = keys.store.context_mut();
            let (envelope, wrapped_cek) = DataEnvelope::seal_with_wrapping_key(
                CipherBlob::from(blob),
                &Symmetric::User,
                &mut context,
            )
            .unwrap();
            json!({
                "format_version": SEALED_FORMAT,
                "wrapped_cek": wrapped_cek.to_string(),
                "envelope": envelope,
            })
            .to_string()
        };
        let cipher = json!({"id": "3", "type": 1, "data": data});
        let entry = keys.entry(&cipher).unwrap().unwrap();
        assert_eq!(entry.name, "Sealed");
        assert_eq!(entry.user_name, "carol");
        assert_eq!(
            entry.uris,
            [("https://carol.example".to_owned(), Some(UriMatch::Exact))]
        );
        assert!(entry.has_totp);
        let secrets = keys.secrets(&cipher).unwrap();
        assert_eq!(secrets.password.unwrap().expose(), "carol-password");
        let totp = Totp::parse(secrets.totp.unwrap().expose()).unwrap();
        assert_eq!(totp.at(59), "287082");
        // Data of an entry field by field is not taken for a sealed one.
        let fields = json!({"id": "4", "type": 1, "data": "{\"name\":\"x\"}"});
        assert!(sealed(&fields).is_none());
    }
}
