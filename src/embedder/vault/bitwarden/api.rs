//! Bitwarden's servers, spoken to as its own clients do (the identity server
//! for the tokens, the API for the vault): Bitwarden's servers and
//! self-hosted ones, Vaultwarden included.
//!
//! The server only takes the clients it knows: Veshell is a desktop client
//! there, on a device of its own named Veshell.

use std::time::Duration;

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use bitwarden_crypto::Kdf;
use serde_json::{json, Value};
use zeroize::Zeroizing;

use crate::vault::contract::Secret;

/// The client the server knows Veshell as.
const CLIENT_ID: &str = "desktop";
/// A Linux desktop, in Bitwarden's `DeviceType`.
const DEVICE_TYPE: &str = "8";

/// The client named to the server, as its own SDK names it.
const CLIENT_NAME: &str = "desktop";

/// The release of Bitwarden's clients of the `bitwarden-crypto` used here:
/// the server serves the encryption a client of it reads. It moves with the
/// crate.
const CLIENT_VERSION: &str = "2026.9.0";
/// The device's name, in the account's list of devices.
pub const DEVICE_NAME: &str = "Veshell";

const TIMEOUT: Duration = Duration::from_secs(30);

/// The largest answer read (a vault's synchronization included).
const MAX_BODY: usize = 256 * 1024 * 1024;

/// What the server answered for new device verification, in Bitwarden's
/// clients.
const NEW_DEVICE_VERIFICATION: &str = "new device verification required";

/// The identity server's description of a wrong e-mail address or master
/// password.
const WRONG_CREDENTIALS: &str = "invalid_username_or_password";

/// Where an account lives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Server {
    pub api: String,
    pub identity: String,
}

impl Server {
    /// The server of the address the user gave: Bitwarden's (`.com`, `.eu`)
    /// or a self-hosted one's, in HTTPS (HTTP on this machine only).
    pub fn of(address: &str) -> Option<Self> {
        let url = url::Url::parse(address.trim()).ok()?;
        if !url.username().is_empty() || url.password().is_some() || url.query().is_some() {
            return None;
        }
        let host = url.host_str()?;
        let cloud = |domain: &str| Self {
            api: format!("https://api.{domain}"),
            identity: format!("https://identity.{domain}"),
        };
        match (url.scheme(), host) {
            ("https", "vault.bitwarden.com" | "bitwarden.com") => Some(cloud("bitwarden.com")),
            ("https", "vault.bitwarden.eu" | "bitwarden.eu") => Some(cloud("bitwarden.eu")),
            ("https", _) | ("http", "localhost" | "127.0.0.1" | "[::1]") => {
                let base = url.as_str().trim_end_matches('/');
                Some(Self {
                    api: format!("{base}/api"),
                    identity: format!("{base}/identity"),
                })
            }
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ApiError {
    #[error("the server cannot be reached")]
    Network,
    /// The server knows no such e-mail address and master password.
    #[error("wrong e-mail address or master password")]
    WrongCredentials,
    /// The server refused what was given (a code, a request): its error.
    #[error("refused: {0}")]
    Refused(String),
    /// The session ended (signed out elsewhere, or too old).
    #[error("the session ended")]
    Unauthorized,
    #[error("the server failed ({0})")]
    Server(u16),
    #[error("the server's answer is unreadable")]
    Unreadable,
}

/// The tokens of a session, and the keys the identity server gives along.
#[derive(Debug)]
pub struct Tokens {
    pub access: Secret,
    pub refresh: Option<Secret>,
    /// The user key, wrapped by the master key.
    pub key: Option<String>,
}

/// What a password grant answered.
#[derive(Debug)]
pub enum Grant {
    Tokens(Tokens),
    /// The account asks for a second step, by one of these providers
    /// (Bitwarden's `TwoFactorProviderType`).
    SecondStep(Vec<u8>),
    /// The server verifies a new device: it sent a code by e-mail.
    NewDevice,
}

/// What is given after the master password.
#[derive(Debug, Clone, Copy)]
pub enum Second<'a> {
    Code { provider: u8, code: &'a str },
    NewDevice(&'a str),
}

pub struct Api {
    server: Server,
    device: String,
    http: reqwest::blocking::Client,
}

impl Api {
    /// The server's API, from the device [device] (its identifier, kept from
    /// one sign in to the next).
    pub fn new(server: Server, device: String) -> Result<Self, ApiError> {
        // Rustls's cryptography, once for the process: ring, as Bitwarden's
        // SDK takes it (the post-quantum one, aws-lc-rs, builds C of its own).
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        let http = reqwest::blocking::Client::builder()
            .user_agent(concat!("Veshell/", env!("CARGO_PKG_VERSION")))
            .timeout(TIMEOUT)
            .https_only(!server.api.starts_with("http://"))
            .build()
            .map_err(|_| ApiError::Network)?;
        Ok(Self {
            server,
            device,
            http,
        })
    }

    /// The account's key derivation and salt.
    pub fn prelogin(&self, email: &str) -> Result<(Kdf, String), ApiError> {
        let body = json!({ "email": email });
        let url = format!("{}/accounts/prelogin/password", self.server.identity);
        let answer = match self.json(self.http.post(url).json(&body)) {
            // Servers before it (Vaultwarden among them).
            Err(ApiError::Server(404 | 405)) => {
                let url = format!("{}/accounts/prelogin", self.server.identity);
                self.json(self.http.post(url).json(&body))?
            }
            answer => answer?,
        };
        prelogin_answer(&answer, email)
    }

    /// The tokens of the master password's hash [hash], with what the
    /// server asked for after it.
    pub fn password_grant(
        &self,
        email: &str,
        hash: &Secret,
        second: Option<Second>,
    ) -> Result<Grant, ApiError> {
        let provider = match second {
            Some(Second::Code { provider, .. }) => provider.to_string(),
            _ => String::new(),
        };
        let mut fields = vec![
            ("grant_type", "password"),
            ("username", email),
            ("password", hash.expose()),
            ("scope", "api offline_access"),
            ("client_id", CLIENT_ID),
            ("deviceType", DEVICE_TYPE),
            ("deviceIdentifier", &self.device),
            ("deviceName", DEVICE_NAME),
        ];
        match second {
            Some(Second::Code { code, .. }) => {
                fields.push(("twoFactorToken", code));
                fields.push(("twoFactorProvider", &provider));
                fields.push(("twoFactorRemember", "0"));
            }
            Some(Second::NewDevice(code)) => fields.push(("newDeviceOtp", code)),
            None => {}
        }
        let url = format!("{}/connect/token", self.server.identity);
        // As Bitwarden's clients: the e-mail again, which the server compares
        // with the user name.
        let request = self
            .form(url, &fields)
            .header("Auth-Email", URL_SAFE_NO_PAD.encode(email));
        let (status, answer) = self.send(request)?;
        if status == 200 {
            return tokens(&answer);
        }
        if status == 400 {
            let providers: Vec<u8> = answer
                .get("twofactorproviders2")
                .and_then(Value::as_object)
                .map(|providers| providers.keys().filter_map(|p| p.parse().ok()).collect())
                .unwrap_or_default();
            if !providers.is_empty() {
                return Ok(Grant::SecondStep(providers));
            }
            let message = answer
                .get("errormodel")
                .and_then(|model| text(model, "message"))
                .unwrap_or_default();
            if message.eq_ignore_ascii_case(NEW_DEVICE_VERIFICATION) {
                return Ok(Grant::NewDevice);
            }
            if text(&answer, "error_description").as_deref() == Some(WRONG_CREDENTIALS) {
                return Err(ApiError::WrongCredentials);
            }
            // What the server said, for the log: no secret is in it.
            let reason = [
                text(&answer, "error"),
                text(&answer, "error_description"),
                Some(message),
            ]
            .into_iter()
            .flatten()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join(": ");
            return Err(ApiError::Refused(reason));
        }
        Err(ApiError::Server(status))
    }

    /// Fresh tokens for the session's refresh token.
    pub fn refresh(&self, refresh: &Secret) -> Result<Tokens, ApiError> {
        let fields = [
            ("grant_type", "refresh_token"),
            ("client_id", CLIENT_ID),
            ("refresh_token", refresh.expose()),
        ];
        let url = format!("{}/connect/token", self.server.identity);
        match self.send(self.form(url, &fields))? {
            (200, answer) => match tokens(&answer)? {
                Grant::Tokens(tokens) => Ok(tokens),
                _ => Err(ApiError::Unreadable),
            },
            (400 | 401, _) => Err(ApiError::Unauthorized),
            (status, _) => Err(ApiError::Server(status)),
        }
    }

    /// The whole vault, as the server keeps it (encrypted), its keys and
    /// domains included.
    pub fn sync(&self, access: &Secret) -> Result<Zeroizing<Vec<u8>>, ApiError> {
        let url = format!("{}/sync?excludeDomains=false", self.server.api);
        let request = self.http.get(url).bearer_auth(access.expose());
        let response = self.request(request)?;
        match response.status().as_u16() {
            200 => read(response),
            401 => Err(ApiError::Unauthorized),
            status => Err(ApiError::Server(status)),
        }
    }

    /// Asks for the second step's code by e-mail.
    pub fn send_email_code(&self, email: &str, hash: &Secret) -> Result<(), ApiError> {
        let body = Zeroizing::new(
            json!({
                "email": email,
                "masterPasswordHash": hash.expose(),
                "deviceIdentifier": self.device,
            })
            .to_string(),
        );
        let url = format!("{}/two-factor/send-email-login", self.server.api);
        let request = self
            .http
            .post(url)
            .header("Content-Type", "application/json")
            .body(body.to_string());
        match self.send(request)?.0 {
            200 | 204 => Ok(()),
            400 => Err(ApiError::WrongCredentials),
            status => Err(ApiError::Server(status)),
        }
    }

    /// Saves a cipher: [body] over the cipher [id], or a new one without
    /// it. The cipher's identifier.
    pub fn save_cipher(
        &self,
        access: &Secret,
        id: Option<&str>,
        body: &Value,
    ) -> Result<String, ApiError> {
        let request = match id {
            Some(id) => self.http.put(format!("{}/ciphers/{id}", self.server.api)),
            None => self.http.post(format!("{}/ciphers", self.server.api)),
        };
        let answer = self.written(request.bearer_auth(access.expose()).json(body))?;
        text(&answer, "id").ok_or(ApiError::Unreadable)
    }

    /// Moves the cipher [id] to the trash.
    pub fn delete_cipher(&self, access: &Secret, id: &str) -> Result<(), ApiError> {
        let url = format!("{}/ciphers/{id}/delete", self.server.api);
        self.written(self.http.put(url).bearer_auth(access.expose()))
            .map(|_| ())
    }

    /// The answer to a change of the vault.
    fn written(&self, request: reqwest::blocking::RequestBuilder) -> Result<Value, ApiError> {
        match self.send(request)? {
            (200 | 204, answer) => Ok(answer),
            (401, _) => Err(ApiError::Unauthorized),
            (400, answer) => Err(ApiError::Refused(refusal(&answer))),
            (status, _) => Err(ApiError::Server(status)),
        }
    }

    /// A form posted to [url], its copy here cleared once sent.
    fn form(&self, url: String, fields: &[(&str, &str)]) -> reqwest::blocking::RequestBuilder {
        let body = Zeroizing::new(
            url::form_urlencoded::Serializer::new(String::new())
                .extend_pairs(fields)
                .finish(),
        );
        self.http
            .post(url)
            .header(
                "Content-Type",
                "application/x-www-form-urlencoded; charset=utf-8",
            )
            .body(body.as_bytes().to_vec())
    }

    fn request(
        &self,
        request: reqwest::blocking::RequestBuilder,
    ) -> Result<reqwest::blocking::Response, ApiError> {
        request
            .header("Accept", "application/json")
            .header("Device-Type", DEVICE_TYPE)
            .header("Device-Identifier", &self.device)
            .header("Bitwarden-Client-Name", CLIENT_NAME)
            .header("Bitwarden-Client-Version", CLIENT_VERSION)
            .send()
            .map_err(|_| ApiError::Network)
    }

    /// The status and the JSON answered (its keys in lower case: the server
    /// spells them either way), whatever the status.
    fn send(&self, request: reqwest::blocking::RequestBuilder) -> Result<(u16, Value), ApiError> {
        let response = self.request(request)?;
        let status = response.status().as_u16();
        let body = read(response)?;
        let answer = serde_json::from_slice(&body).unwrap_or(Value::Null);
        Ok((status, lower_keys(answer)))
    }

    /// The JSON of a successful answer.
    fn json(&self, request: reqwest::blocking::RequestBuilder) -> Result<Value, ApiError> {
        match self.send(request)? {
            (200, answer) => Ok(answer),
            (status, _) => Err(ApiError::Server(status)),
        }
    }
}

fn read(mut response: reqwest::blocking::Response) -> Result<Zeroizing<Vec<u8>>, ApiError> {
    use std::io::Read;
    let mut body = Zeroizing::new(Vec::new());
    (&mut response)
        .take(MAX_BODY as u64)
        .read_to_end(&mut body)
        .map_err(|_| ApiError::Network)?;
    Ok(body)
}

/// A prelogin's answer, of either shape: its key derivation settings and
/// salt, or (still the most common) the derivation alone, the e-mail being
/// the salt.
fn prelogin_answer(answer: &Value, email: &str) -> Result<(Kdf, String), ApiError> {
    let kdf = match answer.get("kdfsettings") {
        Some(settings) => kdf(
            settings.get("kdftype"),
            settings.get("iterations"),
            settings.get("memory"),
            settings.get("parallelism"),
        )?,
        None => kdf(
            answer.get("kdf"),
            answer.get("kdfiterations"),
            answer.get("kdfmemory"),
            answer.get("kdfparallelism"),
        )?,
    };
    let salt = text(answer, "salt").unwrap_or_else(|| legacy_salt(email));
    Ok((kdf, salt))
}

fn tokens(answer: &Value) -> Result<Grant, ApiError> {
    let access = text(answer, "access_token").ok_or(ApiError::Unreadable)?;
    // Newer servers give the wrapped user key with the master password's
    // unlocking data; all give it as `Key` still.
    let key = text(answer, "key").or_else(|| {
        answer
            .get("userdecryptionoptions")
            .and_then(|options| options.get("masterpasswordunlock"))
            .and_then(|unlock| text(unlock, "masterkeyencrypteduserkey"))
    });
    Ok(Grant::Tokens(Tokens {
        access: Secret::new(access),
        refresh: text(answer, "refresh_token").map(Secret::new),
        key,
    }))
}

/// A key derivation as the server describes it: PBKDF2 (0) or Argon2id (1).
pub fn kdf(
    kind: Option<&Value>,
    iterations: Option<&Value>,
    memory: Option<&Value>,
    parallelism: Option<&Value>,
) -> Result<Kdf, ApiError> {
    let number = |value: Option<&Value>| {
        value
            .and_then(Value::as_u64)
            .and_then(|n| u32::try_from(n).ok())
            .and_then(std::num::NonZeroU32::new)
            .ok_or(ApiError::Unreadable)
    };
    match kind.and_then(Value::as_u64) {
        Some(0) => Ok(Kdf::PBKDF2 {
            iterations: number(iterations)?,
        }),
        Some(1) => Ok(Kdf::Argon2id {
            iterations: number(iterations)?,
            memory: number(memory)?,
            parallelism: number(parallelism)?,
        }),
        _ => Err(ApiError::Unreadable),
    }
}

/// The salt before servers gave one: the e-mail, as Bitwarden's clients
/// normalize it.
fn legacy_salt(email: &str) -> String {
    email.trim().to_lowercase()
}

/// Why the server refused a change, for the log: its message and the
/// errors of what was sent (an entry changed elsewhere in the meantime,
/// among them). No secret is in it.
fn refusal(answer: &Value) -> String {
    let mut parts: Vec<String> = text(answer, "message").into_iter().collect();
    let errors = answer.get("validationerrors").and_then(Value::as_object);
    for messages in errors.into_iter().flat_map(|errors| errors.values()) {
        for message in messages.as_array().into_iter().flatten() {
            if let Some(message) = message.as_str() {
                parts.push(message.to_owned());
            }
        }
    }
    parts.join(": ")
}

fn text(value: &Value, key: &str) -> Option<String> {
    value.get(key).and_then(Value::as_str).map(str::to_owned)
}

/// [value] with the keys of its objects in lower case, at every depth.
pub fn lower_keys(value: Value) -> Value {
    match value {
        Value::Object(object) => Value::Object(
            object
                .into_iter()
                .map(|(key, value)| (key.to_lowercase(), lower_keys(value)))
                .collect(),
        ),
        Value::Array(values) => Value::Array(values.into_iter().map(lower_keys).collect()),
        value => value,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn servers_of_addresses() {
        let cloud = Server::of("https://vault.bitwarden.com").unwrap();
        assert_eq!(cloud.api, "https://api.bitwarden.com");
        assert_eq!(cloud.identity, "https://identity.bitwarden.com");
        assert_eq!(
            Server::of("https://vault.bitwarden.eu/").unwrap().identity,
            "https://identity.bitwarden.eu"
        );
        let own = Server::of("https://vault.example.org/bitwarden/").unwrap();
        assert_eq!(own.api, "https://vault.example.org/bitwarden/api");
        assert_eq!(own.identity, "https://vault.example.org/bitwarden/identity");
        assert!(Server::of("http://localhost:8000").is_some());
        for refused in [
            "http://vault.example.org",
            "https://user:pass@vault.example.org",
            "https://vault.example.org/?x=1",
            "vault.example.org",
            "ftp://vault.example.org",
        ] {
            assert_eq!(Server::of(refused), None, "{refused}");
        }
    }

    #[test]
    fn key_derivations() {
        let pbkdf2 = kdf(Some(&json!(0)), Some(&json!(600000)), None, None).unwrap();
        assert_eq!(
            pbkdf2,
            Kdf::PBKDF2 {
                iterations: 600000.try_into().unwrap()
            }
        );
        let argon2 = kdf(
            Some(&json!(1)),
            Some(&json!(3)),
            Some(&json!(64)),
            Some(&json!(4)),
        );
        assert!(matches!(argon2, Ok(Kdf::Argon2id { .. })));
        assert!(kdf(Some(&json!(1)), Some(&json!(3)), None, None).is_err());
        assert!(kdf(Some(&json!(7)), Some(&json!(3)), None, None).is_err());
    }

    #[test]
    fn prelogin_answers_of_both_shapes() {
        // As Bitwarden's server answered, in December 2026.
        let legacy = lower_keys(json!(
            {"kdf":0,"kdfIterations":600000,"kdfMemory":null,"kdfParallelism":null}
        ));
        assert_eq!(
            prelogin_answer(&legacy, " Alice@Example.org ").unwrap(),
            (
                Kdf::PBKDF2 {
                    iterations: 600000.try_into().unwrap()
                },
                "alice@example.org".to_owned()
            )
        );
        let settings = lower_keys(json!({
            "KdfSettings": {"KdfType": 1, "Iterations": 3, "Memory": 64, "Parallelism": 4},
            "Salt": "salt",
        }));
        let (kdf, salt) = prelogin_answer(&settings, "alice@example.org").unwrap();
        assert!(matches!(kdf, Kdf::Argon2id { .. }));
        assert_eq!(salt, "salt");
        assert!(prelogin_answer(&json!({}), "a").is_err());
    }

    #[test]
    fn keys_are_read_in_lower_case() {
        let answer = lower_keys(json!({
            "access_token": "a",
            "Key": "2.k",
            "TwoFactorProviders2": {"0": null},
            "ErrorModel": {"Message": "m"},
        }));
        assert_eq!(text(&answer, "key").as_deref(), Some("2.k"));
        assert!(answer["twofactorproviders2"].get("0").is_some());
        assert_eq!(answer["errormodel"]["message"], "m");
        let Grant::Tokens(tokens) = tokens(&answer).unwrap() else {
            panic!()
        };
        assert_eq!(tokens.access.expose(), "a");
        assert!(tokens.refresh.is_none());
    }
}
